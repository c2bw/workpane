defmodule Workpane.Viewers do
  @moduledoc """
  Tracks connected LiveView browser sessions and their focused workspaces so
  workspace polling can pause when idle and prioritize currently viewed workspaces.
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

  def focus(workspace_id, pid \\ self(), server \\ __MODULE__) when is_pid(pid) do
    if GenServer.whereis(server) do
      GenServer.call(server, {:focus, pid, workspace_id})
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

  def focused_ids(server \\ __MODULE__) do
    if GenServer.whereis(server) do
      GenServer.call(server, :focused_ids)
    else
      MapSet.new()
    end
  end

  def focused?(workspace_id, server \\ __MODULE__) do
    MapSet.member?(focused_ids(server), workspace_id)
  end

  @impl true
  def init(opts) do
    grace_ms = Keyword.get(opts, :grace_ms, @default_grace_ms)

    {:ok,
     %{
       viewers: %{},
       focus: %{},
       focused_ids: MapSet.new(),
       active?: false,
       timer: nil,
       grace_ms: grace_ms,
       broadcast?: Keyword.get(opts, :broadcast?, true)
     }}
  end

  @impl true
  def handle_call({:register, pid}, _from, state) do
    {:reply, :ok, ensure_viewer(state, pid)}
  end

  def handle_call({:focus, pid, workspace_id}, _from, state) do
    state = ensure_viewer(state, pid)

    focus =
      if is_integer(workspace_id),
        do: Map.put(state.focus, pid, workspace_id),
        else: Map.delete(state.focus, pid)

    {:reply, :ok, update_focused(%{state | focus: focus})}
  end

  def handle_call(:active?, _from, state) do
    {:reply, state.active?, state}
  end

  def handle_call(:focused_ids, _from, state) do
    {:reply, state.focused_ids, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.get(state.viewers, pid) do
      ^ref ->
        viewers = Map.delete(state.viewers, pid)
        focus = Map.delete(state.focus, pid)
        state = update_focused(%{state | viewers: viewers, focus: focus})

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
      broadcast(state, {:viewers_active, false})
      {:noreply, %{state | active?: false}}
    else
      {:noreply, state}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  defp ensure_viewer(state, pid) do
    state = cancel_timer(state)

    state =
      if Map.has_key?(state.viewers, pid) do
        state
      else
        ref = Process.monitor(pid)
        %{state | viewers: Map.put(state.viewers, pid, ref)}
      end

    if state.active? do
      state
    else
      broadcast(state, {:viewers_active, true})
      %{state | active?: true}
    end
  end

  defp update_focused(state) do
    next = state.focus |> Map.values() |> MapSet.new()

    if next == state.focused_ids do
      state
    else
      broadcast(state, {:focused_workspaces, next})
      %{state | focused_ids: next}
    end
  end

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

  defp broadcast(%{broadcast?: true}, message) do
    Phoenix.PubSub.broadcast(PubSub, @topic, message)
  end

  defp broadcast(_, _), do: :ok
end
