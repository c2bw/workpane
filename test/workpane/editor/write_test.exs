defmodule Workpane.Editor.WriteTest do
  use ExUnit.Case, async: true

  alias Workpane.Backend.Error
  alias Workpane.Editor.{Text, Write}

  @tag :tmp_dir
  test "guarded replacement preserves exact bytes and mode and refuses stale disk", %{
    tmp_dir: root
  } do
    path = "notes 'draft'.txt"
    absolute = Path.join(root, path)
    bytes = <<239, 187, 191>> <> "first\r\n"
    File.write!(absolute, bytes)
    File.chmod!(absolute, 0o750)
    assert {:ok, %{text: "first\n", eol: :crlf, bom?: true} = format} = Text.decode(bytes)
    assert {:ok, next} = Text.encode("second\n", format)
    assert {:ok, info} = Write.identity(:local, absolute)
    hash = :crypto.hash(:sha256, bytes)
    identity = Write.identity_hash(info)
    File.write!(absolute, "external\n")

    assert {:error, %Error{code: :conflict}} =
             Write.replace(:local, root, path, hash, identity, next)

    assert File.read!(absolute) == "external\n"

    assert {:ok, _} =
             Write.replace(
               :local,
               root,
               path,
               :crypto.hash(:sha256, "external\n"),
               identity,
               next
             )

    assert File.read!(absolute) == <<239, 187, 191>> <> "second\r\n"
    assert Bitwise.band(File.stat!(absolute).mode, 0o777) == 0o750
    assert File.ls!(root) == [path]

    assert {:error, %Error{code: :unsupported, detail: :mixed_line_endings}} =
             Text.decode("mixed\r\nline\n")

    assert {:error, %Error{code: :unsupported, detail: :mixed_line_endings}} =
             Text.decode("bare\rcarriage")

    assert {:ok, %{text: "a\nb\n", eol: :lf, bom?: false}} = Text.decode("a\nb\n")
    assert {:ok, %{text: "a\nb\n", eol: :crlf, bom?: false}} = Text.decode("a\r\nb\r\n")
  end

  @tag :tmp_dir
  test "creation is exclusive and readonly, hard-linked and deleted targets fail safely", %{
    tmp_dir: root
  } do
    assert {:ok, :created} = Write.create(:local, root, "folder", :directory)
    assert {:ok, :created} = Write.create(:local, root, "folder/new", :file)
    assert {:error, %Error{code: :conflict}} = Write.create(:local, root, "folder/new", :file)

    path = Path.join(root, "folder/new")
    File.chmod!(path, 0o444)
    assert {:ok, info} = Write.identity(:local, path)
    hash = :crypto.hash(:sha256, "")

    assert {:error, %Error{code: :permission_denied}} =
             Write.replace(
               :local,
               root,
               "folder/new",
               hash,
               Write.identity_hash(info),
               "replacement"
             )

    File.chmod!(path, 0o644)
    File.ln!(path, Path.join(root, "alias"))
    assert {:ok, info} = Write.identity(:local, path)

    assert {:error, %Error{code: :unsupported}} =
             Write.replace(
               :local,
               root,
               "folder/new",
               hash,
               Write.identity_hash(info),
               "replacement"
             )

    File.rm!(path)

    assert {:error, %Error{code: :conflict}} =
             Write.replace(
               :local,
               root,
               "folder/new",
               hash,
               Write.identity_hash(info),
               "replacement"
             )
  end

  @tag :tmp_dir
  test "delete removes regular files within root and rejects directories, symlinks and traversal",
       %{tmp_dir: root} do
    assert {:ok, :created} = Write.create(:local, root, "folder", :directory)
    assert {:ok, :created} = Write.create(:local, root, "folder/remove.txt", :file)
    File.ln_s!(Path.join(root, "folder/remove.txt"), Path.join(root, "link.txt"))

    assert {:error, %Error{code: :unsupported}} = Write.delete(:local, root, "folder")
    assert {:error, %Error{code: :outside_root}} = Write.delete(:local, root, "link.txt")
    assert {:error, %Error{code: :outside_root}} = Write.delete(:local, root, "../escape.txt")
    assert {:error, %Error{code: :outside_root}} = Write.delete(:local, root, ".git/config")
    assert {:error, %Error{code: :not_found}} = Write.delete(:local, root, "missing.txt")

    assert {:ok, :deleted} = Write.delete(:local, root, "folder/remove.txt")
    refute File.exists?(Path.join(root, "folder/remove.txt"))
  end
end
