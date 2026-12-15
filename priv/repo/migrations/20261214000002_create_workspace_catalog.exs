defmodule Workpane.Repo.Migrations.CreateWorkspaceCatalog do
  use Ecto.Migration

  def change do
    create table(:hosts) do
      add :label, :string, null: false
      add :type, :string, null: false
      add :hostname, :string
      add :port, :integer
      add :username, :string
      add :auth_mode, :string
      add :credential_ref, :string
      add :roots, :map, null: false
      timestamps()
    end

    create table(:workspaces) do
      add :host_id, references(:hosts, on_delete: :restrict), null: false
      add :root, :string, null: false
      add :label, :string, null: false
      add :kind, :string, null: false
      add :git_dir, :string
      add :git_common_dir, :string
      add :position, :integer, null: false, default: 0
      add :open, :boolean, null: false, default: true
      add :monitor, :boolean, null: false, default: true
      add :last_activity_at, :utc_datetime
      timestamps()
    end

    create unique_index(:workspaces, [:host_id, :root])
    create index(:workspaces, [:host_id, :position])

    create table(:ui_sessions, primary_key: false) do
      add :id, :integer, primary_key: true, null: false
      add :active_workspace_id, references(:workspaces, on_delete: :nilify_all)
      add :revision, :integer, null: false, default: 0
    end
  end
end
