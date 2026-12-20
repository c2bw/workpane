defmodule Workpane.Git.Status do
  @moduledoc "Parser for git status --porcelain=v2 --branch -z."

  alias Workpane.Backend.{Error, PathScope}

  defmodule Entry do
    @moduledoc false
    defstruct [
      :path,
      :original_path,
      :kind,
      :index,
      :worktree,
      :submodule,
      :head_mode,
      :index_mode,
      :worktree_mode,
      :head_oid,
      :index_oid,
      :score,
      :supported?
    ]
  end

  defstruct [
    :head,
    :branch,
    :upstream,
    :worktree_tree,
    ahead: 0,
    behind: 0,
    state: :attached,
    entries: [],
    staged: 0,
    unstaged: 0,
    untracked: 0,
    conflicted: 0
  ]

  def parse(bytes) when is_binary(bytes) do
    case bytes |> :binary.split(<<0>>, [:global]) |> Enum.reverse() do
      ["" | records] -> records(records |> Enum.reverse(), %__MODULE__{})
      _ -> Error.result(:git_failed)
    end
  end

  defp records([], state) when is_binary(state.head) and is_binary(state.branch),
    do: {:ok, %{state | entries: Enum.reverse(state.entries)}}

  defp records(["# branch.oid (initial)" | rest], state),
    do: records(rest, %{state | head: "", state: :unborn})

  defp records(["# branch.oid " <> oid | rest], state), do: records(rest, %{state | head: oid})

  defp records(["# branch.head (detached)" | rest], state),
    do: records(rest, %{state | branch: "", state: :detached})

  defp records(["# branch.head " <> branch | rest], state),
    do: records(rest, %{state | branch: label(branch)})

  defp records(["# branch.upstream " <> upstream | rest], state),
    do: records(rest, %{state | upstream: label(upstream)})

  defp records(["# branch.ab +" <> counts | rest], state) do
    with [ahead, behind] <- :binary.split(counts, " -"),
         {ahead, ""} when ahead >= 0 <- Integer.parse(ahead),
         {behind, ""} when behind >= 0 <- Integer.parse(behind) do
      records(rest, %{state | ahead: ahead, behind: behind})
    else
      _ -> Error.result(:git_failed)
    end
  end

  defp records(["# " <> _ | rest], state), do: records(rest, state)

  defp records(["1 " <> record | rest], state) do
    case :binary.split(record, " ", [:global, {:scope, field_scope(record, 7)}]) do
      [xy, sub, mh, mi, mw, hh, hi, path] ->
        add(rest, state, tracked(:ordinary, xy, sub, mh, mi, mw, hh, hi, path))

      _ ->
        Error.result(:git_failed)
    end
  end

  defp records(["2 " <> record, original | rest], state) when original != "" do
    case :binary.split(record, " ", [:global, {:scope, field_scope(record, 8)}]) do
      [xy, sub, mh, mi, mw, hh, hi, score, path] ->
        entry = tracked(:rename, xy, sub, mh, mi, mw, hh, hi, path)

        if entry do
          kind = if String.starts_with?(score, "C"), do: :copy, else: :rename

          add(rest, state, %{
            entry
            | kind: kind,
              original_path: original,
              score: score,
              supported?: entry.supported? and supported?(original)
          })
        else
          Error.result(:git_failed)
        end

      _ ->
        Error.result(:git_failed)
    end
  end

  defp records(["u " <> record | rest], state) do
    case :binary.split(record, " ", [:global, {:scope, field_scope(record, 9)}]) do
      [xy, sub, _m1, _m2, _m3, mw, _h1, _h2, _h3, path] ->
        add(rest, state, tracked(:conflict, xy, sub, nil, nil, mw, nil, nil, path))

      _ ->
        Error.result(:git_failed)
    end
  end

  defp records(["? " <> path | rest], state) when path != "" do
    add(rest, state, %Entry{
      kind: :untracked,
      path: path,
      index: ".",
      worktree: "?",
      supported?: supported?(path)
    })
  end

  defp records(["! " <> _ | rest], state), do: records(rest, state)
  defp records(_, _), do: Error.result(:git_failed)

  defp tracked(kind, <<index, worktree>>, sub, mh, mi, mw, hh, hi, path)
       when index in ~c".MADRCUT" and worktree in ~c".MADRCUT" and path != "" do
    %Entry{
      kind: kind,
      path: path,
      index: <<index>>,
      worktree: <<worktree>>,
      submodule: sub,
      head_mode: mh,
      index_mode: mi,
      worktree_mode: mw,
      head_oid: hh,
      index_oid: hi,
      supported?: supported?(path)
    }
  end

  defp tracked(_, _, _, _, _, _, _, _, _), do: nil

  defp add(_rest, _state, nil), do: Error.result(:git_failed)

  defp add(rest, state, %Entry{} = entry) do
    state =
      case entry do
        %{kind: :untracked} ->
          %{state | untracked: state.untracked + 1}

        %{kind: :conflict} ->
          %{state | conflicted: state.conflicted + 1}

        _ ->
          %{
            state
            | staged: state.staged + flag(entry.index),
              unstaged: state.unstaged + flag(entry.worktree)
          }
      end

    records(rest, %{state | entries: [entry | state.entries]})
  end

  defp flag("."), do: 0
  defp flag(_), do: 1

  defp supported?(path), do: PathScope.validate_relative(path) == :ok

  defp label(bytes) do
    if String.valid?(bytes), do: bytes, else: "(unsupported encoding)"
  end

  defp field_scope(record, count) do
    case :binary.matches(record, " ") |> Enum.at(count - 1) do
      {offset, 1} -> {0, offset + 1}
      nil -> {0, byte_size(record)}
    end
  end
end
