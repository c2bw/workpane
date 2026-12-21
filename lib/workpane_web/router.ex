defmodule WorkpaneWeb.Router do
  use WorkpaneWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {WorkpaneWeb.Layouts, :root}
    plug :put_secure_browser_headers
    plug :protect_from_forgery
    plug :browser_origin
    plug :browser_headers
  end

  pipeline :admin do
    plug :require_admin
  end

  scope "/", WorkpaneWeb do
    get "/healthz", HealthController, :show, log: false

    pipe_through :browser
    get "/login", SessionController, :new
    post "/login", SessionController, :create, log: false
  end

  scope "/", WorkpaneWeb do
    pipe_through [:browser, :admin]
    post "/logout", SessionController, :delete

    live_session :admin, on_mount: {WorkpaneWeb.AdminAuth, :require_admin} do
      live "/", WorkspaceLive
      live "/workspaces/:id", WorkspaceLive
      live "/hosts", HostsLive
    end
  end

  defp browser_origin(conn, opts), do: WorkpaneWeb.BrowserSecurity.check_form_origin(conn, opts)
  defp browser_headers(conn, opts), do: WorkpaneWeb.BrowserSecurity.secure_headers(conn, opts)
  defp require_admin(conn, opts), do: WorkpaneWeb.AdminAuth.require_admin(conn, opts)
end
