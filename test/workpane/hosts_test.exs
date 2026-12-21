defmodule Workpane.HostsTest do
  use Workpane.DataCase

  alias Workpane.{HostConnection, HostPoller, Hosts, Repo}
  alias Workpane.Backend.Error
  alias Workpane.Workspaces.Workspace

  test "delete removes an unused host and stops its connection and poller" do
    {:ok, host} = Hosts.create(%{type: :local, label: "Temp Local", roots: ["/tmp"]})
    assert {:ok, _} = HostPoller.ensure_started(host.id)
    assert [{_, _}] = Registry.lookup(Workpane.HostRegistry, host.id)
    assert [{_, _}] = Registry.lookup(Workpane.HostPollerRegistry, host.id)

    assert {:ok, _} = Hosts.delete(host)
    assert Hosts.get(host.id) == nil
    assert Registry.lookup(Workpane.HostRegistry, host.id) == []
    assert Registry.lookup(Workpane.HostPollerRegistry, host.id) == []
  end

  test "delete refuses a host that still has registered workspaces" do
    {:ok, host} = Hosts.create(%{type: :local, label: "Busy Local", roots: ["/tmp"]})

    on_exit(fn ->
      HostPoller.stop(host.id)
      HostConnection.stop(host.id)
    end)

    Repo.insert!(%Workspace{
      host_id: host.id,
      root: "/tmp/project",
      label: "Project",
      kind: :folder
    })

    assert {:error, %Error{code: :conflict}} = Hosts.delete(host)
    assert Hosts.get(host.id) != nil
  end
end
