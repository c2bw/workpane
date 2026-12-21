defmodule Workpane.Benchmark do
  alias Workpane.{Git, HostPoller}
  alias Workpane.Workspaces.Workspace

  def run do
    root = Path.join(System.tmp_dir!(), "workpane-benchmark-#{System.pid()}")
    File.mkdir!(root)

    try do
      modest = for index <- 1..12, do: fixture(root, "small-#{index}", 250)
      large = fixture(root, "large", 20_000)
      before = :erlang.memory(:total)

      small_times =
        1..4
        |> Enum.flat_map(fn _ ->
          modest
          |> Task.async_stream(&measure/1, max_concurrency: 8, timeout: 15_000)
          |> Enum.map(fn {:ok, elapsed} -> elapsed end)
        end)

      batch_workspaces =
        modest
        |> Enum.with_index(1)
        |> Enum.map(fn {dir, id} ->
          %Workspace{id: id, host_id: 1, root: dir, kind: :git, open: true}
        end)

      batch_times =
        for _ <- 1..6 do
          {elapsed, {:ok, results}} =
            :timer.tc(fn -> HostPoller.run_batch(:local, [root], batch_workspaces) end)

          12 = map_size(results)
          elapsed / 1_000
        end

      large_times = for _ <- 1..8, do: measure(large)
      after_measurement = :erlang.memory(:total)

      report("12 worktrees × 250 tracked files (active individual)", small_times)
      report("12 worktrees × 250 tracked files (1 batched sweep)", batch_times)
      report("1 worktree × 20,000 tracked files (active)", large_times)

      IO.puts(
        "BEAM memory before/after status samples: #{mib(before)} / #{mib(after_measurement)} MiB"
      )
    after
      File.rm_rf!(root)
    end
  end

  defp fixture(base, name, size) do
    root = Path.join(base, name)
    File.mkdir!(root)
    git!(root, ["init", "-q", "-b", "main"])

    for index <- 1..size do
      directory = Path.join(root, "group-#{div(index, 100)}")
      if rem(index, 100) in [0, 1], do: File.mkdir_p!(directory)
      File.write!(Path.join(directory, "fixture-#{index}.txt"), "synthetic fixture #{index}\n")
    end

    git!(root, ["add", "--", "."])

    git!(root, [
      "-c",
      "user.name=Workpane Fixture",
      "-c",
      "user.email=fixture@example.invalid",
      "commit",
      "-qm",
      "Synthetic fixture"
    ])

    File.write!(Path.join(root, "group-0/fixture-1.txt"), "changed fixture\n")
    root
  end

  defp git!(root, args) do
    case System.cmd("git", args, cd: root, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {output, _} -> raise "Fixture Git command failed: #{output}"
    end
  end

  defp measure(path) do
    {elapsed, {:ok, %{unstaged: 1, worktree_tree: oid}}} =
      :timer.tc(fn -> Git.status(:local, path) end)

    true = is_binary(oid)
    elapsed / 1_000
  end

  defp report(label, values) do
    sorted = Enum.sort(values)
    median = percentile(sorted, 0.50)
    p95 = percentile(sorted, 0.95)
    IO.puts("#{label}: #{length(values)} samples; median #{median} ms; p95 #{p95} ms")
  end

  defp percentile(values, rate),
    do: values |> Enum.at(ceil(length(values) * rate) - 1) |> Float.round(1)

  defp mib(bytes), do: Float.round(bytes / 1_048_576, 1)
end

Workpane.Benchmark.run()
