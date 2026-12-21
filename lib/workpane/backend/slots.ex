defmodule Workpane.Backend.Slots do
  @moduledoc false
  use GenServer
  alias Workpane.Backend.Error

  @maximum 24
  @local_per_host 8
  @ssh_per_host 4
  @reserved_high 2
  @max_timeout 120_000
  @max_output 4 * 1024 * 1024
  @default_high_queue_timeout 1_500
  @default_low_queue_timeout 2_500

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def run(host, opts, fun) do
    timeout = Keyword.get(opts, :timeout, 10_000)
    limit = Keyword.get(opts, :output_limit, @max_output)
    priority = Keyword.get(opts, :priority, :high)
    server = Keyword.get(opts, :server, __MODULE__)

    default_queue_timeout =
      if priority == :low,
        do: min(timeout, @default_low_queue_timeout),
        else: min(timeout, @default_high_queue_timeout)

    queue_timeout = Keyword.get(opts, :queue_timeout, default_queue_timeout)

    if timeout in 1..@max_timeout and limit in 1..@max_output and priority in [:high, :low] and
         is_integer(queue_timeout) and queue_timeout >= 0 and queue_timeout <= @max_timeout do
      task =
        Task.Supervisor.async_nolink(Workpane.OperationTasks, fn ->
          with {:ok, slot} <-
                 GenServer.call(
                   server,
                   {:acquire, host, priority, queue_timeout},
                   queue_timeout + 5_000
                 ) do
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
              GenServer.call(server, {:release, slot})
            end
          end
        end)

      case Task.yield(task, queue_timeout + timeout + 2_000) || Task.shutdown(task, :brutal_kill) do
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
  def init(opts) do
    opts = if is_list(opts), do: opts, else: []

    {:ok,
     %{
       slots: %{},
       waiters: %{},
       waiter_monitors: %{},
       high_queue: :queue.new(),
       low_queue: :queue.new(),
       maximum: Keyword.get(opts, :maximum, @maximum),
       local_per_host: Keyword.get(opts, :local_per_host, @local_per_host),
       ssh_per_host: Keyword.get(opts, :ssh_per_host, @ssh_per_host),
       reserved_high: Keyword.get(opts, :reserved_high, @reserved_high)
     }}
  end

  @impl true
  def handle_call({:acquire, host, priority, queue_timeout}, {pid, _} = from, state) do
    cond do
      can_grant?(state, host, priority) ->
        ref = Process.monitor(pid)
        {:reply, {:ok, ref}, %{state | slots: Map.put(state.slots, ref, host)}}

      queue_timeout == 0 ->
        {:reply, Error.result(:busy), state}

      true ->
        id = make_ref()
        mon = Process.monitor(pid)
        timer = Process.send_after(self(), {:wait_timeout, id}, queue_timeout)

        waiter = %{
          id: id,
          from: from,
          mon: mon,
          host: host,
          priority: priority,
          timer: timer
        }

        state =
          state
          |> put_in([:waiters, id], waiter)
          |> put_in([:waiter_monitors, mon], id)
          |> enqueue(priority, id)

        {:noreply, state}
    end
  end

  def handle_call({:release, ref}, _from, state) do
    Process.demonitor(ref, [:flush])
    state = %{state | slots: Map.delete(state.slots, ref)} |> dispatch()
    {:reply, :ok, state}
  end

  @impl true
  def handle_info({:wait_timeout, id}, state) do
    case Map.pop(state.waiters, id) do
      {nil, _} ->
        {:noreply, state}

      {waiter, waiters} ->
        Process.demonitor(waiter.mon, [:flush])
        GenServer.reply(waiter.from, Error.result(:busy))

        {:noreply,
         %{
           state
           | waiters: waiters,
             waiter_monitors: Map.delete(state.waiter_monitors, waiter.mon)
         }}
    end
  end

  def handle_info({:DOWN, ref, :process, _, _}, state) do
    cond do
      Map.has_key?(state.slots, ref) ->
        {:noreply, %{state | slots: Map.delete(state.slots, ref)} |> dispatch()}

      Map.has_key?(state.waiter_monitors, ref) ->
        {id, waiter_monitors} = Map.pop(state.waiter_monitors, ref)

        case Map.pop(state.waiters, id) do
          {nil, _} ->
            {:noreply, %{state | waiter_monitors: waiter_monitors}}

          {waiter, waiters} ->
            Process.cancel_timer(waiter.timer)
            {:noreply, %{state | waiters: waiters, waiter_monitors: waiter_monitors}}
        end

      true ->
        {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  defp enqueue(state, :high, id), do: %{state | high_queue: :queue.in(id, state.high_queue)}
  defp enqueue(state, :low, id), do: %{state | low_queue: :queue.in(id, state.low_queue)}

  defp dispatch(state) do
    state
    |> dispatch_queue(:high_queue)
    |> dispatch_queue(:low_queue)
  end

  defp dispatch_queue(state, queue_key) do
    queue = Map.fetch!(state, queue_key)
    {remaining, state} = scan_queue(queue, :queue.new(), state)
    Map.put(state, queue_key, remaining)
  end

  defp scan_queue(queue, kept, state) do
    case :queue.out(queue) do
      {:empty, _} ->
        {kept, state}

      {{:value, id}, rest} ->
        case Map.get(state.waiters, id) do
          nil ->
            scan_queue(rest, kept, state)

          waiter ->
            if can_grant?(state, waiter.host, waiter.priority) do
              Process.cancel_timer(waiter.timer)
              GenServer.reply(waiter.from, {:ok, waiter.mon})

              state = %{
                state
                | slots: Map.put(state.slots, waiter.mon, waiter.host),
                  waiters: Map.delete(state.waiters, id),
                  waiter_monitors: Map.delete(state.waiter_monitors, waiter.mon)
              }

              scan_queue(rest, kept, state)
            else
              scan_queue(rest, :queue.in(id, kept), state)
            end
        end
    end
  end

  defp can_grant?(state, host, :high) do
    map_size(state.slots) < state.maximum and
      host_used(state.slots, host) < host_limit(state, host)
  end

  defp can_grant?(state, host, :low) do
    limit = host_limit(state, host)
    low_host_cap = max(1, limit - state.reserved_high)
    low_total_cap = max(1, state.maximum - state.reserved_high)

    map_size(state.slots) < low_total_cap and host_used(state.slots, host) < low_host_cap
  end

  defp host_used(slots, host) do
    Enum.count(slots, fn {_, value} -> value == host end)
  end

  defp host_limit(state, :local), do: state.local_per_host
  defp host_limit(state, _ssh), do: state.ssh_per_host
end
