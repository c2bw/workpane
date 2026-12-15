defmodule Workpane.Backend.Slots do
  @moduledoc false
  use GenServer
  alias Workpane.Backend.Error

  @maximum 16
  @per_host 4
  @max_timeout 120_000
  @max_output 4 * 1024 * 1024

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  def run(host, opts, fun) do
    timeout = Keyword.get(opts, :timeout, 10_000)
    limit = Keyword.get(opts, :output_limit, @max_output)

    if timeout in 1..@max_timeout and limit in 1..@max_output do
      task =
        Task.Supervisor.async_nolink(Workpane.OperationTasks, fn ->
          with {:ok, slot} <- GenServer.call(__MODULE__, {:acquire, host}) do
            try do
              started = System.monotonic_time(:millisecond)
              result = fun.(started, started + timeout, limit)

              outcome =
                case result do
                  {:ok, _} -> :ok
                  {:error, %Error{code: code}} -> code
                end

              :telemetry.execute(
                [:workpane, :backend, :operation],
                %{duration_ms: System.monotonic_time(:millisecond) - started},
                %{backend: if(host == :local, do: :local, else: :ssh), outcome: outcome}
              )

              result
            after
              GenServer.call(__MODULE__, {:release, slot})
            end
          end
        end)

      case Task.yield(task, timeout + 2_000) || Task.shutdown(task, :brutal_kill) do
        {:ok, result} -> result
        {:exit, _} -> interrupted(:disconnected, opts)
        nil -> interrupted(:timeout, opts)
      end
    else
      Error.result(:invalid_input)
    end
  end

  def remaining(deadline), do: max(deadline - System.monotonic_time(:millisecond), 0)

  def interrupted(code, opts) do
    if Keyword.get(opts, :mutation, false),
      do: Error.result(:outcome_unknown),
      else: Error.result(code)
  end

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_call({:acquire, host}, {pid, _}, slots) do
    if map_size(slots) < @maximum and
         Enum.count(slots, fn {_, value} -> value == host end) < @per_host do
      ref = Process.monitor(pid)
      {:reply, {:ok, ref}, Map.put(slots, ref, host)}
    else
      {:reply, Error.result(:busy), slots}
    end
  end

  def handle_call({:release, ref}, _from, slots) do
    Process.demonitor(ref, [:flush])
    {:reply, :ok, Map.delete(slots, ref)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, slots), do: {:noreply, Map.delete(slots, ref)}
end
