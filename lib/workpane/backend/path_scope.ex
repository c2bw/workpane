defmodule Workpane.Backend.PathScope do
  @moduledoc false

  require Record
  alias Workpane.Backend.{Command, Error, Local, SSH}

  Record.defrecordp(:file_info, Record.extract(:file_info, from_lib: "kernel/include/file.hrl"))

  @max_symlink_depth 40

  @spec canonical(term(), String.t()) :: Workpane.Backend.result(String.t())
  def canonical(:local, absolute) do
    if Command.absolute?(absolute) do
      resolve_local("/", String.split(absolute, "/", trim: true), 0)
    else
      Error.result(:invalid_input)
    end
  end

  def canonical(host, absolute) do
    if Command.absolute?(absolute) do
      with {:ok, result} <- run(host, "/", :realpath, [absolute], output_limit: 16_384) do
        decode_realpath(result)
      end
    else
      Error.result(:invalid_input)
    end
  end

  @doc "Resolves a workspace path and checks each canonical boundary."
  @spec resolve(term(), String.t(), String.t()) :: Workpane.Backend.result(String.t())
  def resolve(host, root, "") do
    with {:ok, ^root} <- canonical(host, root) do
      {:ok, root}
    else
      {:ok, _moved_root} -> Error.result(:outside_root)
      {:error, _} = error -> error
    end
  end

  def resolve(host, root, relative) do
    with :ok <- validate_relative(relative),
         {:ok, ^root} <- canonical(host, root),
         {:ok, absolute} <- canonical(host, join(root, relative)),
         true <- within?(absolute, root),
         :ok <- validate_relative(relative_to(absolute, root)) do
      {:ok, absolute}
    else
      false -> Error.result(:outside_root)
      {:ok, _moved_root} -> Error.result(:outside_root)
      {:error, _} = error -> error
    end
  end

  def validate_relative(""), do: :ok

  def validate_relative(path) when is_binary(path) do
    cond do
      byte_size(path) > 4_096 or not String.valid?(path) or :binary.match(path, <<0>>) != :nomatch ->
        Error.result(:invalid_input)

      Enum.any?(String.split(path, "/"), &(&1 in ["", ".", "..", ".git"])) ->
        Error.result(:outside_root)

      true ->
        :ok
    end
  end

  def validate_relative(_), do: Error.result(:invalid_input)

  def within?(path, "/"), do: String.starts_with?(path, "/")
  def within?(path, root), do: path == root or String.starts_with?(path, root <> "/")

  def relative_to(path, root) do
    if path == root, do: "", else: String.replace_prefix(path, join(root, ""), "")
  end

  def join("/", relative), do: "/" <> relative
  def join(root, relative), do: root <> "/" <> relative

  def run(:local, cwd, operation, args, opts), do: Local.run(:local, cwd, operation, args, opts)

  def run(%SSH{} = host, cwd, operation, args, opts),
    do: SSH.run(host, cwd, operation, args, opts)

  defp resolve_local(resolved, [], _depth) do
    case :file.read_link_info(resolved, [{:time, :posix}]) do
      {:ok, _} -> check_canonical_path(resolved)
      {:error, _} -> Error.result(:not_found)
    end
  end

  defp resolve_local(resolved, ["." | rest], depth),
    do: resolve_local(resolved, rest, depth)

  defp resolve_local(resolved, [".." | rest], depth),
    do: resolve_local(Path.dirname(resolved), rest, depth)

  defp resolve_local(resolved, [segment | rest], depth) do
    candidate = join(resolved, segment)

    case :file.read_link_info(candidate, [{:time, :posix}]) do
      {:ok, file_info(type: :symlink)} ->
        follow_symlink(resolved, candidate, rest, depth)

      {:ok, file_info(type: :directory)} ->
        resolve_local(candidate, rest, depth)

      {:ok, _other} when rest == [] ->
        check_canonical_path(candidate)

      {:ok, _other} ->
        Error.result(:not_found)

      {:error, _} ->
        Error.result(:not_found)
    end
  end

  defp follow_symlink(_resolved, _candidate, _rest, depth) when depth >= @max_symlink_depth,
    do: Error.result(:not_found)

  defp follow_symlink(resolved, candidate, rest, depth) do
    case :file.read_link(candidate) do
      {:ok, target} ->
        case :unicode.characters_to_binary(target) do
          binary when is_binary(binary) ->
            next_segments = String.split(binary, "/", trim: true) ++ rest

            if String.starts_with?(binary, "/"),
              do: resolve_local("/", next_segments, depth + 1),
              else: resolve_local(resolved, next_segments, depth + 1)

          _ ->
            Error.result(:unsupported)
        end

      {:error, _} ->
        Error.result(:not_found)
    end
  end

  defp check_canonical_path(path) do
    if Command.absolute?(path) and not Enum.member?(Path.split(path), ".git"),
      do: {:ok, path},
      else: Error.result(:outside_root)
  end

  defp decode_realpath(%{exit_status: 0, stdout: output, stdout_truncated?: false}) do
    case :binary.split(output, <<0>>) do
      [path, ""] -> check_canonical_path(path)
      _ -> Error.result(:unsupported)
    end
  end

  defp decode_realpath(%{stdout_truncated?: true}), do: Error.result(:too_large)
  defp decode_realpath(_), do: Error.result(:not_found)
end
