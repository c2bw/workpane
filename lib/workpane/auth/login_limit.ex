defmodule Workpane.Auth.LoginLimit do
  @moduledoc false
  use GenServer

  @window_ms 60_000
  @attempts 5

  def start_link(_), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)
  def attempt, do: GenServer.call(__MODULE__, :attempt)

  @impl true
  def init([]), do: {:ok, []}

  @impl true
  def handle_call(:attempt, _from, attempts) do
    now = System.monotonic_time(:millisecond)
    active = Enum.take_while(attempts, &(&1 > now - @window_ms))

    if length(active) < @attempts do
      {:reply, :ok, [now | active]}
    else
      {:reply, {:error, :rate_limited}, active}
    end
  end
end
