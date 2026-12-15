defmodule Workpane.Backend.LocalTest do
  use ExUnit.Case, async: true

  alias Workpane.Backend.Local

  @tag :tmp_dir
  test "Git uses literal filenames and preserves NUL-delimited output", %{tmp_dir: root} do
    name = "-notes ; [é] 'draft' &.txt"
    assert {:ok, %{exit_status: 0}} = Local.run(:local, root, :git, ["init", "-q"])
    File.write!(Path.join(root, name), "hello")

    assert {:ok, %{stdout: output, stderr: "", exit_status: 0}} =
             Local.run(:local, root, :git, ["status", "--porcelain=v2", "-z", "--", name])

    assert output == "? " <> name <> <<0>>
  end

  @tag :tmp_dir
  test "nonzero exit, stderr and truncation remain distinct", %{tmp_dir: root} do
    assert {:ok, %{exit_status: 0}} = Local.run(:local, root, :git, ["init", "-q"])

    assert {:ok, result} =
             Local.run(:local, root, :git, ["rev-parse", "--verify", "HEAD"], output_limit: 12)

    assert result.exit_status == 128
    assert result.stdout == ""
    assert result.stderr == "fatal: Neede"
    assert result.stderr_truncated?
  end
end
