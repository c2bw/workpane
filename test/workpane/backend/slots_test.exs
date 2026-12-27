defmodule Workpane.Backend.SlotsTest do
  use ExUnit.Case, async: true

  alias Workpane.Backend.{Error, Slots}

  setup do
    name = :"slots_#{System.unique_integer([:positive])}"

    pid =
      start_supervised!(
        {Slots, name: name, maximum: 6, local_per_host: 4, ssh_per_host: 4, reserved_high: 2}
      )

    {:ok, server: name, pid: pid}
  end

  test "queues bursts instead of failing immediately with :busy", %{server: server} do
    tasks =
      for i <- 1..12 do
        Task.async(fn ->
          Slots.run(:local, [server: server, queue_timeout: 2_000], fn _, _, _ ->
            Process.sleep(25)
            {:ok, i}
          end)
        end)
      end

    results = Enum.map(tasks, &Task.await(&1, 5_000))
    assert results == Enum.map(1..12, &{:ok, &1})
  end

  test "reserves headroom for high-priority callers and wakes high before low", %{server: server} do
    parent = self()

    # Low priority may hold at most (4 - 2) = 2 slots on :local
    low_holders =
      for i <- 1..2 do
        Task.async(fn ->
          Slots.run(:local, [server: server, priority: :low, queue_timeout: 2_000], fn _, _, _ ->
            send(parent, {:low_started, i, self()})

            receive do
              :release -> {:ok, {:low, i}}
            after
              3_000 -> flunk("low holder timed out")
            end
          end)
        end)
      end

    pids =
      for _ <- 1..2 do
        assert_receive {:low_started, _i, pid}, 1_000
        pid
      end

    # A 3rd low-priority request must queue (immediate queue_timeout: 0 returns :busy)
    assert {:error, %Error{code: :busy}} =
             Slots.run(:local, [server: server, priority: :low, queue_timeout: 0], fn _, _, _ ->
               {:ok, :unexpected}
             end)

    # Interactive high-priority work still succeeds immediately using reserved headroom
    assert {:ok, :interactive} =
             Slots.run(:local, [server: server, priority: :high, queue_timeout: 0], fn _, _, _ ->
               {:ok, :interactive}
             end)

    # Enqueue one low waiter and one high waiter while all 4 slots are temporarily saturated
    high_holders =
      for i <- 1..2 do
        Task.async(fn ->
          Slots.run(:local, [server: server, priority: :high, queue_timeout: 2_000], fn _, _, _ ->
            send(parent, {:high_started, i, self()})

            receive do
              :release -> {:ok, {:high, i}}
            after
              3_000 -> flunk("high holder timed out")
            end
          end)
        end)
      end

    high_pids =
      for _ <- 1..2 do
        assert_receive {:high_started, _i, pid}, 1_000
        pid
      end

    low_waiter =
      Task.async(fn ->
        Slots.run(:local, [server: server, priority: :low, queue_timeout: 2_000], fn _, _, _ ->
          send(parent, {:ran, :low})
          {:ok, :low_after}
        end)
      end)

    Process.sleep(20)

    high_waiter =
      Task.async(fn ->
        Slots.run(:local, [server: server, priority: :high, queue_timeout: 2_000], fn _, _, _ ->
          send(parent, {:ran, :high})
          {:ok, :high_after}
        end)
      end)

    Process.sleep(20)

    # One free slot goes to high_waiter while low_waiter stays queued behind the headroom
    [first_holder | other_holders] = high_pids ++ pids
    send(first_holder, :release)
    assert_receive {:ran, :high}, 1_000
    refute_receive {:ran, :low}, 50

    Enum.each(other_holders, &send(&1, :release))
    assert_receive {:ran, :low}, 1_000

    Enum.each(low_holders ++ high_holders, &Task.await(&1, 3_000))
    assert {:ok, :high_after} = Task.await(high_waiter, 3_000)
    assert {:ok, :low_after} = Task.await(low_waiter, 3_000)
  end

  test "returns :busy when queue_timeout expires and does not block other hosts", %{
    server: server
  } do
    parent = self()
    ssh_a = {"host-a.example", 22}
    ssh_b = {"host-b.example", 22}

    holders =
      for _ <- 1..4 do
        Task.async(fn ->
          Slots.run(ssh_a, [server: server, priority: :high], fn _, _, _ ->
            send(parent, {:held, self()})

            receive do
              :release -> {:ok, :done}
            after
              3_000 -> flunk("holder timed out")
            end
          end)
        end)
      end

    pids =
      for _ <- 1..4 do
        assert_receive {:held, pid}, 1_000
        pid
      end

    # Different host still acquires immediately
    assert {:ok, :other_host} =
             Slots.run(ssh_b, [server: server, queue_timeout: 0], fn _, _, _ ->
               {:ok, :other_host}
             end)

    # Saturated host returns :busy after queue_timeout
    assert {:error, %Error{code: :busy}} =
             Slots.run(ssh_a, [server: server, queue_timeout: 40], fn _, _, _ ->
               {:ok, :unexpected}
             end)

    Enum.each(pids, &send(&1, :release))
    Enum.each(holders, &Task.await(&1, 3_000))
  end
end
