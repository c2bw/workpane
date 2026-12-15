defmodule Workpane.Backend.SSH.Target do
  @moduledoc "Internal SSH endpoint, credential reference, and explicitly approved host key."
  alias Workpane.Backend.SSH.HostKey

  @enforce_keys [:host, :port, :user, :identity]
  defstruct [:host, :port, :user, :identity, :trusted_key]

  @type t :: %__MODULE__{
          host: String.t(),
          port: :inet.port_number(),
          user: String.t(),
          identity: {:directory, String.t()} | {:agent, String.t()},
          trusted_key: HostKey.t() | nil
        }
end
