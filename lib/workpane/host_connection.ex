defmodule Workpane.HostConnection do
  @moduledoc "Owns and identifies a verified host connection."
  use GenServer

  alias Workpane.{Hosts, PubSub}
  alias Workpane.Backend.{Error, SSH}
  alias Workpane.Backend.SSH.Trust

  @topic "hosts"

  def topic, do: @topic

  def ensure_started(host) do
    case DynamicSupervisor.start_child(Workpane.HostSupervisor, {__MODULE__, host}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      error -> error
    end
  end

  def reload(host) do
    with {:ok, pid} <- ensure_started(host), do: GenServer.cast(pid, {:reload, host})
  end

  def stop(id) do
    result =
      case Registry.lookup(Workpane.HostRegistry, id) do
        [{pid, _}] -> DynamicSupervisor.terminate_child(Workpane.HostSupervisor, pid)
        [] -> :ok
      end

    Phoenix.PubSub.broadcast(PubSub, @topic, {:host_changed, id})
    result
  end

  def status(id), do: lookup(id, :status, %{state: :disconnected})
  def backend(id), do: lookup(id, :backend, Error.result(:disconnected))
  def retry(id), do: lookup(id, :retry, Error.result(:disconnected))

  def approve(id, fingerprint),
    do: lookup(id, {:approve, fingerprint}, Error.result(:disconnected))

  defp lookup(id, message, default) do
    case Registry.lookup(Workpane.HostRegistry, id) do
      [{pid, _}] ->
        try do
          GenServer.call(pid, message, 3_000)
        catch
          :exit, _ -> default
        end

      [] ->
        default
    end
  end

  def start_link(host),
    do:
      GenServer.start_link(__MODULE__, host,
        name: {:via, Registry, {Workpane.HostRegistry, host.id}}
      )

  @impl true
  def init(host) do
    state = %{
      host: host,
      status: %{state: :connecting},
      task: nil,
      transport: nil,
      generation: generation(),
      failures: 0,
      retry: nil
    }

    {:ok, state, {:continue, :connect}}
  end

  @impl true
  def handle_continue(:connect, state), do: {:noreply, connect(state)}

  @impl true
  def handle_call(:status, _, state), do: {:reply, state.status, state}

  def handle_call(:backend, _, %{status: %{state: :ready} = status, transport: transport} = state) do
    {:reply, {:ok, transport, status.roots, status.capabilities, state.generation}, state}
  end

  def handle_call(:backend, _, state), do: {:reply, Error.result(:disconnected), state}
  def handle_call(:retry, _, state), do: {:reply, :ok, state |> reset() |> connect()}

  def handle_call(
        {:approve, fingerprint},
        _,
        %{status: %{candidate: candidate}, host: host} = state
      ) do
    prior = Trust.approved(host.hostname, host.port)

    if prior == state.status.previous do
      case Trust.approve(candidate, fingerprint, prior) do
        {:ok, _} -> {:reply, :ok, state |> reset() |> connect()}
        {:error, _} = error -> {:reply, error, state}
      end
    else
      {:reply, Error.result(:conflict), state |> reset() |> connect()}
    end
  end

  def handle_call({:approve, _}, _, state), do: {:reply, Error.result(:conflict), state}

  @impl true
  def handle_cast({:reload, host}, state),
    do: {:noreply, %{reset(state) | host: host} |> connect()}

  @impl true
  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, handle_result(%{state | task: nil}, result)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{task: %Task{ref: ref}} = state) do
    {:noreply, disconnected(%{state | task: nil})}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{transport_monitor: ref} = state) do
    {:noreply, disconnected(reset(state))}
  end

  def handle_info({:reconnect, generation}, %{generation: generation} = state) do
    {:noreply, connect(%{state | retry: nil})}
  end

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def terminate(_, state) do
    reset(state)
    :ok
  end

  defp connect(state) do
    task = Task.Supervisor.async_nolink(Workpane.HostTasks, fn -> Hosts.connect(state.host) end)
    state |> Map.put(:task, task) |> publish(%{state: :connecting})
  end

  defp handle_result(state, {:ok, transport, roots, capabilities}) do
    ref = if match?(%SSH{}, transport), do: Process.monitor(transport.connection)

    state
    |> Map.merge(%{transport: transport, transport_monitor: ref, failures: 0})
    |> publish(%{state: :ready, roots: roots, capabilities: capabilities})
  end

  defp handle_result(
         state,
         {:error, %Error{code: code, detail: %{candidate: candidate, previous: previous}}}
       )
       when code in [:untrusted_host, :host_key_changed],
       do: publish(state, %{state: code, candidate: candidate, previous: previous})

  defp handle_result(state, {:error, %Error{code: code}})
       when code in [:disconnected, :busy, :timeout],
       do: disconnected(state)

  defp handle_result(state, {:error, %Error{code: code}}), do: publish(state, %{state: code})

  defp disconnected(state) do
    delay = min(1_000 * Integer.pow(2, min(state.failures, 5)), 30_000) + :rand.uniform(500)
    timer = Process.send_after(self(), {:reconnect, state.generation}, delay)

    state
    |> Map.merge(%{retry: timer, failures: state.failures + 1})
    |> publish(%{state: :retrying})
  end

  defp reset(state) do
    if state.retry, do: Process.cancel_timer(state.retry)
    if ref = state[:transport_monitor], do: Process.demonitor(ref, [:flush])
    if match?(%SSH{}, state.transport), do: SSH.close(state.transport)

    if state.task do
      case Task.shutdown(state.task, :brutal_kill) do
        {:ok, {:ok, %SSH{} = transport, _, _}} -> SSH.close(transport)
        _ -> :ok
      end
    end

    Map.merge(state, %{
      retry: nil,
      transport: nil,
      transport_monitor: nil,
      task: nil,
      generation: generation(),
      failures: 0
    })
  end

  defp publish(state, status) do
    Phoenix.PubSub.broadcast(PubSub, @topic, {:host_changed, state.host.id})
    %{state | status: status}
  end

  defp generation, do: System.unique_integer([:positive, :monotonic])
end
