defmodule Workpane.Sessions.View do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:workspace_id, :id, autogenerate: false}
  schema "workspace_views" do
    field :commit_message, :string, default: ""
    field :panel, Ecto.Enum, values: [:git, :explorer], default: :git
    field :active_tab_id, :integer
    field :diff_mode, Ecto.Enum, values: [:unified, :split], default: :unified
    field :review_path, :string
    field :review_side, Ecto.Enum, values: [:staged, :unstaged, :untracked, :conflict]
    field :review_commit, :string
  end
end
