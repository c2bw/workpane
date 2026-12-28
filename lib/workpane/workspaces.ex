defmodule Workpane.Workspaces do
  @moduledoc "Workspace catalog and persistent selection."
  import Ecto.Query

  alias Workpane.{Files, Git, HostConnection, Repo, WorkspaceServer}
  alias Workpane.Backend.{Error, PathScope}
  alias Workpane.Workspaces.{UISession, Workspace}

  @session_id 1
  @topic "workspace-catalog"

  def topic, do: @topic

  def list do
    Repo.all(from w in Workspace, order_by: [asc: w.host_id, asc: w.position, asc: w.id])
  end

  def get(id), do: Repo.get(Workspace, id)

  def active do
    case Repo.get(UISession, @session_id) do
      %UISession{active_workspace_id: id} when is_integer(id) -> get(id)
      _ -> nil
    end
  end

  def register(host_id, root, relative, kind \\ :auto) do
    with {:ok, host, roots, capabilities, generation} <- HostConnection.backend(host_id),
         true <- root in roots,
         {:ok, path} <- Files.directory(host, root, relative),
         {:ok, metadata} <- registration_kind(host, path, roots, capabilities, kind),
         {:ok, _, _, _, ^generation} <- HostConnection.backend(host_id) do
      persist(host_id, path, metadata)
    else
      false -> Error.result(:outside_root)
      {:ok, _, _, _, _} -> Error.result(:disconnected)
      {:error, _} = error -> error
    end
  end

  def select(%Workspace{} = workspace) do
    now = DateTime.utc_now(:second)

    Repo.transact(fn ->
      with {:ok, selected} <-
             workspace
             |> Workspace.edit(%{open: true})
             |> Ecto.Changeset.change(last_activity_at: now)
             |> Repo.update(),
           {:ok, _} <-
             Repo.insert(%UISession{id: @session_id, active_workspace_id: workspace.id},
               on_conflict: [set: [active_workspace_id: workspace.id], inc: [revision: 1]],
               conflict_target: [:id]
             ) do
        {:ok, selected}
      end
    end)
    |> changed()
  end

  def update(%Workspace{} = workspace, attrs) do
    with {:ok, updated} <- workspace |> Workspace.edit(attrs) |> Repo.update() do
      if updated.monitor,
        do: WorkspaceServer.ensure_started(updated),
        else: WorkspaceServer.stop(updated.id)

      if not updated.open and match?(%Workspace{id: id} when id == updated.id, active()) do
        Repo.update_all(from(s in UISession, where: s.active_workspace_id == ^updated.id),
          set: [active_workspace_id: nil],
          inc: [revision: 1]
        )
      end

      changed({:ok, updated})
    end
  end

  def move(%Workspace{} = workspace, direction) when direction in [:up, :down] do
    reorder(workspace, fn siblings ->
      index = Enum.find_index(siblings, &(&1.id == workspace.id))
      target = if direction == :up, do: index - 1, else: index + 1

      if target in 0..(length(siblings) - 1),
        do: {:ok, Enum.slide(siblings, index, target)},
        else: {:ok, siblings}
    end)
  end

  @doc "Places a workspace before a sibling on the same host, or last when `before_id` is nil."
  def place(%Workspace{id: id} = workspace, before_id) when before_id != id do
    reorder(workspace, fn siblings ->
      {[moved], others} = Enum.split_with(siblings, &(&1.id == id))

      case before_id && Enum.find_index(others, &(&1.id == before_id)) do
        nil when is_nil(before_id) -> {:ok, others ++ [moved]}
        nil -> Error.result(:not_found)
        index -> {:ok, List.insert_at(others, index, moved)}
      end
    end)
  end

  def place(%Workspace{} = workspace, _), do: {:ok, workspace}

  defp reorder(workspace, fun) do
    result =
      Repo.transact(fn ->
        siblings =
          Repo.all(
            from w in Workspace,
              where: w.host_id == ^workspace.host_id,
              order_by: [asc: w.position, asc: w.id]
          )

        with true <- Enum.any?(siblings, &(&1.id == workspace.id)) || Error.result(:not_found),
             {:ok, ordered} <- fun.(siblings) do
          ordered
          |> Enum.with_index()
          |> Enum.each(fn {item, position} ->
            Repo.update_all(from(w in Workspace, where: w.id == ^item.id),
              set: [position: position]
            )
          end)

          {:ok, workspace}
        end
      end)

    changed(result)
  end

  def remove(%Workspace{} = workspace) do
    result =
      Repo.transact(fn ->
        if Workpane.Sessions.unsaved?(workspace.id),
          do: Error.result(:conflict),
          else: Repo.delete(workspace)
      end)

    with {:ok, removed} <- result do
      WorkspaceServer.stop(workspace.id)
      changed({:ok, removed})
    end
  end

  def backend(workspace) do
    with {:ok, host, roots, _, generation} <- HostConnection.backend(workspace.host_id),
         root when is_binary(root) <- Enum.find(roots, &PathScope.within?(workspace.root, &1)),
         {:ok, path} <- Files.directory(host, root, PathScope.relative_to(workspace.root, root)),
         true <- path == workspace.root do
      {:ok, host, generation}
    else
      {:error, _} = error -> error
      _ -> Error.result(:outside_root)
    end
  end

  def mutate(%Workspace{kind: :git} = workspace, request, expected) do
    with_write(workspace, fn host, current ->
      Git.Mutations.execute(host, current.root, request, expected)
    end)
  end

  def with_write(workspace, operation) do
    task =
      Task.Supervisor.async_nolink(Workpane.MutationTasks, fn ->
        key = {workspace.host_id, workspace.git_common_dir || workspace.root}

        Workpane.MutationLease.run(key, fn ->
          try do
            with %{state: :ready} <- WorkspaceServer.snapshot(workspace.id),
                 %Workspace{monitor: true} = current <- get(workspace.id),
                 {:ok, host, _generation} <- backend(current) do
              operation.(host, current)
            else
              {:error, _} = error -> error
              _ -> Error.result(:disconnected)
            end
          after
            WorkspaceServer.refresh(workspace.id)
          end
        end)
      end)

    Task.await(task, :infinity)
  end

  defp persist(host_id, path, metadata) do
    result =
      Repo.transact(fn ->
        case Repo.get_by(Workspace, host_id: host_id, root: path) do
          %Workspace{} = workspace ->
            {:ok, workspace}

          nil ->
            position =
              Repo.one(from w in Workspace, where: w.host_id == ^host_id, select: max(w.position))

            label = path |> Path.basename() |> String.slice(0, 120)

            attrs =
              Map.merge(metadata, %{
                host_id: host_id,
                root: path,
                label: label,
                position: (position || -1) + 1
              })

            attrs |> Workspace.registration() |> Repo.insert()
        end
      end)

    with {:ok, workspace} <- result,
         {:ok, _} <- select(workspace) do
      if workspace.monitor, do: WorkspaceServer.ensure_started(workspace)
      {:ok, workspace}
    end
  end

  defp registration_kind(_, _, _, _, :folder), do: {:ok, %{kind: :folder}}

  defp registration_kind(host, path, roots, capabilities, :auto) do
    with {:ok, info} <- Git.discover(host, path, capabilities) do
      case info do
        nil ->
          {:ok, %{kind: :folder}}

        %{root: ^path} ->
          {:ok, info |> Map.delete(:root) |> Map.put(:kind, :git)}

        %{root: git_root} ->
          if Enum.any?(roots, &PathScope.within?(git_root, &1)),
            do: Error.result(:conflict, %{git_root: git_root}),
            else: {:ok, %{kind: :folder}}
      end
    end
  end

  defp changed({:ok, workspace} = result) do
    Phoenix.PubSub.broadcast(Workpane.PubSub, @topic, {:workspace_catalog, workspace.id})
    result
  end

  defp changed(error), do: error
end
