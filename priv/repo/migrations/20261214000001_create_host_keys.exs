defmodule Workpane.Repo.Migrations.CreateHostKeys do
  use Ecto.Migration

  def change do
    create table(:host_keys, primary_key: false) do
      add :host, :string, primary_key: true, null: false
      add :port, :integer, primary_key: true, null: false
      add :algorithm, :string, null: false
      add :fingerprint, :string, null: false
      add :blob, :binary, null: false
      add :approved_at, :utc_datetime, null: false
    end
  end
end
