defmodule WorkpaneWeb.HealthController do
  use WorkpaneWeb, :controller

  def show(conn, _) do
    case Workpane.Repo.query("SELECT 1 FROM admin_sessions LIMIT 1", [],
           timeout: 1_000,
           log: false
         ) do
      {:ok, _} -> json(conn, %{status: "ready"})
      {:error, _} -> conn |> put_status(:service_unavailable) |> json(%{status: "unavailable"})
    end
  end
end
