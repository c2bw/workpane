defmodule Workpane.Git.Diff do
  @moduledoc false

  @budget 4 * 1024 * 1024
  @display_lines 4_000
  alias Workpane.Git
  alias Workpane.Backend.Error

  @flags ["--no-ext-diff", "--no-textconv", "--no-color", "--unified=3"]

  def file(host, root, entry, side) do
    args =
      case side do
        :staged -> ["diff", "--cached" | @flags] ++ ["--" | paths(entry)]
        :unstaged -> ["diff" | @flags] ++ ["--" | paths(entry)]
        :untracked -> ["diff", "--no-index" | @flags] ++ ["--", "/dev/null", entry.path]
        :conflict -> ["diff", "--cc" | @flags] ++ ["--", entry.path]
      end

    if entry.supported? do
      with {:ok, result} <- Git.command(host, root, args, output_limit: @budget) do
        interpret(result, if(side == :untracked, do: [0, 1], else: [0]))
      end
    else
      Error.result(:unsupported)
    end
  end

  def commit(host, root, oid) do
    if Git.valid_oid?(oid) do
      with {:ok, result} <-
             Git.command(
               host,
               root,
               ["show", "--format=", "--diff-merges=first-parent" | @flags] ++ [oid, "--"],
               output_limit: @budget
             ) do
        interpret(result, [0])
      end
    else
      Error.result(:invalid_input)
    end
  end

  defp paths(%{path: path, original_path: nil}), do: [path]
  defp paths(%{path: path, original_path: original}), do: [original, path]

  defp interpret(result, normal) do
    cond do
      result.exit_status not in normal ->
        Error.result(:git_failed)

      result.stdout_truncated? ->
        {:ok, %{state: :too_large, lines: [], additions: 0, deletions: 0}}

      not String.valid?(result.stdout) ->
        {:ok, %{state: :encoding, lines: [], additions: 0, deletions: 0}}

      true ->
        lines = result.stdout |> safe_text() |> String.split("\n", parts: @display_lines + 1)

        if length(lines) > @display_lines do
          {:ok, %{state: :too_large, lines: [], additions: 0, deletions: 0}}
        else
          {rows, additions, deletions} = rows(lines)

          kind =
            if Enum.any?(lines, &String.starts_with?(&1, "Binary files ")),
              do: :binary,
              else: :text

          {:ok, %{state: kind, lines: rows, additions: additions, deletions: deletions}}
        end
    end
  end

  defp safe_text(text), do: String.replace(text, ~r/[\x00-\x08\x0B-\x1F\x7F-\x9F]/u, "�")

  defp rows(lines) do
    state =
      Enum.reduce(lines, %{rows: [], old: nil, new: nil, additions: 0, deletions: 0}, fn line,
                                                                                         state ->
        add_line(line, state)
      end)

    {Enum.reverse(state.rows), state.additions, state.deletions}
  end

  defp add_line("@@ " <> _ = line, state) do
    case Regex.run(~r/\A@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/, line) do
      [_, old, new] ->
        state
        |> Map.merge(%{old: String.to_integer(old), new: String.to_integer(new)})
        |> row(:meta, nil, nil, line)

      _ ->
        row(state, :meta, nil, nil, line)
    end
  end

  defp add_line("diff " <> _ = line, state),
    do: state |> Map.merge(%{old: nil, new: nil}) |> row(:meta, nil, nil, line)

  defp add_line("+" <> text, %{new: new} = state) when is_integer(new),
    do: %{state | new: new + 1, additions: state.additions + 1} |> row(:add, nil, new, text)

  defp add_line("-" <> text, %{old: old} = state) when is_integer(old),
    do: %{state | old: old + 1, deletions: state.deletions + 1} |> row(:delete, old, nil, text)

  defp add_line(" " <> text, %{old: old, new: new} = state)
       when is_integer(old) and is_integer(new),
       do: %{state | old: old + 1, new: new + 1} |> row(:context, old, new, text)

  defp add_line("", state), do: state
  defp add_line(line, state), do: row(state, :meta, nil, nil, line)

  defp row(state, kind, before, after_line, text),
    do: %{
      state
      | rows: [%{kind: kind, before: before, after: after_line, text: text} | state.rows]
    }
end
