defmodule Workpane.Backend do
  @moduledoc "Contract for internal operations on the host that owns a workspace."
  alias Workpane.Backend.{Error, Result}

  @type result(value) :: {:ok, value} | {:error, Error.t()}
  @type operation ::
          :git
          | :realpath
          | :temporary_file
          | :remove_temp
          | :list
          | :discover_files
          | :probe
          | :file_identity
          | :create_file
          | :make_directory
          | :search_text
  @type run_options :: [
          timeout: pos_integer(),
          output_limit: pos_integer(),
          mutation: boolean()
        ]

  @callback run(
              host :: term(),
              canonical_cwd :: String.t(),
              operation(),
              argv :: [String.t()],
              run_options()
            ) :: result(Result.t())
end
