defmodule Workpane.Workspaces.Workspace do
  @moduledoc false
  use Ecto.Schema
  import Ecto.Changeset

  schema "workspaces" do
    belongs_to :host, Workpane.Hosts.Host
    field :root, :string
    field :label, :string
    field :kind, Ecto.Enum, values: [:git, :folder]
    field :git_dir, :string
    field :git_common_dir, :string
    field :position, :integer, default: 0
    field :open, :boolean, default: true
    field :monitor, :boolean, default: true
    field :last_activity_at, :utc_datetime
    timestamps()
  end

  def registration(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:host_id, :root, :label, :kind, :git_dir, :git_common_dir, :position])
    |> validate_required([:host_id, :root, :label, :kind])
    |> validate_length(:label, max: 120)
    |> unique_constraint([:host_id, :root])
    |> foreign_key_constraint(:host_id)
  end

  def edit(workspace, attrs) do
    workspace
    |> cast(attrs, [:label, :open, :monitor])
    |> validate_required([:label, :open, :monitor])
    |> validate_length(:label, max: 120)
  end
end
