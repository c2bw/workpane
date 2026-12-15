defmodule WorkpaneWeb.AdminSocket do
  use Phoenix.LiveView.Socket, log: false, max_channels_per_transport: 16

  @impl Phoenix.Socket
  def connect(_params, socket, %{session: %{"admin_token" => token}, uri: %URI{host: host}}) do
    if WorkpaneWeb.BrowserSecurity.trusted_host?(host) and Workpane.Auth.valid?(token),
      do: {:ok, socket},
      else: :error
  end

  def connect(_, _, _), do: :error

  @impl Phoenix.Socket
  def id(socket), do: Phoenix.LiveView.Socket.id(socket)
end
