defmodule Workpane.Editor do
  @moduledoc "Restores and saves UTF-8 editor tabs and acknowledged drafts."

  alias Workpane.{Files, Sessions, Workspaces}
  alias Workpane.Backend.{Error, PathScope}
  alias Workpane.Editor.{Text, Write}

  def open(workspace, tab) when workspace.id == tab.workspace_id do
    saved = Sessions.draft(tab.id)
    disk = read_disk(workspace, tab.path)

    case {saved, disk} do
      {nil, {:ok, current}} -> document(tab, current)
      {nil, {:error, _} = error} -> error
      {saved, current} -> restore(tab, saved, current)
    end
  end

  def put_draft(document, revision, text) do
    with true <- revision == document.revision,
         {:ok, bytes} <- Text.encode(text, document.format),
         {:ok, next} <-
           Sessions.put_draft(document.tab, revision, document.base, document.identity, bytes) do
      {:ok, %{document | revision: next, text: text, dirty?: true}}
    else
      false -> Error.result(:conflict)
      error -> error
    end
  end

  def save(workspace, tab, revision) do
    Workspaces.with_write(workspace, fn host, workspace ->
      case Sessions.draft(tab.id) do
        %{revision: ^revision} = saved ->
          result =
            Write.replace(
              host,
              workspace.root,
              tab.path,
              saved.base_hash,
              saved.base_identity,
              saved.bytes
            )

          case result do
            {:ok, identity} ->
              Sessions.discard(tab, revision)
              {:ok, identity}

            {:error, _} = error ->
              error
          end

        _ ->
          Error.result(:conflict)
      end
    end)
  end

  def refresh(workspace, document) do
    case {Sessions.draft(document.tab.id), read_disk(workspace, document.tab.path)} do
      {nil, {:ok, current}} -> document(document.tab, current)
      {nil, {:error, _} = error} -> error
      {saved, disk} when saved.revision == document.revision -> restore(document.tab, saved, disk)
      {_newer, _} -> Error.result(:conflict, :stale_revision)
    end
  end

  def rebase(workspace, document) do
    with %{hash: observed_hash, identity: observed_identity} <- document.disk,
         {:ok, current} <- read_disk(workspace, document.tab.path),
         true <- current.hash == observed_hash and current.identity == observed_identity,
         {:ok, bytes} <- Text.encode(document.text, current.format),
         {:ok, revision} <-
           Sessions.rebase(
             document.tab,
             document.revision,
             current.bytes,
             current.identity,
             bytes
           ) do
      {:ok,
       %{
         document
         | base: current.bytes,
           hash: current.hash,
           identity: current.identity,
           format: current.format,
           revision: revision,
           conflict?: false,
           disk: nil
       }}
    else
      {:error, _} = error -> error
      _ -> Error.result(:conflict)
    end
  end

  def create(workspace, relative, kind) do
    Workspaces.with_write(workspace, fn host, current ->
      Write.create(host, current.root, relative, kind)
    end)
  end

  def delete(workspace, relative) do
    Workspaces.with_write(workspace, fn host, current ->
      Write.delete(host, current.root, relative)
    end)
  end

  defp read_disk(workspace, path) do
    with {:ok, host, generation} <- Workspaces.backend(workspace),
         {:ok, absolute} <- PathScope.resolve(host, workspace.root, path),
         {:ok, bytes} <- Files.read_file(host, workspace.root, path),
         {:ok, format} <- Text.decode(bytes),
         {:ok, metadata} <- Write.identity(host, absolute),
         {:ok, _, _, _, ^generation} <- Workpane.HostConnection.backend(workspace.host_id) do
      {:ok,
       %{
         bytes: bytes,
         hash: :crypto.hash(:sha256, bytes),
         identity: Write.identity_hash(metadata),
         format: format
       }}
    else
      {:error, _} = error -> error
      _ -> Error.result(:disconnected)
    end
  end

  defp document(tab, current) do
    {:ok,
     %{
       tab: tab,
       base: current.bytes,
       hash: current.hash,
       identity: current.identity,
       format: current.format,
       text: current.format.text,
       revision: 0,
       dirty?: false,
       conflict?: false,
       disk: nil
     }}
  end

  defp restore(tab, saved, observed) do
    with {:ok, format} <- Text.decode(saved.base_bytes),
         {:ok, draft} <- Text.decode(saved.bytes) do
      current =
        case observed do
          {:ok, disk} -> disk
          _ -> nil
        end

      conflict? =
        is_nil(current) or current.hash != saved.base_hash or
          current.identity != saved.base_identity

      {:ok,
       %{
         tab: tab,
         base: saved.base_bytes,
         hash: saved.base_hash,
         identity: saved.base_identity,
         format: format,
         text: draft.text,
         revision: saved.revision,
         dirty?: true,
         conflict?: conflict?,
         disk: if(conflict?, do: current)
       }}
    end
  end
end
