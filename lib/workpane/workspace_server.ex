defmodule Workpane.WorkspaceServer do
  @moduledoc "Background workspace reconciliation, independent of browser sessions."
  use GenServer

  alias Workpane.{Files, Git, HostConnection, HostPoller, PubSub, Viewers, Workspaces}
  alias Workpane.Backend.{Error, PathScope}

  @topic "workspaces"
  @active_interval 2_500
  @active_watch_interval 5_000
  @busy_retry_min 600
  @busy_retry_jitter 400

  def topic, do: @topic

  def ensure_started(workspace) do
    case DynamicSupervisor.start_child(Workpane.WorkspaceSupervisor, {__MODULE__, workspace}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      error -> error
    end
  end

  def stop(id) do
    with [{pid, _}] <- Registry.lookup(Workpane.WorkspaceRegistry, id),
         do: DynamicSupervisor.terminate_child(Workpane.WorkspaceSupervisor, pid)
  end

  def snapshot(id), do: call(id, :snapshot, %{state: :stale})
  def git_status(id), do: call(id, :git_status, nil)

  def refresh(id) do
    case Registry.lookup(Workpane.WorkspaceRegistry, id) do
      [{pid, _}] -> GenServer.cast(pid, :refresh)
      [] -> :ok
    end
  end

  defp call(id, message, default) do
    case Registry.lookup(Workpane.WorkspaceRegistry, id) do
      [{pid, _}] ->
        try do
          GenServer.call(pid, message, 1_000)
        catch
          :exit, _ -> default
        end

      [] ->
        default
    end
  end

  def start_link(workspace),
    do:
      GenServer.start_link(__MODULE__, workspace,
        name: {:via, Registry, {Workpane.WorkspaceRegistry, workspace.id}}
      )

  @impl true
  def init(workspace) do
    Process.flag(:trap_exit, true)
    Phoenix.PubSub.subscribe(PubSub, HostConnection.topic())
    Phoenix.PubSub.subscribe(PubSub, Workspaces.topic())
    Phoenix.PubSub.subscribe(PubSub, Viewers.topic())

    viewers_active? = Viewers.active?()
    active? = active?(workspace.id)

    state = %{
      workspace: workspace,
      task: nil,
      generation: nil,
      revision: 0,
      tick: nil,
      debounce: nil,
      watcher: nil,
      active?: active?,
      viewers_active?: viewers_active?,
      unchanged_polls: 0,
      force_publish?: false,
      git_status: nil,
      snapshot: %{state: :stale, git: nil}
    }

    HostPoller.register(workspace, active?)

    state =
      cond do
        not viewers_active? -> state
        active? -> schedule(state, 50)
        true -> maybe_start_local_watch(state)
      end

    {:ok, state}
  end

  @impl true
  def handle_call(:snapshot, _, state), do: {:reply, state.snapshot, state}
  def handle_call(:git_status, _, state), do: {:reply, state.git_status, state}

  @impl true
  def handle_cast(:refresh, state) do
    if state.active? do
      {:noreply, request_active_refresh(%{state | force_publish?: true})}
    else
      HostPoller.request_refresh(state.workspace.host_id, state.workspace.id)
      {:noreply, state}
    end
  end

  @impl true
  def handle_info({:viewers_active, true}, %{viewers_active?: false} = state) do
    state = %{state | viewers_active?: true, unchanged_polls: 0}

    if state.active? do
      {:noreply, state |> request_active_refresh() |> schedule(active_interval(state))}
    else
      {:noreply, maybe_start_local_watch(state)}
    end
  end

  def handle_info({:viewers_active, false}, %{viewers_active?: true} = state) do
    {:noreply, pause_monitoring(%{state | viewers_active?: false})}
  end

  def handle_info(
        {:tick, token},
        %{tick: {_, token}, viewers_active?: true, active?: true} = state
      ) do
    {:noreply,
     state
     |> Map.put(:tick, nil)
     |> request_active_refresh()
     |> schedule(active_interval(state))}
  end

  def handle_info({:tick, token}, %{tick: {_, token}} = state) do
    {:noreply, %{state | tick: nil}}
  end

  def handle_info(
        {:host_changed, id},
        %{workspace: %{host_id: id}, viewers_active?: true} = state
      ) do
    if state.active? do
      {:noreply, request_active_refresh(state)}
    else
      {:noreply, maybe_start_local_watch(state)}
    end
  end

  def handle_info({:focused_workspaces, focused}, state) do
    active =
      if MapSet.size(focused) > 0,
        do: MapSet.member?(focused, state.workspace.id),
        else: match?(%{id: id} when id == state.workspace.id, Workspaces.active())

    {:noreply, apply_active_change(state, state.workspace, active)}
  end

  def handle_info({:workspace_catalog, _}, state) do
    workspace = Workspaces.get(state.workspace.id) || state.workspace
    active = active?(workspace.id)
    {:noreply, apply_active_change(state, workspace, active)}
  end

  def handle_info({:poll_result, generation, result}, %{active?: false} = state) do
    state =
      if match?({:ok, _}, result) and state.viewers_active? and is_nil(state.watcher),
        do: maybe_start_local_watch(state),
        else: state

    {:noreply, apply_result(%{state | generation: generation}, result)}
  end

  def handle_info({:poll_result, _generation, _result}, %{active?: true} = state) do
    # Active workspace owns its own high-detail fast lane; ignore late background batch results.
    {:noreply, state}
  end

  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, apply_result(%{state | task: nil}, result)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{task: %Task{ref: ref}} = state),
    do: {:noreply, mark_stale(%{state | task: nil}, :disconnected)}

  def handle_info({:DOWN, ref, :process, _, _}, %{watcher: {_, ref}} = state),
    do: {:noreply, %{state | watcher: nil}}

  def handle_info({:stdout, _, _}, %{debounce: nil, viewers_active?: true} = state),
    do: {:noreply, %{state | debounce: Process.send_after(self(), :watch_events, 250)}}

  def handle_info(:watch_events, %{viewers_active?: true, active?: true} = state) do
    {:noreply,
     request_active_refresh(%{state | debounce: nil, unchanged_polls: 0, force_publish?: true})}
  end

  def handle_info(:watch_events, %{viewers_active?: true, active?: false} = state) do
    HostPoller.request_refresh(state.workspace.host_id, state.workspace.id)
    {:noreply, %{state | debounce: nil}}
  end

  def handle_info(:watch_events, state), do: {:noreply, %{state | debounce: nil}}
  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def terminate(_, state) do
    HostPoller.unregister(state.workspace.host_id, state.workspace.id)
    if state.task, do: Task.shutdown(state.task, :brutal_kill)
    if state.watcher, do: :exec.stop(elem(state.watcher, 0))
    :ok
  end

  defp request_active_refresh(state) do
    workspace = state.workspace

    case HostConnection.backend(workspace.host_id) do
      {:ok, host, roots, caps, generation} ->
        if state.task do
          state
        else
          task =
            Task.Supervisor.async_nolink(Workpane.WorkspaceTasks, fn ->
              refresh_status(host, roots, workspace)
            end)

          %{maybe_watch(state, host, caps) | task: task, generation: generation}
        end

      {:error, _} ->
        mark_stale(state, :disconnected)
    end
  end

  defp maybe_start_local_watch(state) do
    case HostConnection.backend(state.workspace.host_id) do
      {:ok, host, _roots, caps, _generation} -> maybe_watch(state, host, caps)
      _ -> state
    end
  end

  defp refresh_status(host, roots, workspace) do
    with root when is_binary(root) <- Enum.find(roots, &PathScope.within?(workspace.root, &1)),
         {:ok, path} <- Files.directory(host, root, PathScope.relative_to(workspace.root, root)),
         true <- path == workspace.root do
      if workspace.kind == :git do
        Git.status(host, workspace.root,
          snapshot_worktree: true,
          untracked: :all,
          priority: :high
        )
      else
        {:ok, nil}
      end
    else
      {:error, _} = error -> error
      _ -> Error.result(:outside_root)
    end
  end

  defp apply_result(state, {:ok, status}) do
    case HostConnection.backend(state.workspace.host_id) do
      {:ok, _, _, _, generation} when generation == state.generation ->
        git = if status, do: Map.drop(Map.from_struct(status), [:entries, :worktree_tree])
        now = DateTime.utc_now(:second)

        unchanged? =
          not state.force_publish? and state.snapshot.state == :ready and
            state.git_status == status

        if unchanged? do
          %{
            state
            | unchanged_polls: min(state.unchanged_polls + 1, 10),
              snapshot: Map.put(state.snapshot, :checked_at, now)
          }
        else
          publish(%{state | git_status: status, unchanged_polls: 0, force_publish?: false}, %{
            state: :ready,
            git: git,
            checked_at: now
          })
        end

      _ ->
        mark_stale(%{state | force_publish?: false}, :disconnected)
    end
  end

  defp apply_result(state, {:error, %Error{code: :busy}}) do
    if state.snapshot.state == :ready do
      if state.active?,
        do: schedule(state, @busy_retry_min + :rand.uniform(@busy_retry_jitter)),
        else: state
    else
      mark_stale(state, :busy)
    end
  end

  defp apply_result(state, {:error, %Error{code: code}}), do: mark_stale(state, code)

  defp mark_stale(%{snapshot: %{state: :stale, error: code}} = state, code), do: state

  defp mark_stale(state, code),
    do: publish(state, Map.merge(state.snapshot, %{state: :stale, error: code}))

  defp publish(state, snapshot) do
    snapshot = Map.put(snapshot, :revision, state.revision + 1)
    Phoenix.PubSub.broadcast(PubSub, @topic, {:workspace_snapshot, state.workspace.id, snapshot})
    %{state | revision: snapshot.revision, snapshot: snapshot}
  end

  defp schedule(state, delay) do
    state = cancel_tick(state)
    token = make_ref()
    %{state | tick: {Process.send_after(self(), {:tick, token}, delay), token}}
  end

  defp cancel_tick(%{tick: {ref, _}} = state) do
    Process.cancel_timer(ref)
    %{state | tick: nil}
  end

  defp cancel_tick(state), do: state

  defp pause_monitoring(state) do
    state = cancel_tick(state)
    if state.debounce, do: Process.cancel_timer(state.debounce)

    if state.watcher do
      {pid, ref} = state.watcher
      Process.demonitor(ref, [:flush])
      :exec.stop(pid)
    end

    %{state | debounce: nil, watcher: nil}
  end

  defp apply_active_change(state, workspace, active) do
    was_active? = state.active?

    HostPoller.update(workspace.host_id, workspace.id, %{
      workspace: workspace,
      active?: active,
      open?: workspace.open,
      ready?: state.snapshot.state == :ready
    })

    updated = %{state | workspace: workspace, active?: active}

    cond do
      state.viewers_active? and active and not was_active? ->
        updated = %{updated | unchanged_polls: 0}
        updated |> request_active_refresh() |> schedule(@active_interval)

      not active and was_active? ->
        cancel_tick(updated)

      true ->
        updated
    end
  end

  defp active?(id) do
    focused = Viewers.focused_ids()

    if MapSet.size(focused) > 0,
      do: MapSet.member?(focused, id),
      else: match?(%{id: ^id}, Workspaces.active())
  end

  defp active_interval(%{watcher: watcher, unchanged_polls: n})
       when not is_nil(watcher) and n >= 1,
       do: @active_watch_interval

  defp active_interval(_), do: @active_interval

  defp maybe_watch(%{watcher: nil, workspace: workspace} = state, :local, %{inotify?: true}) do
    path = System.find_executable("inotifywait")

    dirs =
      [workspace.root, workspace.git_dir, workspace.git_common_dir]
      |> Enum.reject(&is_nil/1)
      |> Enum.filter(&File.dir?/1)
      |> Enum.uniq()

    args = [
      "-m",
      "-q",
      "--format",
      "change",
      "-e",
      "close_write,create,delete,move,attrib",
      "--" | dirs
    ]

    if path do
      case :exec.run_link([path | args], [:stdout, :kill_group, {:group, 0}, {:kill_timeout, 1}]) do
        {:ok, pid, _} -> %{state | watcher: {pid, Process.monitor(pid)}}
        {:error, _} -> state
      end
    else
      state
    end
  end

  defp maybe_watch(state, _, _), do: state
end
