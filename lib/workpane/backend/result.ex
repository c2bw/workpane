defmodule Workpane.Backend.Result do
  @moduledoc "Bounded, binary command output and the observed exit status."
  defstruct [:stdout, :stderr, :exit_status, :duration_ms, :stdout_truncated?, :stderr_truncated?]

  @type t :: %__MODULE__{
          stdout: binary(),
          stderr: binary(),
          exit_status: non_neg_integer(),
          duration_ms: non_neg_integer(),
          stdout_truncated?: boolean(),
          stderr_truncated?: boolean()
        }
end
