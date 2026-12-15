defmodule Workpane.GitWorkflow do
  import ExUnit.Assertions

  alias Workpane.Backend.{Slots, SSH}
  alias Workpane.Git
  alias Workpane.Git.Mutations

  def exercise(host, root, origin, peer) do
    path = "notes.txt"

    write(host, Path.join(root, path), "edit from the fixture\n")
    assert {:ok, status} = Git.status(host, root)
    entry = Enum.find(status.entries, &(&1.path == path))
    assert {:ok, _} = Mutations.execute(host, root, {:stage, entry}, status)
    assert {:ok, staged} = Git.status(host, root)
    assert staged.staged == 1
    entry = Enum.find(staged.entries, &(&1.path == path))
    assert {:ok, _} = Mutations.execute(host, root, {:unstage, entry}, staged)
    assert {:ok, unstaged} = Git.status(host, root)
    entry = Enum.find(unstaged.entries, &(&1.path == path))
    assert entry.worktree == "M"
    assert {:ok, _} = Mutations.execute(host, root, {:stage, entry}, unstaged)
    assert {:ok, staged} = Git.status(host, root)
    assert {:ok, _} = Mutations.execute(host, root, {:commit, "Commit selected index"}, staged)

    assert {:ok, clean} = Git.status(host, root)
    assert clean.staged == 0
    assert {:ok, _} = Mutations.execute(host, root, {:push, "origin", "main"}, clean)
    git!(host, root, ["clone", "--branch", "main", "--", origin, peer])
    write(host, Path.join(peer, path), "peer update\n")
    git!(host, peer, ["add", "--", path])

    git!(host, peer, [
      "-c",
      "user.name=Peer",
      "-c",
      "user.email=peer@example.invalid",
      "commit",
      "-m",
      "Peer update"
    ])

    git!(host, peer, ["push", "origin", "main"])
    assert {:ok, _} = Mutations.execute(host, root, {:fetch, "origin"}, clean)
    assert {:ok, _} = Mutations.execute(host, root, {:pull, "origin", "main"}, clean)
    assert {:ok, "peer update\n"} = Workpane.Files.read_file(host, root, path)
  end

  def git!(host, root, args) do
    assert {:ok, %{exit_status: 0}} = Git.command(host, root, args)
  end

  defp write(:local, path, text), do: File.write!(path, text)

  defp write(%SSH{} = host, path, text) do
    assert {:ok, :written} =
             SSH.with_sftp(host, [mutation: true], fn channel, deadline, _ ->
               assert :ok =
                        :ssh_sftp.write_file(
                          channel,
                          String.to_charlist(path),
                          text,
                          Slots.remaining(deadline)
                        )

               {:ok, :written}
             end)
  end
end
