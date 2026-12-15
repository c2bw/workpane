defmodule Workpane.Git do
  @moduledoc "Native Git operations on the host that owns a worktree."

  alias Workpane.Backend.{Error, PathScope}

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

  def status(host, path) do
    with {:ok, result} <-
           command(host, path, [
             "status",
             "--porcelain=v2",
             "--branch",
             "-z",
             "--untracked-files=all"
           ]) do
      case result do
        %{exit_status: 0, stdout_truncated?: false, stdout: output} ->
          Workpane.Git.Status.parse(output)

        %{stdout_truncated?: true} ->
          Error.result(:too_large)

        _ ->
          Error.result(:git_failed)
      end
    end
  end

  def history(host, path, offset \\ 0) when offset in 0..10_000 do
    args = ["log", "--max-count=25", "--skip=#{offset}", "-z", "--format=%H%x00%an%x00%aI%x00%s"]

    with {:ok, result} <- command(host, path, args, output_limit: 262_144) do
      case result do
        %{exit_status: 0, stdout_truncated?: false, stdout: output} ->
          commits =
            output
            |> :binary.split(<<0>>, [:global])
            |> Enum.drop(-1)
            |> Enum.chunk_every(4, 4, :discard)
            |> Enum.map(fn [oid, author, date, subject] ->
              %{
                oid: oid,
                author: safe_label(author),
                date: safe_label(date),
                subject: safe_label(subject)
              }
            end)

          {:ok, commits}

        %{exit_status: 128, stderr: "fatal: your current branch " <> _} ->
          {:ok, []}

        %{stdout_truncated?: true} ->
          Error.result(:too_large)

        _ ->
          Error.result(:git_failed)
      end
    end
  end

  def valid_oid?(oid), do: is_binary(oid) and oid =~ ~r/\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z/
  defp safe_label(bytes), do: if(String.valid?(bytes), do: bytes, else: "(unsupported encoding)")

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
