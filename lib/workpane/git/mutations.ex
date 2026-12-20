defmodule Workpane.Git.Mutations do
  @moduledoc "Validated, noninteractive Git mutations."

  alias Workpane.Git
  alias Workpane.Git.{Flow, Status}
  alias Workpane.Backend.{Error, PathScope}

  @ordinary_timeout 10_000
  @network_timeout 120_000

  def execute(host, cwd, {:commit, message}, %Status{} = expected) do
    with {:ok, current} <- Git.status(host, cwd),
         {:ok, mode} <- commit_mode(message, expected, current) do
      case mode do
        :staged ->
          run_mutation(host, cwd, ["commit", "--message", message], @ordinary_timeout)

        :stage_all ->
          with {:ok, _} <- run_mutation(host, cwd, ["add", "-A"], @ordinary_timeout) do
            run_mutation(host, cwd, ["commit", "--message", message], @ordinary_timeout)
          end
      end
    end
  end

  def execute(host, cwd, request, %Status{} = expected) do
    with {:ok, current} <- Git.status(host, cwd, snapshot_worktree: false),
         {:ok, argv, timeout} <- arguments(host, cwd, request, expected, current) do
      run_mutation(host, cwd, argv, timeout)
    end
  end

  def execute(_, _, _, _), do: Error.result(:conflict)

  defp run_mutation(host, cwd, argv, timeout) do
    with {:ok, result} <-
           Git.command(host, cwd, argv, mutation: true, timeout: timeout, output_limit: 16_384) do
      confirmed(result)
    end
  end

  defp commit_mode(message, expected, current) do
    cond do
      not valid_message?(message) ->
        Error.result(:invalid_input)

      unchanged_head(expected, current) != :ok or current.conflicted > 0 ->
        Error.result(:conflict)

      current.staged > 0 ->
        if staged_index(expected) == staged_index(current),
          do: {:ok, :staged},
          else: Error.result(:conflict)

      current.unstaged > 0 or current.untracked > 0 ->
        if expected.staged == 0 and is_binary(expected.worktree_tree) and
             expected.worktree_tree == current.worktree_tree and
             worktree_entries(expected) == worktree_entries(current),
           do: {:ok, :stage_all},
           else: Error.result(:conflict)

      true ->
        Error.result(:conflict)
    end
  end

  defp arguments(_, _, {operation, %Status.Entry{} = displayed}, expected, current)
       when operation in [:stage, :unstage] do
    with :ok <- unchanged_head(expected, current),
         %Status.Entry{} = observed <- Enum.find(current.entries, &(&1.path == displayed.path)),
         true <- observed == displayed and eligible?(operation, observed),
         {:ok, paths} <- selected_paths(observed) do
      argv =
        case {operation, current.state} do
          {:stage, _} -> ["add", "-A", "--" | paths]
          {:unstage, :unborn} -> ["rm", "--cached", "-f", "--ignore-unmatch", "--" | paths]
          {:unstage, _} -> ["restore", "--source=HEAD", "--staged", "--" | paths]
        end

      {:ok, argv, @ordinary_timeout}
    else
      {:error, _} = error -> error
      _ -> Error.result(:conflict)
    end
  end

  defp arguments(host, cwd, {operation, branch}, expected, current)
       when operation in [:switch, :create_branch] do
    with :ok <- unchanged_head(expected, current),
         true <- current.entries == [],
         :ok <- validate_branch(host, cwd, branch) do
      argv =
        if operation == :switch,
          do: ["switch", "--no-guess", "--", branch],
          else: ["switch", "-c", branch]

      {:ok, argv, @ordinary_timeout}
    else
      false -> Error.result(:conflict)
      {:error, _} = error -> error
    end
  end

  defp arguments(host, cwd, {:merge, branch}, expected, current) do
    with :ok <- unchanged_head(expected, current),
         true <- current.state == :attached and current.entries == [],
         :ok <- validate_branch(host, cwd, branch),
         ref = "refs/heads/" <> branch,
         {:ok, %{exit_status: 0}} <-
           Git.command(host, cwd, ["show-ref", "--verify", "--quiet", "--", ref]) do
      {:ok, ["merge", "--no-edit", "--no-autostash", "--", ref], @ordinary_timeout}
    else
      false -> Error.result(:conflict)
      {:error, _} = error -> error
      {:ok, _} -> Error.result(:invalid_input)
    end
  end

  defp arguments(host, cwd, {:fetch, remote}, _, _) do
    with :ok <- validate_remote(host, cwd, remote),
         do: {:ok, ["fetch", "--", remote], @network_timeout}
  end

  defp arguments(
         host,
         cwd,
         {:git_flow, action, topic, name, %{tag: tag, retention: retention} = options},
         expected,
         current
       )
       when action in ~w(start finish) and topic in ~w(feature release hotfix) and
              tag in ~w(default skip) and retention in ~w(remove keep) do
    with :ok <- unchanged_head(expected, current),
         true <- current.state == :attached and current.entries == [],
         :ok <- validate_branch(host, cwd, name),
         {:ok, argv} <- Flow.arguments(host, cwd, action, topic, name, options) do
      {:ok, argv, @ordinary_timeout}
    else
      false -> Error.result(:conflict)
      {:error, _} = error -> error
    end
  end

  defp arguments(host, cwd, {operation, remote, branch}, expected, current)
       when operation in [:pull, :push] do
    with :ok <- unchanged_head(expected, current),
         true <- current.state == :attached,
         :ok <- validate_remote(host, cwd, remote),
         :ok <- validate_branch(host, cwd, branch) do
      argv =
        case operation do
          :pull ->
            [
              "pull",
              "--ff-only",
              "--no-rebase",
              "--no-autostash",
              "--",
              remote,
              "refs/heads/" <> branch
            ]

          :push ->
            ["push", "--porcelain", "--", remote, "HEAD:refs/heads/" <> branch]
        end

      {:ok, argv, @network_timeout}
    else
      false -> Error.result(:conflict)
      {:error, _} = error -> error
    end
  end

  defp arguments(_, _, _, _, _), do: Error.result(:invalid_input)

  defp eligible?(:stage, entry), do: entry.kind != :conflict and entry.worktree != "."

  defp eligible?(:unstage, entry),
    do: entry.kind not in [:conflict, :untracked] and entry.index != "."

  defp selected_paths(entry) do
    paths = [entry.path, entry.original_path] |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if entry.supported? and
         Enum.all?(paths, &(&1 != "" and PathScope.validate_relative(&1) == :ok)),
       do: {:ok, paths},
       else: Error.result(:unsupported)
  end

  defp staged_index(status) do
    status.entries
    |> Stream.filter(&eligible?(:unstage, &1))
    |> Map.new(&{&1.path, {&1.index, &1.index_oid, &1.index_mode, &1.original_path}})
  end

  defp worktree_entries(status) do
    status.entries
    |> Stream.filter(&eligible?(:stage, &1))
    |> Map.new(&{&1.path, {&1.kind, &1.worktree, &1.original_path}})
  end

  defp unchanged_head(left, right) do
    if {left.head, left.branch, left.state} == {right.head, right.branch, right.state},
      do: :ok,
      else: Error.result(:conflict)
  end

  defp valid_message?(message) do
    is_binary(message) and byte_size(message) in 1..16_384 and String.valid?(message) and
      :binary.match(message, <<0>>) == :nomatch and String.trim(message) != ""
  end

  defp validate_remote(host, cwd, remote) do
    with true <- valid_ref_component?(remote),
         {:ok, %{exit_status: 0, stdout: output, stdout_truncated?: false}} <-
           Git.command(host, cwd, ["remote"], output_limit: 16_384),
         true <- remote in :binary.split(output, "\n", [:global]) do
      :ok
    else
      {:error, _} = error -> error
      _ -> Error.result(:invalid_input)
    end
  end

  defp validate_branch(host, cwd, branch) do
    with true <- valid_ref_component?(branch),
         {:ok, %{exit_status: 0}} <-
           Git.command(host, cwd, ["check-ref-format", "--branch", branch], output_limit: 512) do
      :ok
    else
      {:error, _} = error -> error
      _ -> Error.result(:invalid_input)
    end
  end

  defp valid_ref_component?(value) do
    is_binary(value) and byte_size(value) in 1..200 and
      Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9._\/-]*\z/, value)
  end

  defp confirmed(%{exit_status: 0} = result), do: {:ok, message(result)}
  defp confirmed(result), do: Error.result(:git_failed, message(result))

  defp message(result) do
    bytes = if result.stderr != "", do: result.stderr, else: result.stdout

    if String.valid?(bytes) do
      bytes
      |> String.replace(~r/[\x00-\x08\x0B-\x1F\x7F-\x9F]/u, "�")
      |> String.replace(~r/([a-z][a-z0-9+.-]*:\/\/)[^\s\/@]+@/i, "\\1[redacted]@")
      |> String.trim()
      |> String.slice(0, 1_500)
    else
      ""
    end
  end
end
