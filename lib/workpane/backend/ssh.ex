defmodule Workpane.Backend.SSH do
  @moduledoc "Verified OTP SSH connections with bounded exec and SFTP channels."

  @behaviour Workpane.Backend
  alias Workpane.Backend.{Command, Error, Output, Slots}
  alias Workpane.Backend.SSH.{KeyCallback, Target}

  @enforce_keys [:connection, :endpoint, :sftp]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          connection: pid(),
          endpoint: {String.t(), :inet.port_number()},
          sftp: Hawser.t()
        }

  @spec connect(Target.t(), pos_integer()) :: Workpane.Backend.result(t())
  def connect(%Target{} = target, timeout \\ 5_000) when timeout in 1..30_000 do
    ref = make_ref()

    with true <- valid_target?(target),
         true <- valid_identity?(target.identity) do
      options = [
        user: String.to_charlist(target.user),
        key_cb: {KeyCallback, [workpane: %{target: target, owner: self(), ref: ref}]},
        pref_public_key_algs: [:"ssh-ed25519"],
        auth_methods: ~c"publickey",
        user_interaction: false,
        silently_accept_hosts: false,
        save_accepted_host: false,
        connect_timeout: timeout,
        idle_time: :infinity,
        alive: %{count_max: 3, interval: 30_000}
      ]

      options =
        case target.identity do
          {:directory, path} -> Keyword.put(options, :user_dir, String.to_charlist(path))
          {:agent, _} -> options
        end

      case :ssh.connect(String.to_charlist(target.host), target.port, options, timeout) do
        {:ok, connection} ->
          open_sftp(connection, {target.host, target.port})

        {:error, reason} ->
          connect_error(ref, target.trusted_key, reason)
      end
    else
      _ -> Error.result(:invalid_input)
    end
  end

  # Opens no channel yet. The session ends with the connection.
  defp open_sftp(connection, endpoint) do
    case Hawser.open(connection) do
      {:ok, sftp} ->
        {:ok, %__MODULE__{connection: connection, endpoint: endpoint, sftp: sftp}}

      {:error, _} ->
        :ssh.close(connection)
        Error.result(:disconnected)
    end
  end

  def close(%__MODULE__{connection: connection, sftp: sftp}) do
    Hawser.close(sftp)
    :ssh.close(connection)
  end

  @impl true
  def run(%__MODULE__{} = host, cwd, operation, args, opts \\ []) do
    with {:ok, argv} <- Command.argv(cwd, operation, args) do
      Slots.run(host.endpoint, opts, fn started, deadline, limit ->
        run_exec(host.connection, cwd, argv, started, deadline, limit, opts)
      end)
    end
  end

  @doc "Opens one SFTP channel for an internal bounded filesystem operation."
  def with_sftp(%__MODULE__{} = host, opts, callback) do
    Slots.run(host.endpoint, opts, fn _started, deadline, limit ->
      case :ssh_sftp.start_channel(host.connection,
             timeout: Slots.remaining(deadline),
             sftp_vsn: 3
           ) do
        {:ok, channel} ->
          try do
            callback.(channel, deadline, limit)
          after
            :ssh_sftp.stop_channel(channel)
          end

        {:error, :timeout} ->
          Error.result(:timeout)

        {:error, :closed} ->
          Error.result(:disconnected)

        {:error, _} ->
          Error.result(:unsupported)
      end
    end)
  end

  defp run_exec(connection, cwd, argv, started, deadline, limit, opts) do
    case :ssh_connection.session_channel(connection, 32_768, 16_384, Slots.remaining(deadline)) do
      {:ok, channel} ->
        try do
          remaining = Slots.remaining(deadline)
          command = Command.remote(cwd, argv, max(remaining, 1))

          case :ssh_connection.exec(connection, channel, command, remaining) do
            :success ->
              collect(connection, channel, Output.new(limit), nil, started, deadline, opts)

            :failure ->
              Error.result(:unsupported)

            {:error, :timeout} ->
              Slots.interrupted(:timeout, opts)

            {:error, _} ->
              Slots.interrupted(:disconnected, opts)
          end
        after
          :ssh_connection.close(connection, channel)
        end

      {:error, :timeout} ->
        Error.result(:timeout)

      {:open_error, _, _, _} ->
        Error.result(:busy)

      {:error, _} ->
        Error.result(:disconnected)
    end
  end

  defp collect(connection, channel, output, status, started, deadline, opts) do
    remaining = Slots.remaining(deadline)

    if remaining == 0 do
      Slots.interrupted(:timeout, opts)
    else
      receive do
        {:ssh_cm, ^connection, {:data, ^channel, type, bytes}} when type in [0, 1] ->
          :ssh_connection.adjust_window(connection, channel, byte_size(bytes))
          stream = if type == 0, do: :stdout, else: :stderr

          collect(
            connection,
            channel,
            Output.append(output, stream, bytes),
            status,
            started,
            deadline,
            opts
          )

        {:ssh_cm, ^connection, {:exit_status, ^channel, exit_status}} ->
          collect(connection, channel, output, exit_status, started, deadline, opts)

        {:ssh_cm, ^connection, {:eof, ^channel}} ->
          collect(connection, channel, output, status, started, deadline, opts)

        {:ssh_cm, ^connection, {:closed, ^channel}} when is_integer(status) ->
          Output.result(output, status, started)

        {:ssh_cm, ^connection, {:closed, ^channel}} ->
          Slots.interrupted(:disconnected, opts)

        {:ssh_cm, ^connection, {:exit_signal, ^channel, _, _, _}} ->
          Slots.interrupted(:disconnected, opts)
      after
        remaining -> Slots.interrupted(:timeout, opts)
      end
    end
  end

  defp connect_error(ref, trusted_key, reason) do
    receive do
      {^ref, candidate} ->
        Error.result(if(trusted_key, do: :host_key_changed, else: :untrusted_host), candidate)
    after
      0 -> map_connect_error(reason)
    end
  end

  defp map_connect_error(:timeout), do: Error.result(:timeout)

  defp map_connect_error(~c"Unable to connect using the available authentication methods"),
    do: Error.result(:authentication_failed)

  defp map_connect_error(_), do: Error.result(:disconnected)

  defp valid_target?(target) do
    is_binary(target.host) and byte_size(target.host) in 1..253 and
      target.host =~ ~r/\A[a-zA-Z0-9.:-]+\z/ and target.port in 1..65_535 and
      is_binary(target.user) and target.user =~ ~r/\A[a-zA-Z0-9_.-]{1,64}\z/
  end

  defp valid_identity?({type, path}) when type in [:directory, :agent],
    do: Command.absolute?(path)

  defp valid_identity?(_), do: false
end
