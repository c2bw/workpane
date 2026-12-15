defmodule WorkpaneWeb.BrowserSecurity do
  @moduledoc false
  import Plug.Conn
  alias WorkpaneWeb.Endpoint

  def init(opts), do: opts

  def call(conn, _) do
    if trusted_host?(conn.host) do
      conn
    else
      conn |> send_resp(400, "Invalid request host") |> halt()
    end
  end

  def trusted_host?(host) when is_binary(host),
    do: String.downcase(host) == Keyword.fetch!(Endpoint.config(:url), :host)

  def trusted_host?(_), do: false

  def trusted_origin?(%URI{} = origin) do
    expected = URI.parse(Endpoint.url())

    origin.host == expected.host and origin.scheme == expected.scheme and
      origin.port == expected.port and origin.userinfo == nil and
      origin.path in [nil, ""] and origin.query == nil and origin.fragment == nil
  end

  def check_form_origin(conn, _) do
    case get_req_header(conn, "origin") do
      [] -> conn
      [origin] -> if trusted_origin?(URI.parse(origin)), do: conn, else: reject_origin(conn)
      _ -> reject_origin(conn)
    end
  end

  defp reject_origin(conn), do: conn |> send_resp(403, "Invalid request origin") |> halt()

  def secure_headers(conn, _) do
    nonce = Base.encode64(:crypto.strong_rand_bytes(18))
    websocket = String.replace_prefix(Endpoint.url(), "http", "ws")

    conn
    |> assign(:csp_nonce, nonce)
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_header(
      "content-security-policy",
      "default-src 'none'; script-src 'self'; style-src 'self' 'nonce-#{nonce}'; img-src 'self'; " <>
        "connect-src 'self' #{websocket}; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"
    )
    |> put_resp_header("referrer-policy", "same-origin")
  end
end
