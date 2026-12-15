defmodule Workpane.Sessions do
  @moduledoc "Persistent workspace preferences, editor positions and revision-checked drafts."
  import Ecto.Query

  alias Workpane.Backend.{Error, PathScope}
  alias Workpane.Repo
  alias Workpane.Sessions.{Draft, Tab, View}

  @max_tabs 16
  @max_bytes 2 * 1024 * 1024
  @max_drafts 32

  def view(id), do: Repo.get(View, id) || %View{workspace_id: id}

  def set_panel(id, panel) when panel in [:git, :explorer], do: update_view(id, panel: panel)

  def diff_mode(id, mode) when mode in [:unified, :split], do: update_view(id, diff_mode: mode)

  def review(id, %{kind: :file, entry: entry, side: side}),
    do: update_view(id, review_path: entry.path, review_side: side, review_commit: nil)

  def review(id, %{kind: :commit, oid: oid}),
    do: update_view(id, review_path: nil, review_side: nil, review_commit: oid)

  def review(id, nil), do: update_view(id, review_path: nil, review_side: nil, review_commit: nil)

  def commit_message(id, message) when is_binary(message) and byte_size(message) <= 16_384 do
    if String.valid?(message),
      do: update_view(id, commit_message: message),
      else: Error.result(:invalid_input)
  end

  def commit_message(_, _), do: Error.result(:too_large)

  def clear_commit_message(id, expected) do
    Repo.update_all(
      from(v in View, where: v.workspace_id == ^id and v.commit_message == ^expected),
      set: [commit_message: ""]
    )

    :ok
  end

  def tabs(id),
    do:
      Repo.all(
        from t in Tab, where: t.workspace_id == ^id, order_by: [asc: t.position, asc: t.id]
      )

  def tab(workspace_id, tab_id), do: Repo.get_by(Tab, workspace_id: workspace_id, id: tab_id)
  def draft(tab_id), do: Repo.get(Draft, tab_id)

  def open_tab(id, path) do
    if path != "" and PathScope.validate_relative(path) == :ok do
      Repo.transact(fn ->
        case Repo.get_by(Tab, workspace_id: id, path: path) do
          %Tab{} = tab -> select_tab(tab)
          nil -> insert_tab(id, path)
        end
      end)
    else
      Error.result(:invalid_input)
    end
  end

  def select_tab(%Tab{} = tab) do
    with {:ok, _} <- update_view(tab.workspace_id, active_tab_id: tab.id), do: {:ok, tab}
  end

  def position(%Tab{} = tab, anchor, head, scroll)
      when anchor in 0..@max_bytes and head in 0..@max_bytes and scroll in 0..10_000_000 do
    Repo.update_all(
      from(t in Tab, where: t.id == ^tab.id and t.workspace_id == ^tab.workspace_id),
      set: [anchor: anchor, head: head, scroll_top: scroll]
    )

    :ok
  end

  def position(_, _, _, _), do: Error.result(:invalid_input)

  def put_draft(%Tab{} = tab, expected, base, identity, bytes)
      when is_integer(expected) and expected >= 0 and is_binary(base) and
             byte_size(base) <= @max_bytes and is_binary(bytes) and byte_size(bytes) <= @max_bytes do
    timestamp = DateTime.utc_now(:second)
    hash = :crypto.hash(:sha256, base)

    if expected == 0 do
      Repo.transact(fn ->
        if Repo.aggregate(Draft, :count) >= @max_drafts do
          Error.result(:too_large)
        else
          fields = %{
            tab_id: tab.id,
            base_bytes: base,
            base_hash: hash,
            base_identity: identity,
            bytes: bytes,
            revision: 1,
            inserted_at: timestamp,
            updated_at: timestamp
          }

          {count, _} =
            Repo.insert_all(Draft, [fields], on_conflict: :nothing, conflict_target: [:tab_id])

          revision_result(count, 1)
        end
      end)
    else
      query =
        from d in Draft,
          where:
            d.tab_id == ^tab.id and d.revision == ^expected and d.base_hash == ^hash and
              d.base_identity == ^identity

      {count, _} =
        Repo.update_all(query, set: [bytes: bytes, updated_at: timestamp], inc: [revision: 1])

      revision_result(count, expected + 1)
    end
  end

  def put_draft(_, _, _, _, _), do: Error.result(:too_large)

  def rebase(%Tab{} = tab, expected, base, identity, bytes) do
    query = from d in Draft, where: d.tab_id == ^tab.id and d.revision == ^expected
    hash = :crypto.hash(:sha256, base)

    {count, _} =
      Repo.update_all(query,
        set: [
          base_bytes: base,
          base_hash: hash,
          base_identity: identity,
          bytes: bytes,
          updated_at: DateTime.utc_now(:second)
        ],
        inc: [revision: 1]
      )

    revision_result(count, expected + 1)
  end

  def discard(%Tab{} = tab, expected) do
    {count, _} =
      Repo.delete_all(from d in Draft, where: d.tab_id == ^tab.id and d.revision == ^expected)

    if count == 1, do: :ok, else: Error.result(:conflict)
  end

  def close(%Tab{} = tab, true) do
    Repo.transact(fn ->
      with {:ok, _} <- Repo.delete(tab) do
        Repo.update_all(
          from(v in View,
            where: v.workspace_id == ^tab.workspace_id and v.active_tab_id == ^tab.id
          ),
          set: [active_tab_id: nil]
        )

        {:ok, tab}
      end
    end)
  end

  def close(%Tab{} = tab, false) do
    if draft(tab.id), do: Error.result(:conflict), else: close(tab, true)
  end

  def unsaved?(workspace_id) do
    Repo.exists?(
      from d in Draft,
        join: t in Tab,
        on: d.tab_id == t.id,
        where: t.workspace_id == ^workspace_id
    )
  end

  defp insert_tab(id, path) do
    existing = tabs(id)

    if length(existing) >= @max_tabs do
      Error.result(:too_large)
    else
      position = List.last(existing, %Tab{position: -1}).position + 1

      with {:ok, tab} <- Repo.insert(%Tab{workspace_id: id, path: path, position: position}),
           do: select_tab(tab)
    end
  end

  defp update_view(id, changes) do
    Repo.insert(struct!(View, Keyword.put(changes, :workspace_id, id)),
      on_conflict: [set: changes],
      conflict_target: [:workspace_id]
    )
  end

  defp revision_result(1, revision), do: {:ok, revision}
  defp revision_result(0, _), do: Error.result(:conflict)
end
