defmodule WorkpaneWeb.Telemetry do
  use Supervisor
  require Logger

  @slow_operation_ms 2_000

  def start_link(arg) do
    Supervisor.start_link(__MODULE__, arg, name: __MODULE__)
  end

  @impl true
  def init(_arg) do
    attach_backend_logger()
    Supervisor.init([], strategy: :one_for_one)
  end

  defp attach_backend_logger do
    :telemetry.detach("workpane-backend-slow-ops")

    :telemetry.attach(
      "workpane-backend-slow-ops",
      [:workpane, :backend, :operation],
      &__MODULE__.handle_backend_operation/4,
      nil
    )
  end

  @doc false
  def handle_backend_operation(_event, %{duration_ms: duration_ms}, meta, _config) do
    if duration_ms >= @slow_operation_ms or meta.outcome in [:busy, :timeout] do
      Logger.warning(
        "Slow or contended backend operation backend=#{meta.backend} outcome=#{meta.outcome} duration_ms=#{duration_ms}"
      )
    end
  end
end
