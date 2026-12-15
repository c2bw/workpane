defmodule Workpane.Backend.SSH.Files do
  @moduledoc false

  require Record
  alias Workpane.Backend.{Command, Error, Slots, SSH}

  Record.defrecordp(:file_info, Record.extract(:file_info, from_lib: "kernel/include/file.hrl"))

  @chunk_size 32_768
  @file_limit 2 * 1024 * 1024

  def stat(host, path) do
    SSH.with_sftp(host, [], fn channel, deadline, _ ->
      case :ssh_sftp.read_link_info(channel, String.to_charlist(path), Slots.remaining(deadline)) do
        {:ok, info} -> {:ok, metadata(info)}
        {:error, reason} -> map_error(reason)
      end
    end)
  end

  def list_dir(host, path, limit) do
    SSH.with_sftp(host, [], fn channel, deadline, _ ->
      case :ssh_sftp.opendir(channel, String.to_charlist(path), Slots.remaining(deadline)) do
        {:ok, handle} ->
          try do
            read_names(channel, handle, deadline, limit + 1, [])
          after
            :ssh_sftp.close(channel, handle, Slots.remaining(deadline))
          end

        {:error, reason} ->
          map_error(reason)
      end
    end)
  end

  def write_temp(host, path, bytes, mode) do
    SSH.with_sftp(host, [mutation: true], fn channel, deadline, _ ->
      path = String.to_charlist(path)

      with :ok <- :ssh_sftp.write_file(channel, path, bytes, Slots.remaining(deadline)),
           :ok <-
             :ssh_sftp.write_file_info(
               channel,
               path,
               file_info(mode: mode),
               Slots.remaining(deadline)
             ) do
        {:ok, :written}
      else
        {:error, reason} -> map_error(reason)
      end
    end)
  end

  def replace(host, temporary, target) do
    SSH.with_sftp(host, [mutation: true], fn channel, deadline, _ ->
      case :ssh_sftp.rename(
             channel,
             String.to_charlist(temporary),
             String.to_charlist(target),
             Slots.remaining(deadline)
           ) do
        :ok -> {:ok, :replaced}
        {:error, reason} when reason in [:timeout, :closed] -> Error.result(:outcome_unknown)
        {:error, reason} -> map_error(reason)
      end
    end)
  end

  def delete(host, target) do
    SSH.with_sftp(host, [mutation: true], fn channel, deadline, _ ->
      case :ssh_sftp.delete(channel, String.to_charlist(target), Slots.remaining(deadline)) do
        :ok -> {:ok, :deleted}
        {:error, reason} when reason in [:timeout, :closed] -> Error.result(:outcome_unknown)
        {:error, reason} -> map_error(reason)
      end
    end)
  end

  defp read_names(_channel, _handle, _deadline, 0, entries), do: {:ok, Enum.reverse(entries)}

  defp read_names(channel, handle, deadline, remaining, entries) do
    case :ssh_sftp.readdir(channel, handle, Slots.remaining(deadline)) do
      {:ok, names} ->
        batch =
          names
          |> Stream.reject(fn {name, _} -> name in [~c".", ~c".."] end)
          |> Enum.take(remaining)
          |> Enum.map(fn {name, attrs} ->
            info = attrs |> :ssh_sftp.attr_to_info() |> metadata()
            %{name: name_bytes(name), type: info.type}
          end)

        read_names(
          channel,
          handle,
          deadline,
          remaining - length(batch),
          Enum.reverse(batch, entries)
        )

      :eof ->
        {:ok, Enum.reverse(entries)}

      {:error, reason} ->
        map_error(reason)
    end
  end

  defp name_bytes(value) when is_list(value) or is_binary(value),
    do: :unicode.characters_to_binary(value)

  defp name_bytes(_), do: nil

  defp metadata(file_info(type: type, size: size, mode: mode)),
    do: %{type: type, size: size, mode: mode}

  @doc "Reads a validated absolute regular path with a hard byte limit."
  @spec read_file(SSH.t(), String.t(), Workpane.Backend.run_options()) ::
          Workpane.Backend.result(binary())
  def read_file(host, path, opts \\ []) do
    if Command.absolute?(path) do
      path = String.to_charlist(path)

      SSH.with_sftp(host, Keyword.put_new(opts, :output_limit, @file_limit), fn channel,
                                                                                deadline,
                                                                                limit ->
        with {:ok, file_info(type: :regular, size: size)} <-
               :ssh_sftp.read_link_info(channel, path, Slots.remaining(deadline)),
             true <- size <= limit,
             {:ok, handle} <-
               :ssh_sftp.open(channel, path, [:read, :binary], Slots.remaining(deadline)) do
          try do
            read(channel, handle, deadline, limit, [])
          after
            :ssh_sftp.close(channel, handle, Slots.remaining(deadline))
          end
        else
          {:ok, _} -> Error.result(:unsupported)
          false -> Error.result(:too_large)
          {:error, reason} -> map_error(reason)
        end
      end)
    else
      Error.result(:invalid_input)
    end
  end

  defp read(channel, handle, deadline, remaining, chunks) do
    count = min(@chunk_size, remaining + 1)

    case :ssh_sftp.read(channel, handle, count, Slots.remaining(deadline)) do
      {:ok, bytes} when byte_size(bytes) > remaining ->
        Error.result(:too_large)

      {:ok, <<>>} ->
        Error.result(:unsupported)

      {:ok, bytes} ->
        read(channel, handle, deadline, remaining - byte_size(bytes), [bytes | chunks])

      :eof ->
        {:ok, chunks |> Enum.reverse() |> IO.iodata_to_binary()}

      {:error, reason} ->
        map_error(reason)
    end
  end

  defp map_error(:no_such_file), do: Error.result(:not_found)
  defp map_error(:permission_denied), do: Error.result(:permission_denied)
  defp map_error(:timeout), do: Error.result(:timeout)
  defp map_error(:closed), do: Error.result(:disconnected)
  defp map_error(_), do: Error.result(:unsupported)
end
