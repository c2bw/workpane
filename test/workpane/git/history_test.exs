defmodule Workpane.Git.HistoryTest do
  use ExUnit.Case, async: true

  alias Workpane.{Git, GitWorkflow}
  alias Workpane.Git.{Diff, History}

  setup %{tmp_dir: root} do
    git(root, ["init", "-q", "-b", "main"])
    git(root, ["config", "user.name", "Operator"])
    git(root, ["config", "user.email", "operator@example.invalid"])
    :ok
  end

  @tag :tmp_dir
  test "graph shows refs and routes a merge to both parent lanes", %{tmp_dir: root} do
    git(root, ["commit", "--allow-empty", "-m", "Base"])
    git(root, ["switch", "-c", "feature"])
    File.write!(Path.join(root, "feature.txt"), "feature change\n")
    git(root, ["add", "feature.txt"])
    git(root, ["commit", "-m", "Feature tip"])
    git(root, ["tag", "release,1"])
    git(root, ["update-ref", "refs/remotes/origin/feature", "HEAD"])
    git(root, ["switch", "main"])
    git(root, ["commit", "--allow-empty", "-m", "Main tip"])
    git(root, ["merge", "--no-edit", "feature"])
    git(root, ["branch", "side", "HEAD~2"])
    git(root, ["switch", "side"])
    git(root, ["commit", "--allow-empty", "-m", "Unmerged tip"])
    git(root, ["switch", "main"])

    assert {:ok, %{items: items, lanes: lanes, has_older?: false}} =
             History.graph(:local, root, 0)

    graph = Map.new(items, &{&1.subject, &1})
    merge = Enum.find(items, &({:head, "HEAD → main"} in &1.refs))
    main = graph["Main tip"]
    feature = graph["Feature tip"]
    base = graph["Base"]

    assert {:local, "side"} in graph["Unmerged tip"].refs
    assert {:local, "feature"} in feature.refs
    assert {:remote, "origin/feature"} in feature.refs
    assert {:tag, "release,1"} in feature.refs
    assert merge.parents == [main.oid, feature.oid]
    assert merge.targets == [main.lane, feature.lane]
    assert lanes >= 2
    assert main.lane != feature.lane
    assert main.incoming? and feature.incoming?
    assert [base.lane] == main.targets
    assert [base.lane] == feature.targets

    assert {:ok, %{state: :text, additions: 1, deletions: 0}} =
             Diff.commit(:local, root, merge.oid)

    assert {:ok, recent} = Git.history(:local, root)
    refute Enum.any?(recent, &(&1.subject == "Unmerged tip"))
  end

  @tag :tmp_dir
  test "graph handles an unborn HEAD and marks parents beyond the page", %{tmp_dir: root} do
    assert {:ok, %{items: [], lanes: 0, has_older?: false}} = History.graph(:local, root, 0)

    for index <- 1..History.page_size() do
      git(root, ["commit", "--allow-empty", "-m", "Commit #{index}"])
    end

    assert {:ok, %{has_older?: false}} = History.graph(:local, root, 0)
    git(root, ["commit", "--allow-empty", "-m", "Latest"])
    git(root, ["switch", "--detach"])

    assert {:ok, %{items: items, lanes: 1, has_older?: true}} = History.graph(:local, root, 0)
    assert length(items) == History.page_size()
    assert %{refs: refs, subject: "Latest"} = hd(items)
    assert {:head, "HEAD"} in refs
    assert %{subject: "Commit 2", targets: [], continues?: true} = List.last(items)

    assert {:ok, %{items: [%{subject: "Commit 1", continues?: false}], has_older?: false}} =
             History.graph(:local, root, History.page_size())
  end

  defp git(path, args), do: GitWorkflow.git!(:local, path, args)
end
