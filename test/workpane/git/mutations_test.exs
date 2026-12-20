defmodule Workpane.Git.MutationsTest do
  use ExUnit.Case, async: true

  alias Workpane.{Git, GitWorkflow}
  alias Workpane.Backend.Error
  alias Workpane.Git.Mutations

  @tag :tmp_dir
  test "local workflow uses a real bare upstream and rejects divergence", %{tmp_dir: temp} do
    root = Path.join(temp, "workspace")
    origin = Path.join(temp, "upstream")
    peer = Path.join(temp, "peer")
    File.mkdir!(root)
    git(root, ["init", "-q", "-b", "main"])
    git(root, ["config", "user.name", "Operator"])
    git(root, ["config", "user.email", "operator@example.invalid"])
    git(temp, ["init", "--bare", "-q", "-b", "main", origin])
    File.write!(Path.join(root, "notes.txt"), "initial\n")
    git(root, ["add", "--", "notes.txt"])
    git(root, ["commit", "-m", "Initial"])
    git(root, ["remote", "add", "origin", origin])

    GitWorkflow.exercise(:local, root, origin, peer)
    assert {:ok, clean} = Git.status(:local, root)
    assert {:ok, _} = Mutations.execute(:local, root, {:create_branch, "work"}, clean)
    assert {:ok, %{branch: "work"} = on_work} = Git.status(:local, root)
    assert {:ok, _} = Mutations.execute(:local, root, {:switch, "main"}, on_work)

    File.write!(Path.join(root, "notes.txt"), "local divergence\n")
    git(root, ["commit", "-am", "Local edit"])
    File.write!(Path.join(peer, "notes.txt"), "remote divergence\n")

    git(peer, [
      "-c",
      "user.name=Peer",
      "-c",
      "user.email=peer@example.invalid",
      "commit",
      "-am",
      "Remote edit"
    ])

    git(peer, ["push", "origin", "main"])
    assert {:ok, diverged} = Git.status(:local, root)

    assert {:error, %Error{code: :git_failed}} =
             Mutations.execute(:local, root, {:pull, "origin", "main"}, diverged)

    assert {:error, %Error{code: :git_failed}} =
             Mutations.execute(:local, root, {:push, "origin", "main"}, diverged)

    assert {:ok, %{head: head}} = Git.status(:local, root)
    assert head == diverged.head
  end

  @tag :tmp_dir
  test "merge integrates a local branch into the checked-out branch", %{tmp_dir: root} do
    git(root, ["init", "-q", "-b", "main"])
    git(root, ["config", "user.name", "Operator"])
    git(root, ["config", "user.email", "operator@example.invalid"])
    git(root, ["config", "merge.ff", "true"])
    git(root, ["commit", "--allow-empty", "-m", "Initial"])
    git(root, ["switch", "-c", "feature/work"])
    File.write!(Path.join(root, "feature.txt"), "feature\n")
    git(root, ["add", "--", "feature.txt"])
    git(root, ["commit", "-m", "Feature change"])
    assert {:ok, %{head: feature_head}} = Git.status(:local, root)
    git(root, ["tag", "refs/heads/tag-only"])
    git(root, ["switch", "main"])
    git(root, ["commit", "--allow-empty", "-m", "Main change"])
    assert {:ok, %{head: main_head} = clean} = Git.status(:local, root)

    assert {:error, %Error{code: :invalid_input}} =
             Mutations.execute(:local, root, {:merge, "tag-only"}, clean)

    File.write!(Path.join(root, "draft.txt"), "draft\n")

    assert {:error, %Error{code: :conflict}} =
             Mutations.execute(:local, root, {:merge, "feature/work"}, clean)

    assert File.read!(Path.join(root, "draft.txt")) == "draft\n"
    File.rm!(Path.join(root, "draft.txt"))

    assert {:ok, _} = Mutations.execute(:local, root, {:merge, "feature/work"}, clean)
    assert {:ok, %{branch: "main", entries: []}} = Git.status(:local, root)
    assert File.read!(Path.join(root, "feature.txt")) == "feature\n"

    parents = "#{main_head} #{feature_head}\n"

    assert {:ok, %{exit_status: 0, stdout: ^parents}} =
             Git.command(:local, root, ["show", "-s", "--format=%P", "HEAD"])
  end

  @tag :tmp_dir
  test "a conflicting merge leaves Git's conflict state available for review", %{tmp_dir: root} do
    git(root, ["init", "-q", "-b", "main"])
    git(root, ["config", "user.name", "Operator"])
    git(root, ["config", "user.email", "operator@example.invalid"])
    File.write!(Path.join(root, "notes.txt"), "original\n")
    git(root, ["add", "--", "notes.txt"])
    git(root, ["commit", "-m", "Initial"])
    git(root, ["switch", "-c", "feature"])
    File.write!(Path.join(root, "notes.txt"), "feature\n")
    git(root, ["commit", "-am", "Feature change"])
    git(root, ["switch", "main"])
    File.write!(Path.join(root, "notes.txt"), "main\n")
    git(root, ["commit", "-am", "Main change"])
    assert {:ok, %{head: main_head} = clean} = Git.status(:local, root)

    assert {:error, %Error{code: :git_failed, detail: detail}} =
             Mutations.execute(:local, root, {:merge, "feature"}, clean)

    assert detail =~ "CONFLICT"

    assert {:ok,
            %{branch: "main", head: ^main_head, entries: [%{kind: :conflict, path: "notes.txt"}]}} =
             Git.status(:local, root)
  end

  @tag :tmp_dir
  test "unborn unstage preserves bytes and commit fails on drift, hook refusal and index lock", %{
    tmp_dir: root
  } do
    git(root, ["init", "-q", "-b", "main"])
    git(root, ["config", "user.name", "Operator"])
    git(root, ["config", "user.email", "operator@example.invalid"])
    File.write!(Path.join(root, "-draft"), "first\n")
    git(root, ["add", "--", "-draft"])
    assert {:ok, %{entries: [entry]} = staged} = Git.status(:local, root)
    assert {:ok, _} = Mutations.execute(:local, root, {:unstage, entry}, staged)
    assert File.read!(Path.join(root, "-draft")) == "first\n"

    assert {:ok, %{entries: [entry]} = unstaged} = Git.status(:local, root)
    lock = Path.join(root, ".git/index.lock")
    File.write!(lock, "")

    assert {:error, %Error{code: :git_failed}} =
             Mutations.execute(:local, root, {:stage, entry}, unstaged)

    assert File.exists?(lock)
    File.rm!(lock)
    assert {:ok, _} = Mutations.execute(:local, root, {:stage, entry}, unstaged)
    assert {:ok, displayed} = Git.status(:local, root)
    File.write!(Path.join(root, "-draft"), "second\n")
    git(root, ["add", "--", "-draft"])

    assert {:error, %Error{code: :conflict}} =
             Mutations.execute(:local, root, {:commit, "Old index"}, displayed)

    hook = Path.join(root, ".git/hooks/pre-commit")
    File.write!(hook, "#!/bin/sh\nprintf 'fixture hook rejected commit\\n' >&2\nexit 1\n")
    File.chmod!(hook, 0o755)
    assert {:ok, staged} = Git.status(:local, root)

    assert {:error, %Error{code: :git_failed, detail: "fixture hook rejected commit"}} =
             Mutations.execute(:local, root, {:commit, "Fixture commit"}, staged)

    assert {:ok, %{state: :unborn, staged: 1}} = Git.status(:local, root)
  end

  @tag :tmp_dir
  test "an upstream challenge fails without entering an interactive credential prompt", %{
    tmp_dir: root
  } do
    git(root, ["init", "-q", "-b", "main"])
    assert {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    assert {:ok, port} = :inet.port(listener)
    git(root, ["remote", "add", "auth-fixture", "http://127.0.0.1:#{port}/repo"])

    server =
      Task.async(fn ->
        with {:ok, socket} <- :gen_tcp.accept(listener, 3_000),
             {:ok, _} <- :gen_tcp.recv(socket, 0, 3_000) do
          :gen_tcp.send(
            socket,
            "HTTP/1.1 401 Unauthorized\r\nWWW-Authenticate: Basic realm=fixture\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
          )

          :gen_tcp.close(socket)
        end

        :gen_tcp.close(listener)
      end)

    assert {:ok, status} = Git.status(:local, root)

    assert {:error, %Error{code: :git_failed, detail: detail}} =
             Mutations.execute(:local, root, {:fetch, "auth-fixture"}, status)

    assert detail =~ "terminal prompts disabled"
    Task.await(server)
  end

  @tag :tmp_dir
  test "commit autostages all changes when nothing is staged and rejects worktree drift", %{
    tmp_dir: root
  } do
    git(root, ["init", "-q", "-b", "main"])
    git(root, ["config", "user.name", "Operator"])
    git(root, ["config", "user.email", "operator@example.invalid"])
    File.write!(Path.join(root, "tracked.txt"), "v1\n")
    git(root, ["add", "--", "tracked.txt"])
    git(root, ["commit", "-m", "Initial"])

    File.write!(Path.join(root, "tracked.txt"), "v2\n")
    File.write!(Path.join(root, "untracked.txt"), "new\n")
    assert {:ok, %{staged: 0, unstaged: 1, untracked: 1} = status} = Git.status(:local, root)

    # Drift detection: if an external tool adds another file before commit, reject as conflict
    File.write!(Path.join(root, "surprise.txt"), "drift\n")

    assert {:error, %Error{code: :conflict}} =
             Mutations.execute(:local, root, {:commit, "Stale snapshot"}, status)

    assert {:ok, %{staged: 0, unstaged: 1, untracked: 2} = refreshed} = Git.status(:local, root)

    assert {:ok, _} =
             Mutations.execute(:local, root, {:commit, "Autostage everything"}, refreshed)

    assert {:ok, %{staged: 0, unstaged: 0, untracked: 0, entries: []}} = Git.status(:local, root)
    assert {:ok, [%{subject: "Autostage everything"} | _]} = Git.history(:local, root, 0)
  end

  @tag :tmp_dir
  test "autostage rejects same-file content edits after the commit preview", %{tmp_dir: root} do
    git(root, ["init", "-q", "-b", "main"])
    git(root, ["config", "user.name", "Operator"])
    git(root, ["config", "user.email", "operator@example.invalid"])
    tracked = Path.join(root, "tracked.txt")
    untracked = Path.join(root, "untracked.bin")
    File.write!(tracked, "v1\n")
    git(root, ["add", "--", "tracked.txt"])
    git(root, ["commit", "-m", "Initial"])

    File.write!(tracked, "v2\n")
    File.write!(untracked, <<0, 255, 1>>)

    for {path, bytes} <- [{tracked, "v3\n"}, {untracked, <<0, 255, 2>>}] do
      assert {:ok, %{staged: 0, unstaged: 1, untracked: 1} = preview} = Git.status(:local, root)
      File.write!(path, bytes)
      assert {:ok, current} = Git.status(:local, root)
      assert current.entries == preview.entries

      assert {:error, %Error{code: :conflict}} =
               Mutations.execute(:local, root, {:commit, "Stale preview"}, preview)

      assert {:ok, %{head: head, staged: 0}} = Git.status(:local, root)
      assert head == preview.head
    end

    assert {:ok, refreshed} = Git.status(:local, root)
    assert {:ok, _} = Mutations.execute(:local, root, {:commit, "Reviewed changes"}, refreshed)
    assert {:ok, %{stdout: "v3\n"}} = git(root, ["show", "HEAD:tracked.txt"])
    assert {:ok, %{stdout: <<0, 255, 2>>}} = git(root, ["show", "HEAD:untracked.bin"])
  end

  defp git(path, args), do: GitWorkflow.git!(:local, path, args)
end
