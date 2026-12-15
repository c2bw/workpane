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
end
