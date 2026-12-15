defmodule Workpane.Repo.Migrations.CreateAdminSessions do
  use Ecto.Migration

  def change do
    create table(:admin_sessions, primary_key: false) do
      add :token_hash, :binary, primary_key: true, null: false
      add :credential_hash, :binary, null: false
      add :expires_at, :utc_datetime, null: false
    end

    create index(:admin_sessions, [:expires_at])
  end
end
