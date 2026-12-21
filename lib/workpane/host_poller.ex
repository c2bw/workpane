defmodule Workpane.HostPoller do
  @moduledoc """
  Coordinates batched background polling for all workspaces on a single host.

  Active workspaces run on their own fast lane in `Workpane.WorkspaceServer`.
  Background workspaces share one per-host batch cycle so 10+ concurrent
  workspaces consume one backend slot / SSH exec channel per sweep instead of
  triggering a thundering herd.
  """
  use GenServer

  alias Workpane.{Files, Git, HostConnection, PubSub, Viewers}
  alias Workpane.Backend.{Error, PathScope}

  @batch_size 8
  @coalesce_ms 150
  @busy_retry_ms 1_200
  @open_intervals {10_000, 15_000, 20_000}
  @closed_interval 60_000
  @batch_timeout 15_000
  @batch_output_limit 4 * 1024 * 1024

  def ensure_started(host_id) do
    case DynamicSupervisor.start_child(Workpane.HostPollerSupervisor, {__MODULE__, host_id}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      error -> error
    end
  end

  def register(workspace, active?, pid \\ self()) do
    with {:ok, poller} <- ensure_started(workspace.host_id) do
      GenServer.cast(poller, {:register, workspace, active?, pid})
    end
  end

  def update(host_id, workspace_id, attrs) when is_map(attrs) do
    cast(host_id, {:update, workspace_id, attrs})
  end

  def request_refresh(host_id, workspace_id) do
    cast(host_id, {:request_refresh, workspace_id})
  end

  def unregister(host_id, workspace_id) do
    cast(host_id, {:unregister, workspace_id})
  end

  def stop(host_id) do
    case Registry.lookup(Workpane.HostPollerRegistry, host_id) do
      [{pid, _}] -> DynamicSupervisor.terminate_child(Workpane.HostPollerSupervisor, pid)
      [] -> :ok
    end
  end

  def start_link(host_id) do
    GenServer.start_link(__MODULE__, host_id,
      name: {:via, Registry, {Workpane.HostPollerRegistry, host_id}}
    )
  end

  @doc """
  Runs a single batched status command for a list of workspaces on `host`.

  Returns `{:ok, %{workspace_id => {:ok, status | nil} | {:error, Error.t()}}}`
  or `{:error, Error.t()}` if the batch command itself could not execute.
  """
  def run_batch(host, roots, workspaces, opts \\ []) when is_list(workspaces) do
    {in_scope, out_of_scope} =
      Enum.split_with(workspaces, fn ws ->
        Enum.any?(roots, &PathScope.within?(ws.root, &1))
      end)

    outside_results = Map.new(out_of_scope, &{&1.id, Error.result(:outside_root)})

    if in_scope == [] do
      {:ok, outside_results}
    else
      sentinel = "WP" <> Base.encode16(:crypto.strong_rand_bytes(12), case: :lower)
      untracked = Keyword.get(opts, :untracked, :normal)
      mode_str = if untracked == :all, do: "all", else: "normal"

      args =
        Enum.flat_map(in_scope, fn ws ->
          allowed = Enum.find(roots, &PathScope.within?(ws.root, &1))
          mode = if ws.kind == :git, do: mode_str, else: "folder"
          [Integer.to_string(ws.id), allowed, ws.root, mode]
        end)

      run_opts = [
        priority: Keyword.get(opts, :priority, :low),
        timeout: Keyword.get(opts, :timeout, @batch_timeout),
        output_limit: Keyword.get(opts, :output_limit, @batch_output_limit)
      ]

      case PathScope.run(host, "/", :batch_workspace_status, [sentinel | args], run_opts) do
        {:ok, %{stdout: stdout} = result} ->
          parsed = parse_batch_output(stdout, sentinel)
          missing = Enum.reject(in_scope, &Map.has_key?(parsed, &1.id))

          fallback_results =
            if missing != [] and result.stdout_truncated? do
              fallback_individual(host, roots, missing, untracked, run_opts)
            else
              Map.new(missing, &{&1.id, Error.result(:git_failed)})
            end

          {:ok, outside_results |> Map.merge(parsed) |> Map.merge(fallback_results)}

        {:error, _} = error ->
          error
      end
    end
  end

  @doc false
  def parse_batch_output(output, sentinel) when is_binary(output) and is_binary(sentinel) do
    marker = <<sentinel::binary, 0>>
    eof_marker = <<sentinel::binary, "_EOF", 0>>
    end_marker = <<sentinel::binary, "_END", 0>>

    case :binary.split(output, marker, [:global]) do
      [_prefix | records] ->
        Enum.reduce(records, %{}, fn record, acc ->
          record = trim_eof(record, eof_marker)

          case parse_record(record, end_marker) do
            {id, result} -> Map.put(acc, id, result)
            :incomplete -> acc
          end
        end)

      _ ->
        %{}
    end
  end

  defp trim_eof(record, eof_marker) do
    case :binary.split(record, eof_marker) do
      [body, _] -> body
      [body] -> body
    end
  end

  defp parse_record(record, end_marker) do
    with [id_str, payload] <- :binary.split(record, <<0>>),
         {id, ""} <- Integer.parse(id_str) do
      case payload do
        <<"OK_FOLDER", 0>> ->
          {id, {:ok, nil}}

        <<"ERR", 0, rest::binary>> ->
          case :binary.split(rest, <<0>>) do
            ["not_found", _] -> {id, Error.result(:not_found)}
            ["outside_root", _] -> {id, Error.result(:outside_root)}
            _ -> {id, Error.result(:unsupported)}
          end

        <<"OK_GIT", 0, git_rest::binary>> ->
          case :binary.split(git_rest, end_marker) do
            [git_bytes, rc_rest] ->
              case :binary.split(rc_rest, <<0>>) do
                ["0", _] -> {id, Git.Status.parse(git_bytes)}
                [_rc, _] -> {id, Error.result(:git_failed)}
                _ -> :incomplete
              end

            _ ->
              :incomplete
          end

        _ ->
          :incomplete
      end
    else
      _ -> :incomplete
    end
  end

  defp fallback_individual(host, roots, workspaces, untracked, run_opts) do
    Map.new(workspaces, fn ws ->
      result =
        with root when is_binary(root) <- Enum.find(roots, &PathScope.within?(ws.root, &1)),
             {:ok, path} <- Files.directory(host, root, PathScope.relative_to(ws.root, root)),
             true <- path == ws.root do
          if ws.kind == :git do
            Git.status(host, ws.root,
              snapshot_worktree: false,
              untracked: untracked,
              priority: Keyword.get(run_opts, :priority, :low)
            )
          else
            {:ok, nil}
          end
        else
          {:error, _} = error -> error
          _ -> Error.result(:outside_root)
        end

      {ws.id, result}
    end)
  end

  defp cast(host_id, message) do
    case Registry.lookup(Workpane.HostPollerRegistry, host_id) do
      [{pid, _}] -> GenServer.cast(pid, message)
      [] -> :ok
    end
  end

  @impl true
  def init(host_id) do
    Phoenix.PubSub.subscribe(PubSub, HostConnection.topic())
    Phoenix.PubSub.subscribe(PubSub, Viewers.topic())

    {:ok,
     %{
       host_id: host_id,
       viewers_active?: Viewers.active?(),
       workspaces: %{},
       monitors: %{},
       task: nil,
       task_ids: [],
       generation: nil,
       timer: nil
     }}
  end

  @impl true
  def handle_cast({:register, workspace, active?, pid}, state) do
    now = now_ms()

    state =
      case Map.get(state.workspaces, workspace.id) do
        %{mon: old_mon} ->
          Process.demonitor(old_mon, [:flush])
          %{state | monitors: Map.delete(state.monitors, old_mon)}

        nil ->
          state
      end

    mon = Process.monitor(pid)

    entry = %{
      pid: pid,
      mon: mon,
      workspace: workspace,
      active?: active?,
      open?: workspace.open,
      dirty?: not active?,
      due_at: now + @coalesce_ms,
      unchanged_streak: 0,
      last_digest: nil
    }

    state =
      state
      |> put_in([:workspaces, workspace.id], entry)
      |> put_in([:monitors, mon], workspace.id)
      |> schedule_next()

    {:noreply, state}
  end

  def handle_cast({:update, workspace_id, attrs}, state) do
    case Map.get(state.workspaces, workspace_id) do
      nil ->
        {:noreply, state}

      entry ->
        updated = Map.merge(entry, attrs)
        now = now_ms()

        updated =
          cond do
            updated.active? ->
              %{updated | dirty?: false}

            entry.active? and not updated.active? ->
              if Map.get(attrs, :ready?, true) do
                %{updated | dirty?: false, due_at: now + background_interval(updated.open?, 0)}
              else
                %{updated | dirty?: true, due_at: now + @coalesce_ms, unchanged_streak: 0}
              end

            not entry.open? and updated.open? ->
              %{updated | dirty?: true, due_at: now + @coalesce_ms, unchanged_streak: 0}

            true ->
              updated
          end

        state =
          state
          |> put_in([:workspaces, workspace_id], updated)
          |> schedule_next()

        {:noreply, state}
    end
  end

  def handle_cast({:request_refresh, workspace_id}, state) do
    case Map.get(state.workspaces, workspace_id) do
      %{active?: false} = entry ->
        updated = %{entry | dirty?: true, due_at: now_ms() + @coalesce_ms, unchanged_streak: 0}

        state =
          state
          |> put_in([:workspaces, workspace_id], updated)
          |> schedule_next()

        {:noreply, state}

      _ ->
        {:noreply, state}
    end
  end

  def handle_cast({:unregister, workspace_id}, state) do
    {:noreply, remove_workspace(state, workspace_id)}
  end

  @impl true
  def handle_info({:viewers_active, true}, %{viewers_active?: false} = state) do
    now = now_ms()

    workspaces =
      Map.new(state.workspaces, fn {id, entry} ->
        if entry.active?,
          do: {id, entry},
          else: {id, %{entry | dirty?: true, due_at: now + @coalesce_ms, unchanged_streak: 0}}
      end)

    {:noreply, %{state | viewers_active?: true, workspaces: workspaces} |> schedule_next()}
  end

  def handle_info({:viewers_active, false}, %{viewers_active?: true} = state) do
    {:noreply, cancel_timer(%{state | viewers_active?: false})}
  end

  def handle_info({:host_changed, id}, %{host_id: id, viewers_active?: true} = state) do
    now = now_ms()

    workspaces =
      Map.new(state.workspaces, fn {ws_id, entry} ->
        if entry.active?,
          do: {ws_id, entry},
          else: {ws_id, %{entry | dirty?: true, due_at: now + @coalesce_ms, unchanged_streak: 0}}
      end)

    {:noreply, %{state | workspaces: workspaces} |> schedule_next()}
  end

  def handle_info({:poll_tick, token}, %{timer: {_, token}} = state) do
    state = %{state | timer: nil}
    {:noreply, maybe_run_batch(state)}
  end

  def handle_info({ref, result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    state = apply_batch_result(%{state | task: nil}, result)
    {:noreply, state |> Map.put(:task_ids, []) |> schedule_next()}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{task: %Task{ref: ref}} = state) do
    state =
      Enum.reduce(state.task_ids, state, fn id, acc ->
        case Map.get(acc.workspaces, id) do
          nil ->
            acc

          entry ->
            send(entry.pid, {:poll_result, acc.generation, Error.result(:disconnected)})

            put_in(acc, [:workspaces, id], %{entry | dirty?: false, due_at: next_due(entry, true)})
        end
      end)

    {:noreply, %{state | task: nil, task_ids: []} |> schedule_next()}
  end

  def handle_info({:DOWN, ref, :process, _, _}, state) do
    case Map.get(state.monitors, ref) do
      nil -> {:noreply, state}
      workspace_id -> {:noreply, remove_workspace(state, workspace_id)}
    end
  end

  def handle_info(_, state), do: {:noreply, state}

  @impl true
  def terminate(_, state) do
    cancel_timer(state)
    if state.task, do: Task.shutdown(state.task, :brutal_kill)
    :ok
  end

  defp remove_workspace(state, workspace_id) do
    case Map.pop(state.workspaces, workspace_id) do
      {nil, _} ->
        state

      {entry, workspaces} ->
        Process.demonitor(entry.mon, [:flush])

        %{state | workspaces: workspaces, monitors: Map.delete(state.monitors, entry.mon)}
        |> schedule_next()
    end
  end

  defp maybe_run_batch(%{viewers_active?: false} = state), do: state
  defp maybe_run_batch(%{task: %Task{}} = state), do: state

  defp maybe_run_batch(state) do
    now = now_ms()
    due = due_entries(state.workspaces, now)

    if due == [] do
      schedule_next(state)
    else
      case HostConnection.backend(state.host_id) do
        {:ok, host, roots, _caps, generation} ->
          batch = Enum.take(due, @batch_size)
          ids = Enum.map(batch, & &1.workspace.id)
          workspaces = Enum.map(batch, & &1.workspace)

          task =
            Task.Supervisor.async_nolink(Workpane.WorkspaceTasks, fn ->
              run_batch(host, roots, workspaces, priority: :low, untracked: :normal)
            end)

          %{state | task: task, task_ids: ids, generation: generation}

        {:error, _} ->
          workspaces =
            Enum.reduce(due, state.workspaces, fn entry, acc ->
              send(entry.pid, {:poll_result, nil, Error.result(:disconnected)})

              Map.put(acc, entry.workspace.id, %{
                entry
                | dirty?: false,
                  due_at: next_due(entry, true)
              })
            end)

          %{state | workspaces: workspaces} |> schedule_next()
      end
    end
  end

  defp apply_batch_result(state, {:ok, results}) do
    now = now_ms()

    workspaces =
      Enum.reduce(state.task_ids, state.workspaces, fn id, acc ->
        case {Map.get(acc, id), Map.get(results, id)} do
          {nil, _} ->
            acc

          {entry, {:error, %Error{code: :busy}}} ->
            # Never mark stale on transient busy; retry shortly with jitter.
            Map.put(acc, id, %{entry | due_at: now + @busy_retry_ms + :rand.uniform(400)})

          {entry, result} when not is_nil(result) ->
            send(entry.pid, {:poll_result, state.generation, result})
            digest = :erlang.phash2(result)
            changed? = digest != entry.last_digest
            streak = if changed?, do: 0, else: min(entry.unchanged_streak + 1, 2)

            Map.put(acc, id, %{
              entry
              | dirty?: false,
                last_digest: digest,
                unchanged_streak: streak,
                due_at: now + background_interval(entry.open?, streak) + :rand.uniform(750)
            })

          {entry, nil} ->
            Map.put(acc, id, %{entry | dirty?: false, due_at: now + @busy_retry_ms})
        end
      end)

    %{state | workspaces: workspaces}
  end

  defp apply_batch_result(state, {:error, %Error{code: :busy}}) do
    now = now_ms()

    workspaces =
      Enum.reduce(state.task_ids, state.workspaces, fn id, acc ->
        case Map.get(acc, id) do
          nil -> acc
          entry -> Map.put(acc, id, %{entry | due_at: now + @busy_retry_ms + :rand.uniform(400)})
        end
      end)

    %{state | workspaces: workspaces}
  end

  defp apply_batch_result(state, {:error, _} = error) do
    now = now_ms()

    workspaces =
      Enum.reduce(state.task_ids, state.workspaces, fn id, acc ->
        case Map.get(acc, id) do
          nil ->
            acc

          entry ->
            send(entry.pid, {:poll_result, state.generation, error})

            Map.put(acc, id, %{
              entry
              | dirty?: false,
                due_at: now + background_interval(entry.open?, 0) + :rand.uniform(500)
            })
        end
      end)

    %{state | workspaces: workspaces}
  end

  defp due_entries(workspaces, now) do
    workspaces
    |> Map.values()
    |> Enum.filter(&(not &1.active? and (&1.dirty? or &1.due_at <= now)))
    |> Enum.sort_by(&{not &1.dirty?, not &1.open?, &1.due_at})
  end

  defp schedule_next(%{viewers_active?: false} = state), do: cancel_timer(state)
  defp schedule_next(%{task: %Task{}} = state), do: state

  defp schedule_next(state) do
    background =
      state.workspaces
      |> Map.values()
      |> Enum.reject(& &1.active?)

    case background do
      [] ->
        cancel_timer(state)

      entries ->
        earliest = entries |> Enum.map(& &1.due_at) |> Enum.min()
        delay = max(earliest - now_ms(), 0)
        state = cancel_timer(state)
        token = make_ref()
        ref = Process.send_after(self(), {:poll_tick, token}, delay)
        %{state | timer: {ref, token}}
    end
  end

  defp cancel_timer(%{timer: {ref, _}} = state) do
    Process.cancel_timer(ref)
    %{state | timer: nil}
  end

  defp cancel_timer(state), do: state

  defp next_due(entry, changed?) do
    streak = if changed?, do: 0, else: min(entry.unchanged_streak + 1, 2)
    now_ms() + background_interval(entry.open?, streak) + :rand.uniform(750)
  end

  defp background_interval(false, _streak), do: @closed_interval
  defp background_interval(true, streak), do: elem(@open_intervals, min(streak, 2))

  defp now_ms, do: System.monotonic_time(:millisecond)
end
