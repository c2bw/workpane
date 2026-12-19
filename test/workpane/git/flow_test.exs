defmodule Workpane.Git.FlowTest do
  use ExUnit.Case, async: true

  alias Workpane.{Git, GitWorkflow}
  alias Workpane.Backend.Error
  alias Workpane.Git.{Flow, Mutations}

  @moduletag :tmp_dir
  @moduletag skip: is_nil(System.find_executable("git-flow"))

  setup %{tmp_dir: temp} do
    root = Path.join(temp, "workspace")
    File.mkdir!(root)
    git(root, ["init", "-q", "-b", "main"])
    git(root, ["config", "user.name", "Operator"])
    git(root, ["config", "user.email", "operator@example.invalid"])
    git(root, ["commit", "--allow-empty", "-m", "Base"])
    assert {:ok, :unconfigured} = Flow.status(:local, root)
    git(root, ["flow", "init", "-d"])
    assert {:ok, {:ready, edition, _}} = Flow.status(:local, root)
    %{root: root, edition: edition}
  end

  test "starts and finishes features, releases, and hotfixes locally", %{
    root: root,
    tmp_dir: temp
  } do
    upstream = Path.join(temp, "upstream")
    git(temp, ["init", "--bare", upstream])
    git(root, ["remote", "add", "origin", upstream])
    message_file = Path.join(temp, "release-message")
    File.write!(message_file, "Configured release message\n")
    git(root, ["config", "gitflow.release.finish.messagefile", message_file])

    for {topic, name, target} <- [
          {"feature", "playback", "develop"},
          {"release", "1.2.3", "main"},
          {"hotfix", "1.2.4", "main"}
        ] do
      git(root, ["config", "gitflow.#{topic}.finish.push", "true"])
      assert {:ok, _} = flow(root, "start", topic, name)
      branch = "#{topic}/#{name}"
      assert {:ok, %{branch: ^branch}} = Git.status(:local, root)

      file = "#{topic}.txt"
      File.write!(Path.join(root, file), "#{topic}\n")
      assert {:error, %Error{code: :conflict}} = flow(root, "finish", topic, name)
      git(root, ["add", file])
      git(root, ["commit", "-m", "Update #{topic}"])
      if topic == "feature", do: git(root, ["push", "origin", "refs/heads/#{branch}"])
      assert {:ok, _} = flow(root, "finish", topic, name)

      assert output(root, ["show", "#{target}:#{file}"]) == topic
      assert output(root, ["show", "develop:#{file}"]) == topic

      assert output(root, ["for-each-ref", "--format=%(refname)", "refs/heads/#{branch}"]) == ""
    end

    assert output(root, ["for-each-ref", "--format=%(contents:subject)", "refs/tags/1.2.3"]) ==
             "Configured release message"

    assert output(root, ["tag", "--list"]) == "1.2.3\n1.2.4"

    assert output(upstream, ["for-each-ref", "--format=%(refname)"]) ==
             "refs/heads/feature/playback"
  end

  test "finishes an already-tagged fast-forward release with tag creation skipped", %{
    root: root,
    edition: edition
  } do
    assert {:ok, _} = flow(root, "start", "release", "v0.1.8")
    git(root, ["commit", "--allow-empty", "-m", "Prepare release"])

    for branch <- ~w(main develop) do
      git(root, ["switch", branch])
      git(root, ["merge", "--ff-only", "release/v0.1.8"])
    end

    git(root, ["tag", "-a", "v0.1.8", "-m", "Existing release"])
    tag_object = output(root, ["rev-parse", "refs/tags/v0.1.8"])

    if edition == :avh do
      assert {:error, %Error{code: :git_failed, detail: detail}} =
               flow(root, "finish", "release", "v0.1.8")

      assert detail =~ "Tag already exists"
    end

    assert {:ok, _} = flow(root, "finish", "release", "v0.1.8", "skip")
    assert output(root, ["rev-parse", "refs/tags/v0.1.8"]) == tag_object

    assert output(root, ["rev-list", "--all", "--count"]) == "2"
    assert {:ok, %{entries: []}} = Git.status(:local, root)
    assert {:ok, _} = flow(root, "start", "release", "v0.1.9")
    assert {:ok, %{branch: "release/v0.1.9"}} = Git.status(:local, root)
  end

  test "can finish a hotfix without creating a tag and keep the topic branch", %{root: root} do
    assert {:ok, _} = flow(root, "start", "hotfix", "1.2.4")
    git(root, ["commit", "--allow-empty", "-m", "Prepare hotfix"])
    assert {:ok, _} = flow(root, "finish", "hotfix", "1.2.4", "skip", "keep")
    assert output(root, ["tag", "--list"]) == ""
    git(root, ["merge-base", "--is-ancestor", "hotfix/1.2.4", "main"])
    git(root, ["merge-base", "--is-ancestor", "hotfix/1.2.4", "develop"])
  end

  defp flow(root, action, topic, name, tag_mode \\ "default", retention \\ "remove") do
    assert {:ok, status} = Git.status(:local, root)
    options = %{tag: tag_mode, retention: retention}
    Mutations.execute(:local, root, {:git_flow, action, topic, name, options}, status)
  end

  defp output(root, args) do
    assert {:ok, %{exit_status: 0, stdout: stdout}} = Git.command(:local, root, args)
    String.trim(stdout)
  end

  defp git(path, args), do: GitWorkflow.git!(:local, path, args)
end
