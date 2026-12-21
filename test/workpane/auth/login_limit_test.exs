defmodule Workpane.Auth.LoginLimitTest do
  use ExUnit.Case, async: true

  alias Workpane.Auth.LoginLimit

  test "isolates rate limits per key, resets on success, and bounds bucket count" do
    name = :"login_limit_#{System.unique_integer([:positive])}"
    start_supervised!({LoginLimit, name: name, window_ms: 5_000, attempts: 2, max_keys: 3})

    assert :ok = LoginLimit.check("1.1.1.1", name)
    assert :ok = LoginLimit.record_failure("1.1.1.1", name)
    assert :ok = LoginLimit.check("1.1.1.1", name)
    assert :ok = LoginLimit.record_failure("1.1.1.1", name)
    assert {:error, :rate_limited} = LoginLimit.check("1.1.1.1", name)

    # Other key remains unaffected
    assert :ok = LoginLimit.check("2.2.2.2", name)

    # Reset clears failures for the key
    assert :ok = LoginLimit.reset("1.1.1.1", name)
    assert :ok = LoginLimit.check("1.1.1.1", name)

    # Bounded bucket eviction keeps map size <= max_keys
    for i <- 1..5 do
      assert :ok = LoginLimit.record_failure("10.0.0.#{i}", name)
    end

    assert map_size(:sys.get_state(name).buckets) <= 3
  end
end
