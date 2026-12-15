defmodule Workpane.MutationLease do
  @moduledoc false

  alias Workpane.Backend.Error

  def run(key, callback) do
    case Registry.register(Workpane.MutationRegistry, key, nil) do
      {:ok, _} ->
        try do
          callback.()
        after
          Registry.unregister(Workpane.MutationRegistry, key)
        end

      {:error, {:already_registered, _}} ->
        Error.result(:busy)
    end
  end
end
