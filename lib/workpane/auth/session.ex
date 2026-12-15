defmodule Workpane.Auth.Session do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:token_hash, :binary, autogenerate: false}
  schema "admin_sessions" do
    field :credential_hash, :binary
    field :expires_at, :utc_datetime
  end
end
