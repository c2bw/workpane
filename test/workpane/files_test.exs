defmodule Workpane.FilesTest do
  use ExUnit.Case, async: true

  alias Workpane.Files

  @moduletag :tmp_dir

  unless System.find_executable("rg"), do: @moduletag(skip: "requires ripgrep")

  test "text search returns every match in a file below the display limit", %{tmp_dir: root} do
    write_matches(root, "many.txt", 41)

    assert {:ok, %{hits: hits, truncated?: false}} = Files.search_text(:local, root, "needle")
    assert Enum.map(hits, & &1.line) == Enum.to_list(1..41)
  end

  test "text search flags truncation only when one file exceeds the display limit", %{
    tmp_dir: root
  } do
    write_matches(root, "many.txt", 1_000)
    assert {:ok, %{hits: hits, truncated?: false}} = Files.search_text(:local, root, "needle")
    assert length(hits) == 1_000

    write_matches(root, "many.txt", 1_001)
    assert {:ok, %{hits: hits, truncated?: true}} = Files.search_text(:local, root, "needle")
    assert length(hits) == 1_000
  end

  defp write_matches(root, name, count),
    do: File.write!(Path.join(root, name), String.duplicate("needle\n", count))
end
