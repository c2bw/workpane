defmodule Workpane.Backend.SSH.Trust do
  @moduledoc "Persists exact approved keys by SSH endpoint. Presented candidates stay in memory."
  use Ecto.Schema
  import Ecto.Query

  alias Workpane.Backend.Error
  alias Workpane.Backend.SSH.HostKey
  alias Workpane.Repo

  @primary_key false
  schema "host_keys" do
    field :host, :string, primary_key: true
    field :port, :integer, primary_key: true
    field :algorithm, :string
    field :fingerprint, :string
    field :blob, :binary
    field :approved_at, :utc_datetime
  end

  def approved(host, port) do
    case Repo.get_by(__MODULE__, host: host, port: port) do
      nil ->
        nil

      record ->
        struct!(HostKey, Map.take(record, [:host, :port, :algorithm, :fingerprint, :blob]))
    end
  end

  @doc "Records a trusted candidate after independent fingerprint verification by the operator."
  def approve(%HostKey{fingerprint: fingerprint} = key, fingerprint, nil) do
    record = struct!(__MODULE__, Map.from_struct(key))
    record = %{record | approved_at: DateTime.utc_now(:second)}

    case Repo.insert_all(__MODULE__, [Map.take(record, __schema__(:fields))],
           on_conflict: :nothing,
           conflict_target: [:host, :port]
         ) do
      {1, _} -> {:ok, key}
      {0, _} -> Error.result(:conflict)
    end
  end

  def approve(
        %HostKey{fingerprint: fingerprint, host: host, port: port} = key,
        fingerprint,
        %HostKey{host: host, port: port, blob: previous}
      ) do
    query =
      from k in __MODULE__,
        where: k.host == ^host and k.port == ^port and k.blob == ^previous

    case Repo.update_all(query,
           set: [
             algorithm: key.algorithm,
             fingerprint: fingerprint,
             blob: key.blob,
             approved_at: DateTime.utc_now(:second)
           ]
         ) do
      {1, _} -> {:ok, key}
      {0, _} -> Error.result(:conflict)
    end
  end

  def approve(_, _, _), do: Error.result(:invalid_input)
end
