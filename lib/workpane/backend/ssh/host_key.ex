defmodule Workpane.Backend.SSH.HostKey do
  @moduledoc false

  @enforce_keys [:host, :port, :algorithm, :fingerprint, :blob]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          host: String.t(),
          port: :inet.port_number(),
          algorithm: String.t(),
          fingerprint: String.t(),
          blob: binary()
        }

  def presented(host, port, public_key) do
    blob = :ssh_file.encode(public_key, :ssh2_pubkey)
    <<size::32, algorithm::binary-size(size), _::binary>> = blob

    %__MODULE__{
      host: host,
      port: port,
      algorithm: algorithm,
      fingerprint: to_string(:ssh.hostkey_fingerprint(:sha256, public_key)),
      blob: blob
    }
  end

  def matches?(%__MODULE__{} = trusted, %__MODULE__{} = presented) do
    trusted.host == presented.host and trusted.port == presented.port and
      trusted.algorithm == presented.algorithm and trusted.blob == presented.blob
  end

  def matches?(_, _), do: false
end
