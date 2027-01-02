defmodule Workpane.Backend.SSH.Files do
  @moduledoc false

  alias Workpane.Backend.{Command, Error, Slots, SSH}

  @file_limit 2 * 1024 * 1024
  # SShip reads a whole directory before it returns, so this bounds its memory.
  @max_entries 100_000

  def stat(host, path) do
    run(host, [], fn timeout, _ ->
      with {:ok, stat} <- SShip.lstat(host.sftp, path, timeout: timeout),
           do: {:ok, Map.take(stat, [:type, :size, :mode])}
    end)
  end

  @doc "Returns up to one entry more than `limit`, so the caller can tell there are more."
  def list_dir(host, path, limit) do
    run(host, [], fn timeout, _ ->
      with {:ok, entries} <-
             SShip.list_dir(host.sftp, path, max_entries: @max_entries, max_time: timeout) do
        {:ok, entries |> Enum.take(limit + 1) |> Enum.map(&%{name: &1.name, type: &1.stat.type})}
      end
    end)
  end

  def write_temp(host, path, bytes, mode) do
    run(host, [mutation: true], fn timeout, _ ->
      with :ok <- SShip.write_file(host.sftp, path, bytes, mode: mode, max_time: timeout),
           do: {:ok, :written}
    end)
  end

  def replace(host, temporary, target) do
    run(host, [mutation: true], fn timeout, _ ->
      with :ok <- SShip.rename(host.sftp, temporary, target, timeout: timeout),
           do: {:ok, :replaced}
    end)
  end

  def delete(host, target) do
    run(host, [mutation: true], fn timeout, _ ->
      with :ok <- SShip.delete(host.sftp, target, timeout: timeout), do: {:ok, :deleted}
    end)
  end

  @doc "Reads a validated absolute regular path with a hard byte limit."
  @spec read_file(SSH.t(), String.t(), Workpane.Backend.run_options()) ::
          Workpane.Backend.result(binary())
  def read_file(host, path, opts \\ []) do
    if Command.absolute?(path) do
      run(host, Keyword.put_new(opts, :output_limit, @file_limit), fn timeout, limit ->
        SShip.read_file(host.sftp, path, type: :regular, max_bytes: limit, max_time: timeout)
      end)
    else
      Error.result(:invalid_input)
    end
  end

  defp run(host, opts, fun) do
    Slots.run(host.endpoint, opts, fn _started, deadline, limit ->
      with {:error, %SShip.Error{} = error} <- fun.(max(Slots.remaining(deadline), 1), limit),
           do: map_error(error)
    end)
  end

  defp map_error(%{outcome: :unknown}), do: Error.result(:outcome_unknown)

  defp map_error(%{reason: :closed}), do: Error.result(:disconnected)

  defp map_error(%{reason: reason})
       when reason in [
              :not_found,
              :permission_denied,
              :timeout,
              :too_large,
              :disconnected,
              :busy
            ],
       do: Error.result(reason)

  defp map_error(_), do: Error.result(:unsupported)
end
