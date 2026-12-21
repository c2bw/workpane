defmodule Workpane.Git do
  @moduledoc "Native Git operations on the host that owns a worktree."

  require Record
  alias Workpane.Backend.{Error, PathScope}

  Record.defrecordp(:file_info, Record.extract(:file_info, from_lib: "kernel/include/file.hrl"))

  @local_digest_limit 500
  @ssh_digest_limit 150
  @hash_chunk_size 65_536

  def discover(host, path, %{git: git}) when is_binary(git) do
    case command(host, path, ["rev-parse", "--show-toplevel"]) do
      {:ok, %{exit_status: 0} = result} ->
        with {:ok, worktree} <- absolute_output(result),
             {:ok, git_dir} <- discover_path(host, path, "--absolute-git-dir"),
             {:ok, common} <- discover_path(host, path, "--git-common-dir") do
          {:ok, %{root: worktree, git_dir: git_dir, git_common_dir: common}}
        end

      {:ok, %{exit_status: 128, stderr: "fatal: not a git repository" <> _}} ->
        {:ok, nil}

      {:ok, _} ->
        Error.result(:git_failed)

      {:error, _} = error ->
        error
    end
  end

  def discover(_, _, %{git: nil}), do: {:ok, nil}

  def command(host, path, args, opts \\ []), do: PathScope.run(host, path, :git, args, opts)

  def status(host, path, opts \\ []) do
    untracked =
      case Keyword.get(opts, :untracked, :all) do
        :normal -> "--untracked-files=normal"
        _ -> "--untracked-files=all"
      end

    run_opts = Keyword.take(opts, [:timeout, :output_limit, :priority, :queue_timeout])

    with {:ok, result} <-
           command(
             host,
             path,
             ["status", "--porcelain=v2", "--branch", "-z", untracked],
             run_opts
           ) do
      case result do
        %{exit_status: 0, stdout_truncated?: false, stdout: output} ->
          with {:ok, status} <- Workpane.Git.Status.parse(output) do
            if Keyword.get(opts, :snapshot_worktree, true),
              do: {:ok, snapshot_worktree(host, path, status, run_opts)},
              else: {:ok, status}
          end

        %{stdout_truncated?: true} ->
          Error.result(:too_large)

        _ ->
          Error.result(:git_failed)
      end
    end
  end

  defp snapshot_worktree(host, path, %{staged: 0, conflicted: 0} = status, run_opts)
       when status.unstaged > 0 or status.untracked > 0 do
    case fast_worktree_digest(host, path, status, run_opts) do
      {:ok, oid} -> %{status | worktree_tree: oid}
      :fallback -> legacy_worktree_tree(host, path, status, run_opts)
      :error -> status
    end
  end

  defp snapshot_worktree(_, _, status, _), do: status

  defp fast_worktree_digest(:local, path, status, _run_opts) do
    entries = status.entries

    if length(entries) <= @local_digest_limit and no_submodules?(entries) do
      sorted = sort_entries(entries)

      Enum.reduce_while(sorted, {:ok, :crypto.hash_init(:sha256)}, fn entry, {:ok, ctx} ->
        ctx = update_entry_header(ctx, entry)
        full = PathScope.join(path, entry.path)

        case hash_local_path(ctx, full) do
          {:ok, next} -> {:cont, {:ok, next}}
          other -> {:halt, other}
        end
      end)
      |> case do
        {:ok, ctx} -> {:ok, ctx |> :crypto.hash_final() |> Base.encode16(case: :lower)}
        other -> other
      end
    else
      :fallback
    end
  end

  defp fast_worktree_digest(host, path, status, run_opts) do
    entries = status.entries

    if length(entries) <= @ssh_digest_limit and no_submodules?(entries) do
      sorted = sort_entries(entries)
      paths = sorted |> Enum.map(& &1.path) |> Enum.uniq()
      digest_opts = Keyword.put(run_opts, :output_limit, 524_288)

      case PathScope.run(host, path, :git_worktree_digest, paths, digest_opts) do
        {:ok, %{exit_status: 0, stdout_truncated?: false, stdout: output}} ->
          ctx =
            Enum.reduce(sorted, :crypto.hash_init(:sha256), &update_entry_header(&2, &1))
            |> :crypto.hash_update(output)

          {:ok, ctx |> :crypto.hash_final() |> Base.encode16(case: :lower)}

        {:ok, %{exit_status: 2}} ->
          :fallback

        _ ->
          :error
      end
    else
      :fallback
    end
  end

  defp legacy_worktree_tree(host, path, status, run_opts) do
    with {:ok, %{exit_status: 0, stdout_truncated?: false, stdout: output}} <-
           PathScope.run(
             host,
             path,
             :git_worktree_tree,
             [],
             Keyword.put(run_opts, :output_limit, 512)
           ),
         oid = String.trim_trailing(output, "\n"),
         true <- valid_oid?(oid) do
      %{status | worktree_tree: oid}
    else
      _ -> status
    end
  end

  defp no_submodules?(entries), do: Enum.all?(entries, &(&1.submodule in [nil, "N..."]))

  defp sort_entries(entries) do
    Enum.sort_by(entries, &{&1.path, &1.kind, &1.index, &1.worktree, &1.original_path})
  end

  defp update_entry_header(ctx, entry) do
    :crypto.hash_update(ctx, [
      entry.path,
      0,
      Atom.to_string(entry.kind),
      0,
      entry.index || "",
      0,
      entry.worktree || "",
      0,
      entry.original_path || "",
      0
    ])
  end

  defp hash_local_path(ctx, full) do
    case :file.read_link_info(full, [{:time, :posix}]) do
      {:ok, file_info(type: :regular, mode: mode)} ->
        ctx = :crypto.hash_update(ctx, ["F", 0, Integer.to_string(mode), 0])
        hash_local_file(ctx, full)

      {:ok, file_info(type: :symlink)} ->
        case :file.read_link(full) do
          {:ok, target} ->
            {:ok, :crypto.hash_update(ctx, ["L", 0, :unicode.characters_to_binary(target), 0])}

          {:error, _} ->
            :fallback
        end

      {:ok, file_info(type: :directory)} ->
        :fallback

      {:ok, file_info(type: type, mode: mode)} ->
        {:ok,
         :crypto.hash_update(ctx, ["O", 0, Atom.to_string(type), 0, Integer.to_string(mode), 0])}

      {:error, :enoent} ->
        {:ok, :crypto.hash_update(ctx, ["M", 0])}

      {:error, _} ->
        :fallback
    end
  end

  defp hash_local_file(ctx, full) do
    case :file.open(full, [:read, :binary, :raw]) do
      {:ok, io} ->
        try do
          stream_file_hash(io, ctx)
        after
          :file.close(io)
        end

      {:error, :enoent} ->
        {:ok, :crypto.hash_update(ctx, ["M", 0])}

      {:error, _} ->
        :fallback
    end
  end

  defp stream_file_hash(io, ctx) do
    case :file.read(io, @hash_chunk_size) do
      {:ok, chunk} -> stream_file_hash(io, :crypto.hash_update(ctx, chunk))
      :eof -> {:ok, :crypto.hash_update(ctx, <<0>>)}
      {:error, _} -> :fallback
    end
  end

  def history(host, path, offset \\ 0), do: Workpane.Git.History.recent(host, path, offset)

  def valid_oid?(oid), do: is_binary(oid) and oid =~ ~r/\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z/

  defp discover_path(host, path, flag) do
    with {:ok, result} <- command(host, path, ["rev-parse", "--path-format=absolute", flag]),
         {:ok, value} <- absolute_output(result) do
      {:ok, value}
    end
  end

  defp absolute_output(%{exit_status: 0, stdout: output, stdout_truncated?: false})
       when byte_size(output) > 1 do
    case :binary.last(output) do
      ?\n ->
        path = binary_part(output, 0, byte_size(output) - 1)

        if Workpane.Backend.Command.absolute?(path),
          do: {:ok, path},
          else: Error.result(:unsupported)

      _ ->
        Error.result(:unsupported)
    end
  end

  defp absolute_output(_), do: Error.result(:git_failed)
end
