defmodule WorkpaneWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :workpane

  socket "/live", WorkpaneWeb.AdminSocket,
    websocket: [
      check_origin: {WorkpaneWeb.BrowserSecurity, :trusted_origin?, []},
      connect_info: [:uri, session: {__MODULE__, :session_options, []}],
      max_frame_size: 4_194_304
    ],
    longpoll: false

  plug WorkpaneWeb.BrowserSecurity

  plug Plug.Static,
    at: "/",
    from: :workpane,
    gzip: true,
    only: WorkpaneWeb.static_paths()

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint], log: false

  plug Plug.Parsers,
    parsers: [:urlencoded],
    length: 16_384

  plug Plug.Head
  plug :load_session
  plug WorkpaneWeb.Router

  def session_options do
    [
      store: :cookie,
      key: "_workpane_session",
      signing_salt: "admin-session-v1",
      same_site: "Strict",
      secure: Keyword.fetch!(config(:url), :scheme) == "https",
      http_only: true,
      max_age: Workpane.Auth.session_age()
    ]
  end

  defp load_session(conn, _), do: Plug.Session.call(conn, Plug.Session.init(session_options()))
end
