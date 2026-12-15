defmodule Workpane.Viewers do
  @moduledoc """
  Tracks connected LiveView browser sessions so workspace polling can pause
  after an idle grace period when nobody is viewing the web interface.
  """
  use GenServer

  alias Workpane.PubSub

  @topic "viewers"
  @default_grace_ms 60_000

  def topic, do: @topic

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def register(pid \\ self(), server \\ __MODULE__) when is_pid(pid) do
    if GenServer.whereis(server) do
      GenServer.call(server, {:register, pid})
    else
      :ok
    end
  end

  def active?(server \\ __MODULE__) do
    if GenServer.whereis(server) do
      GenServer.call(server, :active?)
    else
      false
    end
  end

  @impl true
  def init(opts) do
    grace_ms = Keyword.get(opts, :grace_ms, @default_grace_ms)

    {:ok,
     %{
       viewers: %{},
       active?: false,
       timer: nil,
       grace_ms: grace_ms,
       broadcast?: Keyword.get(opts, :broadcast?, true)
     }}
  end

  @impl true
  def handle_call({:register, pid}, _from, state) do
    state = cancel_timer(state)

    state =
      if Map.has_key?(state.viewers, pid) do
        state
      else
        ref = Process.monitor(pid)
        %{state | viewers: Map.put(state.viewers, pid, ref)}
      end

    state =
      if state.active? do
        state
      else
        broadcast(state, true)
        %{state | active?: true}
      end

    {:reply, :ok, state}
  end

  def handle_call(:active?, _from, state) do
    {:reply, state.active?, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.get(state.viewers, pid) do
      ^ref ->
        viewers = Map.delete(state.viewers, pid)
        state = %{state | viewers: viewers}

        state =
          if map_size(viewers) == 0 and state.active? and is_nil(state.timer) do
            schedule_idle(state)
          else
            state
          end

        {:noreply, state}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:idle_timeout, token}, %{timer: {_, token}} = state) do
    state = %{state | timer: nil}

    if map_size(state.viewers) == 0 and state.active? do
      broadcast(state, false)
      {:noreply, %{state | active?: false}}
    else
      {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  defp schedule_idle(state) do
    token = make_ref()
    ref = Process.send_after(self(), {:idle_timeout, token}, state.grace_ms)
    %{state | timer: {ref, token}}
  end

  defp cancel_timer(%{timer: {ref, _}} = state) do
    Process.cancel_timer(ref)
    %{state | timer: nil}
  end

  defp cancel_timer(state), do: state

  defp broadcast(%{broadcast?: true}, active?) do
    Phoenix.PubSub.broadcast(PubSub, @topic, {:viewers_active, active?})
  end

  defp broadcast(_, _), do: :ok
end
