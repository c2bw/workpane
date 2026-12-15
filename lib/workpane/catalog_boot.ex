defmodule Workpane.CatalogBoot do
  @moduledoc false
  use GenServer, restart: :transient

  def start_link(_), do: GenServer.start_link(__MODULE__, :restore)

  @impl true
  def init(:restore), do: {:ok, nil, {:continue, :restore}}

  @impl true
  def handle_continue(:restore, state) do
    Enum.each(Workpane.Hosts.list(), &Workpane.HostConnection.ensure_started/1)

    for workspace <- Workpane.Workspaces.list(), workspace.monitor do
      Workpane.WorkspaceServer.ensure_started(workspace)
    end

    {:stop, :normal, state}
  end
end
