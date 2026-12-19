defmodule Workpane.Git.History do
  @moduledoc false

  alias Workpane.Backend.Error
  alias Workpane.Git

  @page_size 25
  @max_offset 10_000
  @format "--format=%H%x00%P%x00%an%x00%aI%x00%s%x00%D"

  def page_size, do: @page_size

  def recent(host, path, offset) when offset in 0..@max_offset do
    with {:ok, commits} <- log(host, path, offset, @page_size, ["HEAD"]) do
      {:ok, Enum.map(commits, &Map.take(&1, [:oid, :author, :date, :subject]))}
    end
  end

  def graph(host, path, offset) when offset in 0..@max_offset do
    revisions = ["--topo-order", "--branches", "--remotes", "--tags", "HEAD"]

    with {:ok, commits} <- log(host, path, offset, @page_size + 1, revisions) do
      {visible, rest} = Enum.split(commits, @page_size)
      {items, lanes} = layout(visible)

      {:ok,
       %{
         items: items,
         lanes: lanes,
         has_older?: rest != [] and offset + @page_size <= @max_offset
       }}
    end
  end

  defp log(host, path, offset, count, revisions) do
    args =
      [
        "log",
        "--no-color",
        "--no-notes",
        "--no-show-signature",
        "--ignore-missing",
        "--decorate=full",
        "--decorate-refs=HEAD",
        "--decorate-refs=refs/heads/*",
        "--decorate-refs=refs/remotes/*",
        "--decorate-refs=refs/tags/*",
        "--max-count=#{count}",
        "--skip=#{offset}",
        "-z",
        @format
      ] ++ revisions ++ ["--"]

    with {:ok, result} <- Git.command(host, path, args, output_limit: 262_144) do
      case result do
        %{exit_status: 0, stdout_truncated?: false, stdout: output} ->
          {:ok, parse(output)}

        %{stdout_truncated?: true} ->
          Error.result(:too_large)

        _ ->
          Error.result(:git_failed)
      end
    end
  end

  defp parse(output) do
    output
    |> :binary.split(<<0>>, [:global])
    |> Enum.chunk_every(6, 6, :discard)
    |> Enum.map(fn [oid, parents, author, date, subject, decorations] ->
      %{
        oid: oid,
        parents: :binary.split(parents, " ", [:global, :trim_all]),
        author: safe_label(author),
        date: date,
        subject: safe_label(subject),
        refs: refs(decorations)
      }
    end)
  end

  defp refs(decorations) do
    decorations
    |> :binary.split(", ", [:global])
    |> Enum.flat_map(fn
      "HEAD -> refs/heads/" <> branch -> [{:head, "HEAD → " <> safe_label(branch)}]
      "HEAD" -> [{:head, "HEAD"}]
      "refs/heads/" <> branch -> [{:local, safe_label(branch)}]
      "refs/remotes/" <> branch -> [{:remote, safe_label(branch)}]
      "tag: refs/tags/" <> tag -> [{:tag, safe_label(tag)}]
      _ -> []
    end)
  end

  defp safe_label(bytes), do: if(String.valid?(bytes), do: bytes, else: "(unsupported encoding)")

  defp layout(commits) do
    visible = MapSet.new(commits, & &1.oid)

    {items, {_, width}} =
      Enum.map_reduce(commits, {[], 0}, fn commit, {lanes, width} ->
        incoming = Enum.find_index(lanes, &(&1 == commit.oid))
        lane = incoming || free_lane(lanes)
        passing = for {oid, index} <- Enum.with_index(lanes), oid && index != lane, do: index
        {parents, older} = Enum.split_with(commit.parents, &MapSet.member?(visible, &1))
        remaining = List.replace_at(lanes, lane, nil)

        # Keep the first visible parent on this lane when it doesn't already have a lane.
        {targets, next_lanes} =
          Enum.map_reduce(parents, remaining, fn parent, active ->
            target = Enum.find_index(active, &(&1 == parent)) || free_lane(active, lane)
            {target, put_lane(active, target, parent)}
          end)

        item =
          Map.merge(commit, %{
            lane: lane,
            incoming?: incoming != nil,
            passing: passing,
            targets: targets,
            continues?: older != []
          })

        {item, {next_lanes, max(width, max(lane + 1, length(next_lanes)))}}
      end)

    {items, width}
  end

  defp free_lane(lanes), do: Enum.find_index(lanes, &is_nil/1) || length(lanes)

  defp free_lane(lanes, preferred) do
    if Enum.at(lanes, preferred) == nil, do: preferred, else: free_lane(lanes)
  end

  defp put_lane(lanes, index, oid) when index == length(lanes), do: lanes ++ [oid]
  defp put_lane(lanes, index, oid), do: List.replace_at(lanes, index, oid)
end
