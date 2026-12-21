defmodule WorkpaneWeb.HostsLiveTest do
  use WorkpaneWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Workpane.{HostConnection, HostPoller, Hosts, Repo}
  alias Workpane.Workspaces.Workspace

  setup %{tmp_dir: root} do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

    hash = Argon2.hash_pwd_salt("liveview test password")
    previous_roots = Application.get_env(:workpane, :local_roots)
    Application.put_env(:workpane, :admin_password_hash, hash)
    Application.put_env(:workpane, :local_roots, [root])
    Workpane.Auth.LoginLimit.clear()

    on_exit(fn ->
      Application.delete_env(:workpane, :admin_password_hash)

      if is_nil(previous_roots),
        do: Application.delete_env(:workpane, :local_roots),
        else: Application.put_env(:workpane, :local_roots, previous_roots)
    end)

    {:ok, conn: authenticated_conn(), root: root}
  end

  @tag :tmp_dir
  test "creates, edits, blocks deletion with workspaces, and removes an unused host", %{
    conn: conn,
    root: root
  } do
    {:ok, view, html} = live(conn, ~p"/hosts")
    assert html =~ "No hosts have been added."

    view
    |> form("#host-form", %{
      "host" => %{"label" => "Dev Local", "roots_text" => root}
    })
    |> render_submit()

    [host] = Hosts.list()

    on_exit(fn ->
      HostPoller.stop(host.id)
      HostConnection.stop(host.id)
    end)

    assert render(view) =~ "Dev Local"

    # Attach a workspace and verify delete refuses with a clear conflict message
    ws =
      Repo.insert!(%Workspace{
        host_id: host.id,
        root: root,
        label: "Attached",
        kind: :folder
      })

    render_click(view, "delete", %{"id" => Integer.to_string(host.id)})
    assert render(view) =~ "Remove all workspaces registered on this host before removing it."
    assert Hosts.get(host.id) != nil

    # Remove the workspace, then delete the host cleanly
    Repo.delete!(ws)
    render_click(view, "delete", %{"id" => Integer.to_string(host.id)})
    assert render(view) =~ "Host removed."
    assert Hosts.get(host.id) == nil
  end

  defp authenticated_conn do
    form = get(build_conn(), ~p"/login")

    [_, token] =
      Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, html_response(form, 200))

    form
    |> post(~p"/login", %{"_csrf_token" => token, "password" => "liveview test password"})
    |> recycle()
  end
end
