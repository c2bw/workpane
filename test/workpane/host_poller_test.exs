defmodule Workpane.HostPollerTest do
  use Workpane.DataCase

  alias Workpane.{
    Git,
    GitWorkflow,
    HostConnection,
    HostPoller,
    Hosts,
    PubSub,
    Viewers,
    WorkspaceServer,
    Workspaces
  }

  alias Workpane.Backend.Error
  alias Workpane.Workspaces.Workspace

  @tag :tmp_dir
  test "run_batch inspects 12 mixed workspaces in one command and enforces path scope", %{
    tmp_dir: root
  } do
    outside = Path.join(System.tmp_dir!(), "wp-outside-#{System.unique_integer([:positive])}")
    File.mkdir_p!(outside)
    on_exit(fn -> File.rm_rf!(outside) end)

    git_workspaces =
      for i <- 1..10 do
        dir = Path.join(root, "repo-#{i}")
        init_repo(dir)

        if rem(i, 2) == 0 do
          File.write!(Path.join(dir, "tracked.txt"), "modified #{i}\n")
          File.write!(Path.join(dir, "untracked 'special' #{i}.txt"), "new\n")
        end

        %Workspace{id: i, host_id: 1, root: dir, kind: :git, open: true}
      end

    plain_dir = Path.join(root, "plain-folder")
    File.mkdir_p!(plain_dir)
    plain_ws = %Workspace{id: 11, host_id: 1, root: plain_dir, kind: :folder, open: true}

    missing_ws = %Workspace{
      id: 12,
      host_id: 1,
      root: Path.join(root, "does-not-exist"),
      kind: :git,
      open: true
    }

    symlink_path = Path.join(root, "escape-link")
    File.ln_s!(outside, symlink_path)
    symlink_ws = %Workspace{id: 13, host_id: 1, root: symlink_path, kind: :folder, open: true}

    outside_ws = %Workspace{id: 14, host_id: 1, root: outside, kind: :folder, open: true}

    all = git_workspaces ++ [plain_ws, missing_ws, symlink_ws, outside_ws]

    assert {:ok, results} = HostPoller.run_batch(:local, [root], all)
    assert map_size(results) == 14

    for i <- 1..10 do
      assert {:ok, %Git.Status{} = status} = results[i]
      assert status.branch == "main"
      assert status.worktree_tree == nil

      if rem(i, 2) == 0 do
        assert status.unstaged == 1
        assert status.untracked == 1
      else
        assert status.unstaged == 0
        assert status.untracked == 0
      end
    end

    assert {:ok, nil} = results[11]
    assert {:error, %Error{code: :not_found}} = results[12]
    assert {:error, %Error{code: :outside_root}} = results[13]
    assert {:error, %Error{code: :outside_root}} = results[14]
  end

  @tag :tmp_dir
  test "run_batch falls back cleanly when combined batch output is truncated", %{tmp_dir: root} do
    workspaces =
      for i <- 1..3 do
        dir = Path.join(root, "trunc-#{i}")
        init_repo(dir)
        File.write!(Path.join(dir, "extra-#{i}.txt"), "hello\n")
        %Workspace{id: i, host_id: 1, root: dir, kind: :git, open: true}
      end

    # Tiny output_limit forces truncation mid-batch; fallback still resolves every repo cleanly.
    assert {:ok, results} = HostPoller.run_batch(:local, [root], workspaces, output_limit: 120)

    for i <- 1..3 do
      assert {:ok, %Git.Status{branch: "main", untracked: 1}} = results[i]
    end
  end

  @tag :tmp_dir
  test "12 concurrent WorkspaceServers become ready cleanly without busy-stale flapping", %{
    tmp_dir: root
  } do
    Ecto.Adapters.SQL.Sandbox.mode(Workpane.Repo, {:shared, self()})

    previous_roots = Application.get_env(:workpane, :local_roots)
    Application.put_env(:workpane, :local_roots, [root])

    on_exit(fn ->
      if is_nil(previous_roots),
        do: Application.delete_env(:workpane, :local_roots),
        else: Application.put_env(:workpane, :local_roots, previous_roots)
    end)

    {:ok, host} = Hosts.create(%{type: :local, label: "Local 12x", roots: [root]})

    on_exit(fn ->
      case Registry.lookup(Workpane.HostRegistry, host.id) do
        [{pid, _}] -> DynamicSupervisor.terminate_child(Workpane.HostSupervisor, pid)
        [] -> :ok
      end

      case Registry.lookup(Workpane.HostPollerRegistry, host.id) do
        [{pid, _}] -> DynamicSupervisor.terminate_child(Workpane.HostPollerSupervisor, pid)
        [] -> :ok
      end
    end)

    assert :ok = wait_until(fn -> HostConnection.status(host.id).state == :ready end)

    # Keep a viewer alive so polling is active.
    viewer = spawn(fn -> Process.sleep(:infinity) end)
    on_exit(fn -> Process.exit(viewer, :kill) end)
    assert :ok = Viewers.register(viewer)

    workspaces =
      for i <- 1..12 do
        dir = Path.join(root, "ws-#{i}")
        init_repo(dir)
        File.write!(Path.join(dir, "tracked.txt"), "edit #{i}\n")
        {:ok, ws} = Workspaces.register(host.id, root, "ws-#{i}", :auto)
        ws
      end

    on_exit(fn ->
      Enum.each(workspaces, &WorkspaceServer.stop(&1.id))
    end)

    # All 12 workspaces must reach :ready cleanly via active fast lane + batched HostPoller.
    assert :ok =
             wait_until(
               fn ->
                 Enum.all?(workspaces, fn ws ->
                   WorkspaceServer.snapshot(ws.id).state == :ready
                 end)
               end,
               5_000
             )

    active = Workspaces.active()
    assert active.id == List.last(workspaces).id

    # Active workspace has worktree_tree populated; background workspaces skip it to save IOPS.
    active_status = WorkspaceServer.git_status(active.id)
    assert is_binary(active_status.worktree_tree)

    # Each workspace was active when registered and may have loaded that way, so poll them again.
    background = Enum.reject(workspaces, &(&1.id == active.id))
    Enum.each(background, &WorkspaceServer.refresh(&1.id))

    assert :ok =
             wait_until(
               fn ->
                 Enum.all?(background, &is_nil(WorkspaceServer.git_status(&1.id).worktree_tree))
               end,
               5_000
             )

    for ws <- background, do: assert(WorkspaceServer.git_status(ws.id).unstaged == 1)

    # Unchanged background workspace stays quiet (no redundant broadcasts or stale transitions).
    Phoenix.PubSub.subscribe(PubSub, WorkspaceServer.topic())
    bg = hd(workspaces)
    bg_id = bg.id
    initial_rev = WorkspaceServer.snapshot(bg_id).revision
    WorkspaceServer.refresh(bg_id)
    refute_receive {:workspace_snapshot, ^bg_id, _}, 400
    assert WorkspaceServer.snapshot(bg_id).revision == initial_rev

    # Modifying a file in a background workspace triggers an update on refresh.
    File.write!(Path.join(bg.root, "new-file.txt"), "added\n")
    WorkspaceServer.refresh(bg_id)

    assert_receive {:workspace_snapshot, ^bg_id, %{state: :ready, git: %{untracked: 1}}}, 2_000
  end

  defp init_repo(dir) do
    File.mkdir_p!(dir)
    GitWorkflow.git!(:local, dir, ["init", "-q", "-b", "main"])
    GitWorkflow.git!(:local, dir, ["config", "user.name", "Tester"])
    GitWorkflow.git!(:local, dir, ["config", "user.email", "tester@example.invalid"])
    File.write!(Path.join(dir, "tracked.txt"), "initial\n")
    GitWorkflow.git!(:local, dir, ["add", "--", "tracked.txt"])
    GitWorkflow.git!(:local, dir, ["commit", "-qm", "Initial"])
  end

  defp wait_until(fun, timeout_ms \\ 3_000) do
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
