defmodule Workpane.Backend.Command do
  @moduledoc false
  alias Workpane.Backend.Error

  @environment [
    {"LC_ALL", "C"},
    {"GIT_TERMINAL_PROMPT", "0"},
    {"GIT_ASKPASS", "/bin/false"},
    {"SSH_ASKPASS_REQUIRE", "never"},
    {"GIT_EDITOR", "false"},
    {"GIT_MERGE_AUTOEDIT", "no"},
    {"GIT_SEQUENCE_EDITOR", "false"},
    {"GIT_LITERAL_PATHSPECS", "1"},
    {"GIT_PAGER", "cat"},
    {"GIT_OPTIONAL_LOCKS", "0"}
  ]

  def environment, do: @environment

  def argv(cwd, operation, args) do
    with true <- absolute?(cwd),
         true <- is_list(args) and Enum.all?(args, &valid_arg?/1),
         {:ok, argv} <- executable(operation, args) do
      {:ok, argv}
    else
      _ -> Error.result(:invalid_input)
    end
  end

  def remote(cwd, argv, timeout_ms) do
    env =
      Enum.map_join(@environment, " ", fn {name, value} -> name <> "=" <> quote_arg(value) end)

    invocation = Enum.map_join(argv, " ", &quote_arg/1)

    seconds = div(timeout_ms, 1_000)
    milliseconds = timeout_ms |> rem(1_000) |> Integer.to_string() |> String.pad_leading(3, "0")
    duration = "#{seconds}.#{milliseconds}s"

    "cd -P " <>
      quote_arg(cwd) <>
      " && exec env " <>
      env <>
      " timeout --kill-after=1s " <> duration <> " " <> invocation <> " </dev/null"
  end

  def absolute?(path), do: valid_arg?(path) and String.starts_with?(path, "/")

  defp executable(:git, args), do: {:ok, ["git", "--no-pager", "-c", "color.ui=false" | args]}

  # Stage into a disposable index and object directory, using the repository's existing objects.
  defp executable(:git_worktree_tree, []) do
    script = ~S"""
    set -eu
    index=$(git rev-parse --path-format=absolute --git-path index)
    objects=$(git rev-parse --path-format=absolute --git-path objects)
    snapshot=$(mktemp -d)
    trap 'rm -rf -- "$snapshot"' EXIT

    mkdir -p -- "$snapshot/objects/info"
    ln -s -- "$objects" "$snapshot/repository-objects"
    printf '%s\n' ../repository-objects > "$snapshot/objects/info/alternates"
    if [ -e "$index" ]; then
      cp -- "$index" "$snapshot/index"
    fi

    export GIT_INDEX_FILE="$snapshot/index" GIT_OBJECT_DIRECTORY="$snapshot/objects"
    git -c core.hooksPath=/dev/null -c core.splitIndex=false add -A
    git -c core.hooksPath=/dev/null -c core.splitIndex=false write-tree
    """

    {:ok, ["sh", "-c", script]}
  end

  defp executable(:list, []),
    do: {:ok, ["find", "-P", ".", "-mindepth", "1", "-maxdepth", "1", "-printf", "%y\\0%f\\0"]}

  defp executable(:discover_files, []),
    do: {:ok, ["rg", "--no-config", "--files", "--null", "--hidden", "--glob", "!.git"]}

  defp executable(:search_text, [query]),
    do:
      {:ok,
       [
         "rg",
         "--no-config",
         "--json",
         "--fixed-strings",
         "--hidden",
         "--glob",
         "!.git",
         "--max-count",
         "40",
         "--",
         query,
         "."
       ]}

  defp executable(:probe, []),
    do: {:ok, ["sh", "-c", "command -v git; command -v rg; command -v inotifywait; exit 0"]}

  defp executable(:file_identity, [path]),
    do: {:ok, ["stat", "--printf=%f\\0%u\\0%g\\0%h\\0%d\\0%i\\0", "--", path]}

  defp executable(:create_file, [temp, name]) do
    if temporary?(temp) and basename?(name),
      do: {:ok, ["ln", "-T", "--", temp, name]},
      else: :error
  end

  defp executable(:make_directory, [name]) do
    if basename?(name), do: {:ok, ["mkdir", "--", name]}, else: :error
  end

  defp executable(:realpath, [path]), do: {:ok, ["realpath", "-e", "-z", "--", path]}
  defp executable(:temporary_file, []), do: {:ok, ["mktemp", "--", "./.workpane.XXXXXXXXXXXX"]}

  defp executable(:remove_temp, [path]) do
    if temporary?(path), do: {:ok, ["rm", "-f", "--", path]}, else: :error
  end

  defp executable(_, _), do: :error

  defp basename?(path),
    do: path not in ["", ".", "..", ".git"] and not String.contains?(path, "/")

  defp temporary?(path), do: path =~ ~r/\A\.\/\.workpane\.[A-Za-z0-9]{12}\z/

  defp valid_arg?(arg),
    do:
      is_binary(arg) and byte_size(arg) <= 131_072 and String.valid?(arg) and
        :binary.match(arg, <<0>>) == :nomatch

  defp quote_arg(arg), do: "'" <> String.replace(arg, "'", "'\\''") <> "'"
end
