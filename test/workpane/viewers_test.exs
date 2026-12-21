defmodule Workpane.ViewersTest do
  use ExUnit.Case, async: true

  alias Workpane.{PubSub, Viewers}

  test "activates on first viewer, waits grace period after disconnect, and cancels grace on reconnect" do
    Phoenix.PubSub.subscribe(PubSub, Viewers.topic())
    pid = start_supervised!({Viewers, name: :"viewers_#{System.unique_integer()}", grace_ms: 40})

    refute Viewers.active?(pid)

    viewer1 = spawn(fn -> Process.sleep(:infinity) end)
    assert :ok = Viewers.register(viewer1, pid)
    assert Viewers.active?(pid)
    assert_receive {:viewers_active, true}

    # Registering a second viewer doesn't re-broadcast
    viewer2 = spawn(fn -> Process.sleep(:infinity) end)
    assert :ok = Viewers.register(viewer2, pid)
    refute_receive {:viewers_active, _}, 20

    # Disconnecting one viewer keeps it active
    Process.exit(viewer1, :kill)
    refute_receive {:viewers_active, false}, 60
    assert Viewers.active?(pid)

    # Disconnecting the last viewer starts the grace period
    Process.exit(viewer2, :kill)
    assert Viewers.active?(pid)

    # Reconnecting before grace expires cancels deactivation
    viewer3 = spawn(fn -> Process.sleep(:infinity) end)
    assert :ok = Viewers.register(viewer3, pid)
    refute_receive {:viewers_active, false}, 60
    assert Viewers.active?(pid)

    # Disconnecting and waiting past grace deactivates
    Process.exit(viewer3, :kill)
    assert_receive {:viewers_active, false}, 200
    refute Viewers.active?(pid)
  end

  test "tracks focused workspaces per viewer and broadcasts updates on switch or disconnect" do
    Phoenix.PubSub.subscribe(PubSub, Viewers.topic())

    pid =
      start_supervised!(
        {Viewers, name: :"viewers_focus_#{System.unique_integer()}", grace_ms: 40}
      )

    v1 = spawn(fn -> Process.sleep(:infinity) end)
    v2 = spawn(fn -> Process.sleep(:infinity) end)

    assert :ok = Viewers.focus(10, v1, pid)
    assert_receive {:focused_workspaces, focused}
    assert focused == MapSet.new([10])
    assert Viewers.focused?(10, pid)

    assert :ok = Viewers.focus(20, v2, pid)
    assert_receive {:focused_workspaces, focused}
    assert focused == MapSet.new([10, 20])

    # Disconnecting v1 removes 10 while keeping 20 focused
    Process.exit(v1, :kill)
    assert_receive {:focused_workspaces, focused}, 200
    assert focused == MapSet.new([20])

    Process.exit(v2, :kill)
    assert_receive {:focused_workspaces, focused}, 200
    assert focused == MapSet.new()
  end
end
