defmodule Workpane.Repo.Migrations.RestoreReviewSelection do
  use Ecto.Migration

  def change do
    alter table(:workspace_views) do
      add :diff_mode, :string, null: false, default: "unified"
      add :review_path, :string
      add :review_side, :string
      add :review_commit, :string
    end
  end
end
