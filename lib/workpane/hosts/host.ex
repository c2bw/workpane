defmodule Workpane.Hosts.Host do
  @moduledoc false

  use Ecto.Schema
  import Ecto.Changeset

  schema "hosts" do
    field :label, :string
    field :type, Ecto.Enum, values: [:local, :ssh]
    field :hostname, :string
    field :port, :integer, default: 22
    field :username, :string
    field :auth_mode, Ecto.Enum, values: [:directory, :agent], default: :directory
    field :credential_ref, :string
    field :roots, {:array, :string}, default: []
    timestamps()
  end

  def changeset(host, attrs) do
    host
    |> cast(attrs, [
      :label,
      :type,
      :hostname,
      :port,
      :username,
      :auth_mode,
      :credential_ref,
      :roots
    ])
    |> validate_required([:label, :type, :roots])
    |> validate_length(:label, max: 80)
    |> validate_change(:roots, fn :roots, roots ->
      if length(roots) in 1..16 and Enum.all?(roots, &valid_root?/1),
        do: [],
        else: [roots: "provide one to sixteen absolute paths outside Git metadata"]
    end)
    |> validate_type()
  end

  defp validate_type(changeset) do
    case get_field(changeset, :type) do
      :ssh ->
        changeset
        |> validate_required([:hostname, :port, :username, :auth_mode])
        |> update_change(:hostname, &String.downcase/1)
        |> validate_format(:hostname, ~r/\A[a-z0-9][a-z0-9.:-]{0,252}\z/)
        |> validate_format(:username, ~r/\A[a-zA-Z0-9_.-]{1,64}\z/)
        |> validate_number(:port, greater_than: 0, less_than: 65_536)
        |> validate_identity()

      :local ->
        changeset
        |> put_change(:hostname, nil)
        |> put_change(:port, nil)
        |> put_change(:username, nil)
        |> put_change(:auth_mode, nil)
        |> put_change(:credential_ref, nil)

      _ ->
        changeset
    end
  end

  defp validate_identity(changeset) do
    if get_field(changeset, :auth_mode) == :directory do
      changeset
      |> validate_required([:credential_ref])
      |> validate_format(:credential_ref, ~r/\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}\z/)
    else
      put_change(changeset, :credential_ref, nil)
    end
  end

  defp valid_root?(root) do
    Workpane.Backend.Command.absolute?(root) and byte_size(root) <= 4_096 and
      not Enum.any?(Path.split(root), &(&1 in [".", "..", ".git"]))
  end
end
