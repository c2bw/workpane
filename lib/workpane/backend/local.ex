defmodule Workpane.Backend.Local do
  @moduledoc "Executes internal operations with native argv on the local host."

  @behaviour Workpane.Backend
  alias Workpane.Backend.{Command, Error, Output, Slots}

  @impl true
  def run(:local, cwd, operation, args, opts \\ []) do
    with {:ok, [name | args]} <- Command.argv(cwd, operation, args),
         executable when is_binary(executable) <- System.find_executable(name) do
      Slots.run(:local, opts, fn started, deadline, limit ->
        run_process([executable | args], cwd, started, deadline, limit, opts)
      end)
    else
      nil -> Error.result(:unsupported)
      {:error, _} = error -> error
    end
  end

  defp run_process(argv, cwd, started, deadline, limit, opts) do
    environment = [
      :clear,
      {"PATH", System.get_env("PATH", "/usr/bin:/bin")} | Command.environment()
    ]

    environment =
      if home = System.get_env("HOME"), do: [{"HOME", home} | environment], else: environment

    case :exec.run(argv, [
           :stdout,
           :stderr,
           :monitor,
           :kill_group,
           {:group, 0},
           {:kill_timeout, 1},
           {:timeout, Slots.remaining(deadline)},
           {:cd, cwd},
           {:env, environment}
         ]) do
      {:ok, pid, os_pid} ->
        collect(pid, os_pid, Output.new(limit), started, deadline, opts)

      {:error, _} ->
        Error.result(:unsupported)
    end
  end

  defp collect(pid, os_pid, output, started, deadline, opts) do
    remaining = Slots.remaining(deadline)

    if remaining == 0 do
      stop(pid, opts)
    else
      receive do
        {stream, ^os_pid, bytes} when stream in [:stdout, :stderr] ->
          collect(pid, os_pid, Output.append(output, stream, bytes), started, deadline, opts)

        {:DOWN, ^os_pid, :process, ^pid, :normal} ->
          Output.result(output, 0, started)

        {:DOWN, ^os_pid, :process, ^pid, {:exit_status, status}} ->
          case :exec.status(status) do
            {:status, code} -> Output.result(output, code, started)
            {:signal, _, _} -> Slots.interrupted(:disconnected, opts)
          end

        {:DOWN, ^os_pid, :process, ^pid, _} ->
          Slots.interrupted(:disconnected, opts)
      after
        remaining -> stop(pid, opts)
      end
    end
  end

  defp stop(pid, opts) do
    :exec.stop_and_wait(pid, 1_500)
    Slots.interrupted(:timeout, opts)
  end
end
