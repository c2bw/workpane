defmodule WorkpaneWeb.WorkspaceLiveTest do
  use WorkpaneWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Workpane.{
    Auth,
    GitWorkflow,
    HostConnection,
    HostPoller,
    Hosts,
    Repo,
    WorkspaceServer,
    Workspaces
  }

  setup %{tmp_dir: root} do
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

    hash = Argon2.hash_pwd_salt("liveview test password")
    previous_roots = Application.get_env(:workpane, :local_roots)
    Application.put_env(:workpane, :admin_password_hash, hash)
    Application.put_env(:workpane, :local_roots, [root])
    Workpane.Auth.LoginLimit.clear()

    {:ok, host} = Hosts.create(%{type: :local, label: "Local Test", roots: [root]})

    on_exit(fn ->
      Enum.each(Workspaces.list(), &WorkspaceServer.stop(&1.id))
      HostPoller.stop(host.id)
      HostConnection.stop(host.id)
      Application.delete_env(:workpane, :admin_password_hash)

      if is_nil(previous_roots),
        do: Application.delete_env(:workpane, :local_roots),
        else: Application.put_env(:workpane, :local_roots, previous_roots)
    end)

    assert :ok = wait_until(fn -> HostConnection.status(host.id).state == :ready end)

    {:ok, conn: authenticated_conn(), host: host, root: root}
  end

  @tag :tmp_dir
  test "multi-tab selection stays isolated via /workspaces/:id", %{
    conn: conn,
    host: host,
    root: root
  } do
    dir_a = Path.join(root, "alpha")
    dir_b = Path.join(root, "beta")
    init_repo(dir_a)
    init_repo(dir_b)

    {:ok, ws_a} = Workspaces.register(host.id, root, "alpha", :auto)
    {:ok, ws_b} = Workspaces.register(host.id, root, "beta", :auto)

    {:ok, tab1, html1} = live(conn, ~p"/workspaces/#{ws_a.id}")
    assert html1 =~ ~s(id="active-workspace")
    assert html1 =~ "alpha"

    {:ok, tab2, html2} = live(conn, ~p"/workspaces/#{ws_b.id}")
    assert html2 =~ "beta"

    # Switching Tab 2 to alpha must not hijack Tab 1 when Tab 2 switches back to beta
    tab2 |> element("#workspace-#{ws_a.id}") |> render_click()
    assert_patch(tab2, ~p"/workspaces/#{ws_a.id}")

    tab2 |> element("#workspace-#{ws_b.id}") |> render_click()
    assert_patch(tab2, ~p"/workspaces/#{ws_b.id}")

    # Tab 1 remains on alpha
    assert render(tab1) =~ ~s(<span class="topbar-crumb">alpha</span>)
    assert render(tab2) =~ ~s(<span class="topbar-crumb">beta</span>)
  end

  @tag :tmp_dir
  test "workspaces are reordered by dropping and by moving", %{conn: conn, host: host, root: root} do
    [a, b, c] =
      for name <- ~w(alpha beta gamma) do
        File.mkdir_p!(Path.join(root, name))
        {:ok, workspace} = Workspaces.register(host.id, root, name, :folder)
        workspace.id
      end

    order = fn -> Enum.map(Workspaces.list(), & &1.id) end
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{a}")

    drop = fn id, before_id ->
      view
      |> element("#workspace-list-#{host.id}")
      |> render_hook("place-workspace", %{
        "id" => to_string(id),
        "before" => before_id && to_string(before_id)
      })
    end

    drop.(c, a)
    assert order.() == [c, a, b]

    assert :ok =
             wait_until(fn ->
               ~r/id="workspace-item-(\d+)"/
               |> Regex.scan(render(view), capture: :all_but_first)
               |> List.flatten() == Enum.map([c, a, b], &to_string/1)
             end)

    drop.(c, b)
    assert order.() == [a, c, b]
    drop.(a, nil)
    assert order.() == [c, b, a]
    drop.(b, b)
    assert order.() == [c, b, a]

    # A target removed in another tab leaves the order alone.
    assert drop.(a, 999_999) =~ "This workspace is unavailable."
    assert order.() == [c, b, a]

    view |> element(~s(button[phx-click="up"])) |> render_click()
    assert order.() == [c, a, b]
    view |> element(~s(button[phx-click="down"])) |> render_click()
    view |> element(~s(button[phx-click="down"])) |> render_click()
    assert order.() == [c, b, a]
  end

  @tag :tmp_dir
  test "source control reviews, stages, and commits changes", %{
    conn: conn,
    host: host,
    root: root
  } do
    dir = Path.join(root, "repo-sc")
    init_repo(dir)
    File.write!(Path.join(dir, "notes.txt"), "updated line\n")

    {:ok, ws} = Workspaces.register(host.id, root, "repo-sc", :auto)
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}")

    assert :ok =
             wait_until(fn ->
               html = render(view)
               html =~ "notes.txt" and html =~ "Ready"
             end)

    # Review file diff
    view
    |> element(~s(button[phx-click="review-file"][phx-value-path="notes.txt"]))
    |> render_click()

    assert :ok = wait_until(fn -> render(view) =~ "updated line" end)

    # Stage file
    view
    |> element(~s(button[phx-click="mutate-file"][phx-value-path="notes.txt"]))
    |> render_click()

    assert :ok = wait_until(fn -> render(view) =~ "Stage completed." end)

    # Commit staged file
    view
    |> form("#commit-form", %{"message" => "Update notes"})
    |> render_submit()

    assert :ok = wait_until(fn -> render(view) =~ "Commit completed." end)
  end

  @tag :tmp_dir
  test "a git result only shows in the workspace that produced it", %{
    conn: conn,
    host: host,
    root: root
  } do
    {view, ws_a, ws_b, _dir_a} = open_two_repos(conn, host, root)

    view
    |> element(~s(button[phx-click="mutate-file"][phx-value-path="notes.txt"]))
    |> render_click()

    assert :ok = wait_until(fn -> has_element?(view, "#git-result", "Stage completed.") end)

    select_workspace(view, ws_b)
    refute has_element?(view, "#git-result")
    assert has_element?(view, ".empty-stage", "Select a file to inspect its diff")

    select_workspace(view, ws_a)
    assert has_element?(view, "#git-result", "Stage completed.")
  end

  @tag :tmp_dir
  test "a git operation finishing after a switch reports to its own workspace", %{
    conn: conn,
    host: host,
    root: root
  } do
    {view, ws_a, ws_b, dir_a} = open_two_repos(conn, host, root)
    {_, 0} = System.cmd("git", ["-C", dir_a, "add", "notes.txt"])
    release = Path.join(root, "release")
    hook = Path.join(dir_a, ".git/hooks/pre-commit")
    File.mkdir_p!(Path.dirname(hook))

    # Hold the commit open until the test has switched away, then reject it.
    File.write!(hook, """
    #!/bin/sh
    i=0
    while [ ! -e "#{release}" ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i + 1)); done
    echo "rejected by alpha hook" >&2
    exit 1
    """)

    File.chmod!(hook, 0o755)
    view |> element(~s(button[phx-click="refresh-workspace"])) |> render_click()

    assert :ok =
             wait_until(fn ->
               has_element?(view, ~s(button[phx-value-path="notes.txt"][phx-value-side="staged"])) and
                 has_element?(view, ".status-pill", "Ready")
             end)

    view |> form("#commit-form", %{"message" => "Update notes"}) |> render_submit()
    assert has_element?(view, ".review-stage .banner", ~r/^\s*Commit in progress…\s*$/)

    select_workspace(view, ws_b)
    assert has_element?(view, ".review-stage .banner", "Commit in progress in alpha…")

    File.write!(release, "")
    assert :ok = wait_until(fn -> not has_element?(view, ".review-stage .banner") end)
    refute has_element?(view, "#git-result")

    select_workspace(view, ws_a)
    assert has_element?(view, "#git-result", "rejected by alpha hook")
  end

  @tag :tmp_dir
  test "editor opens files, handles clean save gracefully, saves drafts, and enforces session revocation",
       %{conn: conn, host: host, root: root} do
    dir = Path.join(root, "folder-edit")
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "hello.ex"), "IO.puts(:hello)\n")

    {:ok, ws} = Workspaces.register(host.id, root, "folder-edit", :folder)
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws.id}")

    assert :ok = wait_until(fn -> render(view) =~ "hello.ex" end)

    # Open the file in EditorPane
    view
    |> element(~s(button[phx-click="open"][phx-value-path="hello.ex"]))
    |> render_click()

    assert :ok = wait_until(fn -> render(view) =~ "Save file" end)
    [tab] = Workpane.Sessions.tabs(ws.id)

    # Pressing Cmd+S on a clean document shows a polite status instead of an error
    render_hook(element(view, "#workpane-editor"), "editor-save", %{
      "tab" => tab.id,
      "revision" => 0
    })

    assert render(view) =~ "No unsaved changes."

    # Revoking the session in DB causes LiveComponent events to redirect to /login
    Repo.delete_all(Auth.Session)

    assert {:error, {:redirect, %{to: "/login"}}} =
             view |> element(~s(button[phx-click="toggle-hidden"])) |> render_click()
  end

  @tag :tmp_dir
  test "saving a draft survives an immediate tab switch", %{conn: conn, host: host, root: root} do
    dir = Path.join(root, "switching")
    File.mkdir_p!(dir)
    path_a = Path.join(dir, "a.txt")
    path_b = Path.join(dir, "b.txt")
    File.write!(path_a, "A original\n")
    File.write!(path_b, "B original\n")

    {:ok, ws} = Workspaces.register(host.id, root, "switching", :auto)
    {:ok, view, _} = live(conn, ~p"/workspaces/#{ws.id}")
    open_file(view, "b.txt")
    open_file(view, "a.txt")

    tabs = Map.new(Workpane.Sessions.tabs(ws.id), &{&1.path, &1})
    tab_a = tabs["a.txt"]
    tab_b = tabs["b.txt"]

    # The client sends both events before it has seen the draft acknowledgement.
    push_draft(view, tab_a, "A original\n", "A edited\n", true)
    select_tab(view, tab_b)

    assert :ok = wait_until(fn -> File.read!(path_a) == "A edited\n" end)
    assert :ok = wait_until(fn -> is_nil(Workpane.Sessions.draft(tab_a.id)) end)
    assert :ok = wait_until(fn -> has_element?(view, ".editor-surface h2", "b.txt") end)

    # A plain draft of B stays a draft.
    push_draft(view, tab_b, "B original\n", "B edited\n", false)
    assert Workpane.Sessions.draft(tab_b.id).bytes == "B edited\n"
    assert File.read!(path_b) == "B original\n"
    assert has_element?(view, ".editor-surface h2", "b.txt")
  end

  @tag :tmp_dir
  test "finishing a save leaves another open tab loaded", %{root: root} do
    socket = %Phoenix.LiveView.Socket{
      assigns: %{
        __changed__: %{},
        saving?: true,
        notice: nil,
        tab: %{id: 2, path: "b.txt"},
        document: %{tab: %{id: 2}, text: root}
      }
    }

    saved = %{id: 1, path: "a.txt"}

    for result <- [{:ok, "identity"}, Workpane.Backend.Error.result(:conflict)] do
      {:noreply, updated} =
        WorkpaneWeb.EditorPane.handle_async(:save, {:ok, {saved, result}}, socket)

      assert updated.assigns.document == socket.assigns.document
      refute updated.assigns.saving?
      assert updated.assigns.notice =~ "a.txt"
    end
  end

  defp open_two_repos(conn, host, root) do
    [ws_a, ws_b] =
      for name <- ~w(alpha beta) do
        init_repo(Path.join(root, name))
        {:ok, workspace} = Workspaces.register(host.id, root, name, :auto)
        workspace
      end

    dir_a = Path.join(root, "alpha")
    File.write!(Path.join(dir_a, "notes.txt"), "updated line\n")
    {:ok, view, _html} = live(conn, ~p"/workspaces/#{ws_a.id}")

    assert :ok =
             wait_until(fn ->
               html = render(view)
               html =~ "notes.txt" and html =~ "Ready"
             end)

    {view, ws_a, ws_b, dir_a}
  end

  defp select_workspace(view, workspace) do
    view |> element("#workspace-#{workspace.id}") |> render_click()
    assert_patch(view, ~p"/workspaces/#{workspace.id}")
  end

  defp open_file(view, path) do
    button = ~s(button[phx-click="open"][phx-value-path="#{path}"])
    assert :ok = wait_until(fn -> has_element?(view, button) end)
    view |> element(button) |> render_click()
    assert :ok = wait_until(fn -> has_element?(view, ".editor-surface h2", path) end)
  end

  defp select_tab(view, tab) do
    view
    |> element(~s(button[phx-click="select-tab"][phx-value-id="#{tab.id}"]))
    |> render_click()
  end

  defp push_draft(view, tab, disk, text, save?) do
    # Drain earlier loads so the base token belongs to this document.
    render(view)
    base = base_token(view, tab.id, disk)

    render_hook(element(view, "#workpane-editor"), "editor-draft", %{
      "tab" => tab.id,
      "base" => base,
      "revision" => 0,
      "text" => text,
      "save" => save?
    })
  end

  defp base_token(view, id, text) do
    render_hook(element(view, "#workpane-editor"), "editor-ready", %{})
    assert_push_event(view, "editor:load", %{tab: ^id, text: ^text, base: base})
    base
  end

  defp init_repo(dir) do
    File.mkdir_p!(dir)
    GitWorkflow.git!(:local, dir, ["init", "-q", "-b", "main"])
    GitWorkflow.git!(:local, dir, ["config", "user.name", "Tester"])
    GitWorkflow.git!(:local, dir, ["config", "user.email", "tester@example.invalid"])
    File.write!(Path.join(dir, "notes.txt"), "initial\n")
    GitWorkflow.git!(:local, dir, ["add", "--", "notes.txt"])
    GitWorkflow.git!(:local, dir, ["commit", "-qm", "Initial"])
  end

  defp authenticated_conn do
    form = get(build_conn(), ~p"/login")

    [_, token] =
      Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, html_response(form, 200))

    form
    |> post(~p"/login", %{"_csrf_token" => token, "password" => "liveview test password"})
    |> recycle()
  end

  defp wait_until(fun, timeout_ms \\ 4_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait(fun, deadline)
  end

  defp do_wait(fun, deadline) do
    if fun.() do
      :ok
    else
      if System.monotonic_time(:millisecond) >= deadline do
        :timeout
      else
        Process.sleep(50)
        do_wait(fun, deadline)
      end
    end
  end
end
