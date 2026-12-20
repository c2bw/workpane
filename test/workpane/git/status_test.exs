defmodule Workpane.Git.StatusTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Workpane.Git
  alias Workpane.Git.{Diff, Status}
  alias Workpane.Backend.Error

  test "parses rename records, conflict records and raw filenames without changing their bytes" do
    oid = String.duplicate("a", 40)
    path = "new 'name' é"
    original = "old\nname"
    invalid = <<255, 46, 109, 100>>

    fixture =
      [
        "# branch.oid #{oid}",
        "# branch.head main",
        "# branch.upstream origin/main",
        "# branch.ab +12 -3",
        "2 RM N... 100644 100755 100755 #{oid} #{oid} R95 #{path}",
        original,
        "u UU N... 100644 100644 100644 100644 #{oid} #{oid} #{oid} conflict",
        "? " <> invalid
      ]
      |> Enum.join(<<0>>)
      |> Kernel.<>(<<0>>)

    assert {:ok, status} = Status.parse(fixture)
    assert %{branch: "main", upstream: "origin/main", ahead: 12, behind: 3} = status
    assert %{staged: 1, unstaged: 1, untracked: 1, conflicted: 1} = status
    assert [rename, conflict, unknown] = status.entries
    assert %{kind: :rename, path: ^path, original_path: ^original, supported?: true} = rename
    assert %{kind: :conflict, path: "conflict"} = conflict
    assert %{path: ^invalid, supported?: false} = unknown
    assert {:error, %Error{code: :git_failed}} = Status.parse(fixture <> "unfinished")
  end

  @tag :tmp_dir
  test "native Git covers unborn and detached heads, staged deletion, binary files and linked worktrees",
       %{tmp_dir: temp} do
    root = Path.join(temp, "repository")
    File.mkdir!(root)
    git!(root, ["init", "-b", "main", "-q"])
    assert {:ok, %{state: :unborn, branch: "main"}} = Git.status(:local, root)

    File.write!(Path.join(root, "-space file"), "baseline\n")
    git!(root, ["add", "--", "-space file"])

    git!(root, [
      "-c",
      "user.name=Workpane Test",
      "-c",
      "user.email=fixture@example.invalid",
      "commit",
      "-qm",
      "Initial fixture"
    ])

    assert {:ok, [commit]} = Git.history(:local, root)
    assert commit.subject == "Initial fixture"
    assert {:ok, %{state: :text, additions: 1}} = Diff.commit(:local, root, commit.oid)

    linked = Path.join(temp, "linked")
    git!(root, ["worktree", "add", "--detach", linked])
    assert {:ok, %{state: :detached, head: head}} = Git.status(:local, linked)
    assert head == commit.oid

    assert {:ok, %{root: ^linked, git_dir: directory, git_common_dir: common}} =
             Git.discover(:local, linked, %{git: "git"})

    assert directory != common

    File.write!(Path.join(linked, "-space file"), "second\n")
    assert {:ok, %{entries: [change]}} = Git.status(:local, linked)

    assert {:ok, %{additions: 1, deletions: 1} = diff} =
             Diff.file(:local, linked, change, :unstaged)

    assert Enum.any?(diff.lines, &(&1.text == "second" and &1.after == 1))

    File.write!(Path.join(linked, "binary"), <<0, 255, 13>>)
    assert {:ok, status} = Git.status(:local, linked)
    binary = Enum.find(status.entries, &(&1.path == "binary"))
    assert {:ok, %{state: :binary}} = Diff.file(:local, linked, binary, :untracked)

    git!(linked, ["rm", "-f", "--", "-space file"])
    assert {:ok, status} = Git.status(:local, linked)
    deletion = Enum.find(status.entries, &(&1.path == "-space file"))
    assert {:ok, %{additions: 0, deletions: 1}} = Diff.file(:local, linked, deletion, :staged)
  end

  test "upstream_counts renders separate ahead and behind indicators only when upstream is set" do
    html =
      render_component(&WorkpaneWeb.SourceControl.upstream_counts/1,
        git: %{upstream: "origin/main", ahead: 2, behind: 0},
        class: "ws-upstream"
      )

    assert html =~ ~s(class="upstream-counts ws-upstream")
    assert html =~ ~s(class="upstream-ahead")
    assert html =~ "↑2"
    assert html =~ ~s(class="upstream-behind is-zero")
    assert html =~ "↓0"

    assert render_component(&WorkpaneWeb.SourceControl.upstream_counts/1,
             git: %{upstream: nil, ahead: 0, behind: 0}
           ) == ""
  end

  defp git!(root, args) do
    {output, status} = System.cmd("git", args, cd: root, stderr_to_stdout: true)
    assert status == 0, output
    output
  end
end
