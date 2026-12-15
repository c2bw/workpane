defmodule WorkpaneWeb.AdminAuth do
  @moduledoc false
  import Plug.Conn
  import Phoenix.Controller
  alias Workpane.Auth

  def require_admin(conn, _) do
    if Auth.touch(get_session(conn, :admin_token)) do
      configure_session(conn, renew: true)
    else
      conn |> redirect(to: "/login") |> halt()
    end
  end

  def on_mount(:require_admin, _params, session, socket) do
    token = session["admin_token"]

    expires_at =
      if Phoenix.LiveView.connected?(socket),
        do: Auth.touch(token),
        else: Auth.expires_at(token)

    if expires_at do
      socket =
        socket
        |> Phoenix.LiveView.attach_hook(:admin_session, :handle_event, fn
          _, _, socket ->
            if Auth.valid?(token),
              do: {:cont, socket},
              else: {:halt, Phoenix.LiveView.redirect(socket, to: "/login")}
        end)
        |> schedule_expiry(token, expires_at)

      {:cont, socket}
    else
      {:halt, Phoenix.LiveView.redirect(socket, to: "/login")}
    end
  end

  defp schedule_expiry(socket, token, expiry) do
    if Phoenix.LiveView.connected?(socket) do
      arm_expiry_timer(expiry)

      Phoenix.LiveView.attach_hook(socket, :expire_admin_session, :handle_info, fn
        :admin_session_expired, socket ->
          case Auth.expires_at(token) do
            nil ->
              {:halt, Phoenix.LiveView.redirect(socket, to: "/login")}

            new_expiry ->
              arm_expiry_timer(new_expiry)
              {:halt, socket}
          end

        _, socket ->
          {:cont, socket}
      end)
    else
      socket
    end
  end

  defp arm_expiry_timer(expiry) do
    delay = max(0, DateTime.diff(expiry, DateTime.utc_now(), :millisecond))
    Process.send_after(self(), :admin_session_expired, delay)
  end
end
