defmodule Workpane.Backend.Error do
  @moduledoc "A safe, structured error from a backend."
  defstruct [:code, :detail]

  @type code ::
          :disconnected
          | :untrusted_host
          | :host_key_changed
          | :authentication_failed
          | :timeout
          | :outcome_unknown
          | :not_found
          | :outside_root
          | :unsupported
          | :too_large
          | :conflict
          | :git_failed
          | :busy
          | :permission_denied
          | :invalid_input
  @type t :: %__MODULE__{code: code(), detail: term()}

  def result(code, detail \\ nil), do: {:error, %__MODULE__{code: code, detail: detail}}
end
