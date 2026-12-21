defmodule WorkpaneWeb.SessionController do
  use WorkpaneWeb, :controller

  alias Workpane.Auth

  def new(conn, _) do
    if Auth.touch(get_session(conn, :admin_token)),
      do: conn |> configure_session(renew: true) |> redirect(to: ~p"/"),
      else: render(conn, :new, error: nil)
  end

  def create(conn, params) do
    case Auth.authenticate(params["password"], client_key(conn)) do
      {:ok, token} ->
        Auth.revoke(get_session(conn, :admin_token))
        Plug.CSRFProtection.delete_csrf_token()

        conn
        |> configure_session(renew: true)
        |> clear_session()
        |> put_session(:admin_token, token)
        |> put_session(:live_socket_id, Auth.socket_id(token))
        |> redirect(to: ~p"/")

      {:error, :invalid_credentials} ->
        conn |> put_status(:unauthorized) |> render(:new, error: "Incorrect password.")

      {:error, :rate_limited} ->
        conn
        |> put_status(:too_many_requests)
        |> render(:new, error: "Too many sign-in attempts. Try again in a minute.")
    end
  end

  def delete(conn, _) do
    Auth.revoke(get_session(conn, :admin_token))
    Plug.CSRFProtection.delete_csrf_token()
    conn |> configure_session(drop: true) |> redirect(to: ~p"/login")
  end

  defp client_key(%{remote_ip: ip}) when is_tuple(ip), do: ip |> :inet.ntoa() |> to_string()
  defp client_key(_), do: :global
end
