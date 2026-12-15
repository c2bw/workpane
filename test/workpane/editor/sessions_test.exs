defmodule Workpane.SessionsTest do
  use Workpane.DataCase

  alias Workpane.{Repo, Sessions}
  alias Workpane.Backend.Error
  alias Workpane.Hosts.Host
  alias Workpane.Workspaces.Workspace

  test "draft writes and deletes require the current revision" do
    host = Repo.insert!(%Host{type: :local, label: "Fixture", roots: ["/fixture"]})

    workspace =
      Repo.insert!(%Workspace{
        host_id: host.id,
        root: "/fixture",
        label: "Fixture",
        kind: :folder
      })

    assert {:ok, tab} = Sessions.open_tab(workspace.id, "draft.txt")
    assert {:ok, 1} = Sessions.put_draft(tab, 0, "base", "identity", "first")

    assert {:error, %Error{code: :conflict}} =
             Sessions.put_draft(tab, 0, "base", "identity", "stale")

    assert {:ok, 2} = Sessions.put_draft(tab, 1, "base", "identity", "newer")
    assert {:error, %Error{code: :conflict}} = Sessions.discard(tab, 1)
    assert %{bytes: "newer", revision: 2} = Sessions.draft(tab.id)
    assert :ok = Sessions.position(tab, 3, 5, 120)
    assert [%{anchor: 3, head: 5, scroll_top: 120}] = Sessions.tabs(workspace.id)
    assert {:error, %Error{code: :conflict}} = Sessions.close(tab, false)
    assert :ok = Sessions.discard(tab, 2)
  end
end
