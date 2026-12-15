defmodule Workpane.Sessions.Tab do
  @moduledoc false
  use Ecto.Schema

  schema "editor_tabs" do
    field :workspace_id, :integer
    field :path, :string
    field :position, :integer, default: 0
    field :anchor, :integer, default: 0
    field :head, :integer, default: 0
    field :scroll_top, :integer, default: 0
  end
end
