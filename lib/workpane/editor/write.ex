defmodule Workpane.Editor.Write do
  @moduledoc "Guarded local and SFTP atomic replacement of regular files."

  import Bitwise
  require Record
  alias Workpane.Files
  alias Workpane.Backend.{Error, PathScope, SSH}

  Record.defrecordp(:file_info, Record.extract(:file_info, from_lib: "kernel/include/file.hrl"))

  def identity(:local, path) do
    case :file.read_link_info(path, [{:time, :posix}]) do
      {:ok,
       file_info(
         mode: mode,
         uid: uid,
         gid: gid,
         links: links,
         major_device: device,
         inode: inode
       )} ->
        {:ok,
         %{
           mode: mode,
           uid: Integer.to_string(uid),
           gid: Integer.to_string(gid),
           links: links,
           device: Integer.to_string(device),
           inode: Integer.to_string(inode)
         }}

      {:error, _} ->
        Error.result(:not_found)
    end
  end

  def identity(host, path) do
    result = PathScope.run(host, "/", :file_identity, [path], output_limit: 512)

    with {:ok, %{exit_status: 0, stdout: output, stdout_truncated?: false}} <- result,
         [mode, uid, gid, links, device, inode, ""] <- :binary.split(output, <<0>>, [:global]),
         {mode, ""} <- Integer.parse(mode, 16),
         {links, ""} <- Integer.parse(links) do
      {:ok, %{mode: mode, uid: uid, gid: gid, links: links, device: device, inode: inode}}
    else
      {:ok, %{exit_status: _}} -> Error.result(:not_found)
      {:error, _} = error -> error
      _ -> Error.result(:unsupported)
    end
  end

  def identity_hash(metadata),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(metadata, [:deterministic]))

  def replace(host, root, path, expected_hash, expected_identity, bytes) do
    with {:ok, target, info} <- verify(host, root, path, expected_hash, expected_identity),
         directory = Path.dirname(target),
         {:ok, temp} <- temporary(host, directory) do
      try do
        temp_path = Path.join(directory, temp)

        with {:ok, :written} <- write_temporary(host, temp_path, bytes, band(info.mode, 0o777)),
             {:ok, temp_info} <- identity(host, temp_path),
             :ok <- same_owner(info, temp_info),
             {:ok, ^target, ^info} <- verify(host, root, path, expected_hash, expected_identity),
             {:ok, :replaced} <- atomic_replace(host, temp_path, target) do
          verify_replacement(host, root, path, bytes)
        else
          {:ok, _, _} -> Error.result(:conflict)
          {:error, _} = error -> error
        end
      after
        PathScope.run(host, directory, :remove_temp, [temp], mutation: true, output_limit: 256)
      end
    end
  end

  def create(host, root, relative, kind) when kind in [:file, :directory] do
    with true <- relative != "" and PathScope.validate_relative(relative) == :ok,
         parent = Path.dirname(relative),
         parent = if(parent == ".", do: "", else: parent),
         {:ok, folder} <- Files.directory(host, root, parent),
         true <- folder == if(parent == "", do: root, else: PathScope.join(root, parent)) do
      create_entry(host, folder, Path.basename(relative), kind)
    else
      false -> Error.result(:outside_root)
      {:error, _} = error -> error
    end
  end

  def delete(host, root, relative) do
    with true <- relative != "" and PathScope.validate_relative(relative) == :ok,
         {:ok, target} <- PathScope.resolve(host, root, relative),
         true <- target == PathScope.join(root, relative),
         {:ok, %{type: :regular}} <- Files.stat_absolute(host, target) do
      delete_file(host, target)
    else
      false -> Error.result(:outside_root)
      {:ok, _} -> Error.result(:unsupported)
      {:error, _} = error -> error
    end
  end

  defp verify(host, root, path, expected_hash, expected_identity) do
    with {:ok, target} <- PathScope.resolve(host, root, path),
         true <- target == PathScope.join(root, path),
         {:ok, info} <- identity(host, target),
         :ok <- writable_regular(info),
         true <- identity_hash(info) == expected_identity,
         {:ok, current} <- Files.read_resolved(host, target),
         true <- :crypto.hash(:sha256, current) == expected_hash do
      {:ok, target, info}
    else
      false -> Error.result(:conflict)
      {:error, %Error{code: :not_found}} -> Error.result(:conflict)
      {:error, _} = error -> error
    end
  end

  defp writable_regular(info) do
    cond do
      band(info.mode, 0o170000) != 0o100000 or band(info.mode, 0o7000) != 0 or info.links != 1 ->
        Error.result(:unsupported)

      band(info.mode, 0o222) == 0 ->
        Error.result(:permission_denied)

      true ->
        :ok
    end
  end

  defp same_owner(left, right) do
    if {left.uid, left.gid} == {right.uid, right.gid}, do: :ok, else: Error.result(:unsupported)
  end

  defp temporary(host, directory) do
    with {:ok, result} <-
           PathScope.run(host, directory, :temporary_file, [], mutation: true, output_limit: 256),
         true <- result.exit_status == 0 and not result.stdout_truncated?,
         name <- String.trim_trailing(result.stdout, "\n"),
         true <- name =~ ~r/\A\.\/\.workpane\.[A-Za-z0-9]{12}\z/ do
      {:ok, name}
    else
      false -> Error.result(:permission_denied)
      {:error, _} = error -> error
    end
  end

  defp write_temporary(:local, path, bytes, mode) do
    case File.open(path, [:write, :binary], fn device ->
           with :ok <- IO.binwrite(device, bytes),
                :ok <- File.chmod(path, mode),
                do: :file.sync(device)
         end) do
      {:ok, :ok} -> {:ok, :written}
      _ -> Error.result(:permission_denied)
    end
  end

  defp write_temporary(%SSH{} = host, path, bytes, mode),
    do: SSH.Files.write_temp(host, path, bytes, mode)

  defp atomic_replace(:local, temporary, target) do
    case File.rename(temporary, target) do
      :ok -> sync_parent(target)
      {:error, _} -> Error.result(:permission_denied)
    end
  end

  defp atomic_replace(%SSH{} = host, temporary, target),
    do: SSH.Files.replace(host, temporary, target)

  defp delete_file(:local, target) do
    case File.rm(target) do
      :ok ->
        {:ok, :deleted}

      {:error, :enoent} ->
        Error.result(:not_found)

      {:error, reason} when reason in [:eacces, :eperm, :erofs] ->
        Error.result(:permission_denied)

      {:error, _} ->
        Error.result(:unsupported)
    end
  end

  defp delete_file(%SSH{} = host, target), do: SSH.Files.delete(host, target)

  defp sync_parent(target) do
    result =
      case :file.open(target |> Path.dirname() |> String.to_charlist(), [:read, :raw, :directory]) do
        {:ok, directory} ->
          try do
            :file.sync(directory)
          after
            :file.close(directory)
          end

        {:error, _} = error ->
          error
      end

    case result do
      :ok -> {:ok, :replaced}
      {:error, reason} when reason in [:einval, :enotsup] -> {:ok, :replaced}
      {:error, _} -> Error.result(:outcome_unknown)
    end
  end

  defp verify_replacement(host, root, path, bytes) do
    with {:ok, ^bytes} <- Files.read_file(host, root, path),
         {:ok, info} <- identity(host, PathScope.join(root, path)) do
      {:ok, identity_hash(info)}
    else
      _ -> Error.result(:outcome_unknown)
    end
  end

  defp create_entry(host, folder, name, :directory),
    do: run_create(host, folder, :make_directory, [name])

  defp create_entry(host, folder, name, :file) do
    with {:ok, temp} <- temporary(host, folder) do
      try do
        run_create(host, folder, :create_file, [temp, name])
      after
        PathScope.run(host, folder, :remove_temp, [temp], mutation: true, output_limit: 256)
      end
    end
  end

  defp run_create(host, folder, operation, args) do
    case PathScope.run(host, folder, operation, args, mutation: true, output_limit: 512) do
      {:ok, %{exit_status: 0}} ->
        {:ok, :created}

      {:ok, _} ->
        target = PathScope.join(folder, List.last(args))

        case Files.stat_absolute(host, target) do
          {:ok, _} -> Error.result(:conflict)
          {:error, _} -> Error.result(:permission_denied)
        end

      {:error, _} = error ->
        error
    end
  end
end
