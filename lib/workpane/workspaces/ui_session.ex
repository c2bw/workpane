defmodule Workpane.Workspaces.UISession do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :integer, autogenerate: false}
  schema "ui_sessions" do
    belongs_to :active_workspace, Workpane.Workspaces.Workspace
    field :revision, :integer, default: 0
  end
end
