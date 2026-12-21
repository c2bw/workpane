defmodule Workpane.Auth.LoginLimit do
  @moduledoc false
  use GenServer

  @window_ms 60_000
  @attempts 5
  @max_keys 1_024

  def start_link(opts \\ []) do
    name = Keyword.get(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  def check(key \\ :global, server \\ __MODULE__), do: GenServer.call(server, {:check, key})

  def record_failure(key \\ :global, server \\ __MODULE__),
    do: GenServer.call(server, {:record_failure, key})

  def reset(key \\ :global, server \\ __MODULE__), do: GenServer.call(server, {:reset, key})
  def clear(server \\ __MODULE__), do: GenServer.call(server, :clear)

  @impl true
  def init(opts) do
    opts = if is_list(opts), do: opts, else: []

    {:ok,
     %{
       buckets: %{},
       window_ms: Keyword.get(opts, :window_ms, @window_ms),
       attempts: Keyword.get(opts, :attempts, @attempts),
       max_keys: Keyword.get(opts, :max_keys, @max_keys)
     }}
  end

  @impl true
  def handle_call({:check, key}, _from, state) do
    now = now_ms()
    active = prune_bucket(Map.get(state.buckets, key, []), now, state.window_ms)
    buckets = put_or_drop(state.buckets, key, active)

    if length(active) < state.attempts do
      {:reply, :ok, %{state | buckets: buckets}}
    else
      {:reply, {:error, :rate_limited}, %{state | buckets: buckets}}
    end
  end

  def handle_call({:record_failure, key}, _from, state) do
    now = now_ms()
    buckets = maybe_prune_all(state.buckets, key, now, state.window_ms, state.max_keys)
    active = prune_bucket(Map.get(buckets, key, []), now, state.window_ms)
    {:reply, :ok, %{state | buckets: Map.put(buckets, key, [now | active])}}
  end

  def handle_call({:reset, key}, _from, state) do
    {:reply, :ok, %{state | buckets: Map.delete(state.buckets, key)}}
  end

  def handle_call(:clear, _from, state) do
    {:reply, :ok, %{state | buckets: %{}}}
  end

  defp prune_bucket(attempts, now, window_ms) do
    Enum.take_while(attempts, &(&1 > now - window_ms))
  end

  defp put_or_drop(buckets, key, []), do: Map.delete(buckets, key)
  defp put_or_drop(buckets, key, active), do: Map.put(buckets, key, active)

  defp maybe_prune_all(buckets, key, now, window_ms, max_keys) do
    if Map.has_key?(buckets, key) or map_size(buckets) < max_keys do
      buckets
    else
      pruned =
        for {k, attempts} <- buckets,
            active = prune_bucket(attempts, now, window_ms),
            active != [],
            into: %{},
            do: {k, active}

      if map_size(pruned) >= max_keys do
        {oldest_key, _} = Enum.min_by(pruned, fn {_, [latest | _]} -> latest end)
        Map.delete(pruned, oldest_key)
      else
        pruned
      end
    end
  end

  defp now_ms, do: System.monotonic_time(:millisecond)
end
