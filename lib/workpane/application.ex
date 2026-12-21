defmodule Workpane.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    with :ok <- prepare_database() do
      Supervisor.start_link(children(), strategy: :one_for_one, name: Workpane.Supervisor)
    end
  end

  defp children do
    [
      WorkpaneWeb.Telemetry,
      Workpane.Repo,
      Workpane.Auth.LoginLimit,
      {Task.Supervisor, name: Workpane.OperationTasks},
      Workpane.Backend.Slots,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:workpane, :ecto_repos), skip: skip_migrations?()},
      {Phoenix.PubSub, name: Workpane.PubSub},
      Workpane.Viewers,
      {Registry, keys: :unique, name: Workpane.HostRegistry},
      {Registry, keys: :unique, name: Workpane.HostPollerRegistry},
      {Registry, keys: :unique, name: Workpane.WorkspaceRegistry},
      {DynamicSupervisor, name: Workpane.HostSupervisor, strategy: :one_for_one},
      {DynamicSupervisor, name: Workpane.HostPollerSupervisor, strategy: :one_for_one},
      {DynamicSupervisor, name: Workpane.WorkspaceSupervisor, strategy: :one_for_one},
      {Task.Supervisor, name: Workpane.HostTasks},
      {Task.Supervisor, name: Workpane.WorkspaceTasks},
      {Registry, keys: :unique, name: Workpane.MutationRegistry},
      {Task.Supervisor, name: Workpane.MutationTasks},
      WorkpaneWeb.Endpoint
    ] ++
      if(Application.get_env(:workpane, :restore_catalog, true),
        do: [Workpane.CatalogBoot],
        else: []
      )
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    WorkpaneWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp prepare_database do
    if skip_migrations?(), do: :ok, else: Workpane.Repo.prepare_file()
  end

  defp skip_migrations? do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
