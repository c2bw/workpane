defmodule Workpane.Sessions.Draft do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:tab_id, :id, autogenerate: false}
  @timestamps_opts [type: :utc_datetime]
  schema "editor_drafts" do
    field :base_hash, :binary
    field :base_identity, :binary
    field :base_bytes, :binary
    field :bytes, :binary
    field :revision, :integer
    timestamps()
  end
end
