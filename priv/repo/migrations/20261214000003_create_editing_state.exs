defmodule Workpane.Repo.Migrations.CreateEditingState do
  use Ecto.Migration

  def change do
    create table(:editor_tabs) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), null: false
      add :path, :string, null: false
      add :position, :integer, null: false, default: 0
      add :anchor, :integer, null: false, default: 0
      add :head, :integer, null: false, default: 0
      add :scroll_top, :integer, null: false, default: 0
    end

    create unique_index(:editor_tabs, [:workspace_id, :path])

    create table(:workspace_views, primary_key: false) do
      add :workspace_id, references(:workspaces, on_delete: :delete_all), primary_key: true
      add :commit_message, :text, null: false, default: ""
      add :panel, :string, null: false, default: "git"
      add :active_tab_id, references(:editor_tabs, on_delete: :nilify_all)
    end

    create table(:editor_drafts, primary_key: false) do
      add :tab_id, references(:editor_tabs, on_delete: :delete_all), primary_key: true
      add :base_hash, :binary, null: false
      add :base_identity, :binary, null: false
      add :base_bytes, :binary, null: false
      add :bytes, :binary, null: false
      add :revision, :integer, null: false
      timestamps(type: :utc_datetime)
    end
  end
end
