defmodule Workpane.Backend.PathScopeTest do
  use ExUnit.Case, async: true

  alias Workpane.Files
  alias Workpane.Backend.Error

  @tag :tmp_dir
  test "rejects traversal, Git metadata aliases, sibling-root symlinks and special files", %{
    tmp_dir: temp
  } do
    root = Path.join(temp, "project")
    neighbor = Path.join(temp, "project-neighbor")
    File.mkdir!(root)
    File.mkdir!(neighbor)
    File.mkdir!(Path.join(root, ".git"))
    File.write!(Path.join(root, ".git/secret"), "secret")
    File.write!(Path.join(neighbor, "outside"), "outside")
    File.write!(Path.join(root, "regular"), "expected")
    File.ln_s!(Path.join(neighbor, "outside"), Path.join(root, "outside-link"))
    File.ln_s!(Path.join(root, ".git"), Path.join(root, "metadata"))
    assert {_, 0} = System.cmd("mkfifo", [Path.join(root, "pipe")])

    for path <- [
          "/etc/passwd",
          "../project-neighbor/outside",
          "metadata/secret",
          ".git/secret",
          "outside-link"
        ] do
      assert {:error, %Error{code: :outside_root}} = Files.read_file(:local, root, path)
    end

    assert {:error, %Error{code: :invalid_input}} = Files.read_file(:local, root, <<255>>)
    assert {:error, %Error{code: :unsupported}} = Files.read_file(:local, root, "pipe")
    assert {:error, %Error{code: :too_large}} = Files.read_file(:local, root, "regular", 3)
    assert {:ok, "expected"} = Files.read_file(:local, root, "regular")
    assert {:ok, listing} = Files.list_dir(:local, root)
    assert %{name: "outside-link", type: :symlink} in listing.entries
    refute Enum.any?(listing.entries, &(&1.name == ".git"))
  end
end
