defmodule Workpane.Files do
  @moduledoc "Root-scoped filesystem operations shared by workspace callers."

  alias Workpane.Backend.{Error, PathScope, SSH}

  @page_size 1_000
  @read_limit 2 * 1024 * 1024

  def directory(host, root, relative \\ "") do
    with {:ok, path} <- PathScope.resolve(host, root, relative),
         {:ok, %{type: :directory}} <- stat_absolute(host, path) do
      {:ok, path}
    else
      {:ok, _} -> Error.result(:invalid_input)
      {:error, _} = error -> error
    end
  end

  def list_dir(host, root, relative \\ "") do
    with {:ok, path} <- directory(host, root, relative),
         {:ok, entries, truncated?} <- list_absolute(host, path) do
      {supported, omitted} = Enum.split_with(entries, &supported_entry?/1)

      entries =
        supported
        |> Enum.reject(&(&1.name == ".git"))
        |> Enum.sort_by(&{&1.type != :directory, String.downcase(&1.name), &1.name})
        |> Enum.take(@page_size)

      {:ok,
       %{
         entries: entries,
         omitted: length(omitted),
         truncated?: truncated? or length(supported) > @page_size
       }}
    end
  end

  def stat(host, root, relative) do
    with {:ok, path} <- PathScope.resolve(host, root, relative), do: stat_absolute(host, path)
  end

  def read_file(host, root, relative, limit \\ @read_limit) when limit in 1..@read_limit do
    with {:ok, path} <- PathScope.resolve(host, root, relative) do
      read_resolved(host, path, limit)
    end
  end

  def read_resolved(host, path, limit \\ @read_limit) when limit in 1..@read_limit do
    with {:ok, %{type: :regular, size: size}} <- stat_absolute(host, path),
         true <- size <= limit do
      read_absolute(host, path, limit)
    else
      {:ok, _} -> Error.result(:unsupported)
      false -> Error.result(:too_large)
      {:error, _} = error -> error
    end
  end

  def discover(host, root, needle) when is_binary(needle) and byte_size(needle) <= 256 do
    if String.valid?(needle) do
      with {:ok, cwd} <- directory(host, root),
           {:ok, result} <- PathScope.run(host, cwd, :discover_files, [], output_limit: 524_288) do
        discover_result(result, needle)
      end
    else
      Error.result(:invalid_input)
    end
  end

  def search_text(host, root, query) when is_binary(query) and byte_size(query) in 1..256 do
    with {:ok, cwd} <- directory(host, root),
         {:ok, result} <- PathScope.run(host, cwd, :search_text, [query], output_limit: 1_048_576),
         true <- result.exit_status in [0, 1] do
      hits =
        result.stdout
        |> :binary.split("\n", [:global])
        |> Enum.drop(-1)
        |> Stream.flat_map(&search_hit/1)
        |> Enum.take(@page_size + 1)

      {:ok,
       %{
         hits: Enum.take(hits, @page_size),
         truncated?: result.stdout_truncated? or length(hits) > @page_size
       }}
    else
      false -> Error.result(:unsupported)
      {:error, _} = error -> error
    end
  end

  defp search_hit(record) do
    with {:ok,
          %{
            "type" => "match",
            "data" => %{
              "path" => %{"text" => path},
              "line_number" => number,
              "lines" => %{"text" => text}
            }
          }} <- Jason.decode(record),
         path = String.replace_prefix(path, "./", ""),
         :ok <- PathScope.validate_relative(path) do
      [%{path: path, line: number, text: text |> String.trim_trailing() |> String.slice(0, 280)}]
    else
      _ -> []
    end
  end

  defp discover_result(%{exit_status: status} = result, needle) when status in [0, 1] do
    needle = String.downcase(needle)
    paths = null_records(result.stdout)

    hits =
      paths
      |> Stream.filter(&(PathScope.validate_relative(&1) == :ok))
      |> Stream.filter(&String.contains?(String.downcase(&1), needle))
      |> Enum.take(@page_size + 1)

    {:ok,
     %{
       paths: Enum.take(hits, @page_size),
       truncated?: result.stdout_truncated? or length(hits) > @page_size
     }}
  end

  defp discover_result(_, _), do: Error.result(:unsupported)

  def stat_absolute(:local, path) do
    case File.lstat(path, time: :posix) do
      {:ok, info} -> {:ok, Map.take(info, [:type, :size, :mode])}
      {:error, reason} -> local_error(reason)
    end
  end

  def stat_absolute(%SSH{} = host, path), do: SSH.Files.stat(host, path)

  defp list_absolute(:local, path) do
    with {:ok, result} <- PathScope.run(:local, path, :list, [], output_limit: 524_288),
         true <- result.exit_status == 0 do
      entries =
        result.stdout
        |> null_records()
        |> Enum.chunk_every(2, 2, :discard)
        |> Enum.take(@page_size + 1)
        |> Enum.map(fn [type, name] -> %{name: name, type: local_type(type)} end)

      {:ok, entries, result.stdout_truncated?}
    else
      false -> Error.result(:permission_denied)
      {:error, _} = error -> error
    end
  end

  defp list_absolute(%SSH{} = host, path) do
    with {:ok, entries} <- SSH.Files.list_dir(host, path, @page_size), do: {:ok, entries, false}
  end

  defp null_records(bytes), do: bytes |> :binary.split(<<0>>, [:global]) |> Enum.drop(-1)

  defp supported_entry?(%{name: name}) do
    is_binary(name) and String.valid?(name) and name not in ["", ".", ".."] and
      :binary.match(name, ["/", <<0>>]) == :nomatch
  end

  defp local_type("d"), do: :directory
  defp local_type("f"), do: :regular
  defp local_type("l"), do: :symlink
  defp local_type(_), do: :other

  defp read_absolute(:local, path, limit) do
    case File.open(path, [:read, :binary], fn device -> IO.binread(device, limit + 1) end) do
      {:ok, :eof} -> {:ok, ""}
      {:ok, data} when is_binary(data) and byte_size(data) <= limit -> {:ok, data}
      {:ok, {:error, reason}} -> local_error(reason)
      {:ok, _} -> Error.result(:too_large)
      {:error, reason} -> local_error(reason)
    end
  end

  defp read_absolute(%SSH{} = host, path, limit),
    do: SSH.Files.read_file(host, path, output_limit: limit)

  defp local_error(:enoent), do: Error.result(:not_found)
  defp local_error(:eacces), do: Error.result(:permission_denied)
  defp local_error(:eperm), do: Error.result(:permission_denied)
  defp local_error(_), do: Error.result(:unsupported)
end
