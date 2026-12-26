defmodule WorkpaneWeb.EditorPane do
  use WorkpaneWeb, :live_component
  alias Workpane.{Editor, Files, Sessions, Workspaces}
  alias Workpane.Backend.{Error, PathScope}
  alias WorkpaneWeb.AdminAuth
  import WorkpaneWeb.Icons

  @impl true
  def update(%{intent: {:open, path}}, socket), do: {:ok, open_tab(socket, path)}

  def update(
        %{id: id, workspace: workspace, snapshot: snapshot, explorer?: explorer?} = assigns,
        socket
      ) do
    previous = socket.assigns[:workspace]
    previous_revision = socket.assigns[:snapshot_revision]
    previously_ready? = socket.assigns[:ready?]
    revision = snapshot[:revision]

    socket =
      assign(socket,
        id: id,
        workspace: workspace,
        snapshot_revision: revision,
        explorer?: explorer?,
        admin_token: Map.get(assigns, :admin_token, socket.assigns[:admin_token]),
        ready?: snapshot[:state] == :ready
      )

    socket =
      cond do
        is_nil(previous) or previous.id != workspace.id ->
          initialize(socket)

        previous_revision != revision and snapshot[:state] == :ready ->
          socket =
            if explorer? and not socket.assigns.listing_loading?,
              do: list_directory(socket),
              else: socket

          %{tab: tab, document: document} = socket.assigns

          if not previously_ready? and not is_nil(tab) and is_nil(document),
            do: load_tab(socket, tab),
            else: probe(socket)

        explorer? and is_nil(socket.assigns.listing) and not socket.assigns.listing_loading? ->
          list_directory(socket)

        true ->
          socket
      end

    {:ok, socket}
  end

  @impl true
  def handle_event(event, params, socket) do
    if AdminAuth.verify_session(socket.assigns[:admin_token]) do
      do_handle_event(event, params, socket)
    else
      {:noreply, redirect(socket, to: "/login")}
    end
  end

  defp do_handle_event("editor-ready", _, socket), do: {:noreply, load_browser(socket)}

  defp do_handle_event("open", %{"path" => path}, socket), do: {:noreply, open_tab(socket, path)}

  defp do_handle_event("select-tab", %{"id" => id}, socket) do
    if tab = tab(socket, id) do
      Sessions.select_tab(tab)
      {:noreply, load_tab(socket, tab)}
    else
      {:noreply, socket}
    end
  end

  defp do_handle_event("close-tab", %{"id" => id}, socket),
    do: {:noreply, close_tab(socket, id, false)}

  defp do_handle_event("discard-tab", %{"id" => id}, socket),
    do: {:noreply, close_tab(socket, id, true)}

  defp do_handle_event("enter-directory", %{"name" => name}, socket) do
    listing = socket.assigns.listing

    if listing && Enum.any?(listing.entries, &(&1.name == name and &1.type == :directory)),
      do: {:noreply, navigate(socket, relative(socket.assigns.directory, name))},
      else: {:noreply, socket}
  end

  defp do_handle_event("up-directory", _, socket) do
    path = socket.assigns.directory |> Path.dirname()
    {:noreply, navigate(socket, if(path == ".", do: "", else: path))}
  end

  defp do_handle_event("toggle-hidden", _, socket),
    do: {:noreply, update(socket, :show_hidden?, &(!&1))}

  defp do_handle_event("refresh-directory", _, socket), do: {:noreply, list_directory(socket)}

  defp do_handle_event("discover", %{"query" => query, "scope" => scope}, socket)
       when is_binary(query) and byte_size(query) in 1..256 do
    workspace = socket.assigns.workspace

    {:noreply,
     socket
     |> cancel_async(:search)
     |> assign(search: %{loading?: true, result: nil})
     |> start_async(:search, fn ->
       with {:ok, host, _} <- Workspaces.backend(workspace) do
         if scope == "text",
           do: Files.search_text(host, workspace.root, query),
           else: Files.discover(host, workspace.root, query)
       end
     end)}
  end

  defp do_handle_event("clear-search", _, socket),
    do: {:noreply, socket |> cancel_async(:search) |> assign(:search, nil)}

  defp do_handle_event("create-entry", %{"name" => name, "kind" => kind}, socket)
       when is_binary(name) and kind in ["file", "directory"] do
    workspace = socket.assigns.workspace
    path = relative(socket.assigns.directory, name)
    kind = if kind == "file", do: :file, else: :directory

    if name != "" and not String.contains?(name, "/") and socket.assigns.ready? do
      {:noreply,
       socket
       |> assign(:notice, "Creating…")
       |> start_async(:create, fn -> {kind, path, Editor.create(workspace, path, kind)} end)}
    else
      {:noreply, assign(socket, :notice, "Enter a single file or folder name.")}
    end
  end

  defp do_handle_event("delete-entry", %{"path" => path}, socket)
       when is_binary(path) and path != "" do
    if socket.assigns.ready? do
      workspace = socket.assigns.workspace

      {:noreply,
       socket
       |> assign(:notice, "Deleting…")
       |> start_async(:delete, fn -> {path, Editor.delete(workspace, path)} end)}
    else
      {:noreply, assign(socket, :notice, message(:disconnected))}
    end
  end

  defp do_handle_event(
         "editor-draft",
         %{"tab" => id, "base" => base, "revision" => revision, "text" => text} = params,
         socket
       ) do
    with %{tab: %{id: ^id}} = document <- socket.assigns.document,
         true <- base == token(document),
         {:ok, updated} <- Editor.put_draft(document, revision, text) do
      socket = assign(socket, document: updated, notice: "Draft saved. Unsaved on disk.")

      # Saving with the draft keeps a following tab switch from overtaking the save.
      socket = if params["save"] == true, do: save(socket, id, updated.revision), else: socket
      {:reply, %{ok: true, revision: updated.revision}, socket}
    else
      result ->
        code =
          case result do
            {:error, %Error{code: code}} -> code
            _ -> :conflict
          end

        {:reply, %{ok: false}, assign(socket, :notice, message(code))}
    end
  end

  defp do_handle_event(
         "editor-position",
         %{"tab" => id, "anchor" => anchor, "head" => head, "scroll" => scroll},
         socket
       ) do
    case socket.assigns.tab do
      %{id: ^id} = tab -> Sessions.position(tab, anchor, head, scroll)
      _ -> :ok
    end

    {:noreply, socket}
  end

  defp do_handle_event("editor-save", %{"tab" => id, "revision" => revision}, socket),
    do: {:noreply, save(socket, id, revision)}

  defp do_handle_event("compare", _, %{assigns: %{document: %{disk: disk} = document}} = socket)
       when not is_nil(disk) do
    {:noreply,
     push_event(socket, "editor:compare", %{
       base: document.format.text,
       disk: disk.format.text,
       draft: document.text
     })}
  end

  defp do_handle_event(
         "rebase",
         _,
         %{assigns: %{document: %{conflict?: true} = document, workspace: workspace}} = socket
       ) do
    {:noreply,
     socket
     |> assign(:notice, "Checking the disk version…")
     |> start_async(:rebase, fn -> Editor.rebase(workspace, document) end)}
  end

  defp do_handle_event(
         "reload-disk",
         _,
         %{assigns: %{document: %{tab: tab, revision: revision}}} = socket
       ) do
    case Sessions.discard(tab, revision) do
      :ok -> {:noreply, load_tab(socket, tab)}
      {:error, _} -> {:noreply, assign(socket, :notice, message(:conflict))}
    end
  end

  defp do_handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:list, {:ok, {:ok, listing}}, socket),
    do: {:noreply, assign(socket, listing: listing, listing_loading?: false)}

  def handle_async(:list, _, socket),
    do:
      {:noreply,
       assign(socket, listing: nil, listing_loading?: false, notice: "Directory is unavailable.")}

  def handle_async(:open, {:ok, {:ok, document}}, socket) do
    notice =
      draft_notice(document) ||
        if(socket.assigns.notice != "Opening file…", do: socket.assigns.notice)

    {:noreply, socket |> assign(document: document, notice: notice) |> load_browser()}
  end

  def handle_async(:open, {:ok, {:error, %Error{} = error}}, socket),
    do: {:noreply, assign(socket, document: nil, notice: message(error.detail || error.code))}

  def handle_async(:probe, {:ok, {id, revision, {:ok, current}}}, socket) do
    socket = assign(socket, :probing?, false)

    case socket.assigns.document do
      %{tab: %{id: ^id}, revision: ^revision} = old ->
        next = assign(socket, :document, current)

        if old.hash != current.hash or old.text != current.text or
             old.identity != current.identity,
           do: {:noreply, load_browser(next)},
           else: {:noreply, next}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_async(
        :probe,
        {:ok, {_, _, {:error, %Error{code: :conflict, detail: :stale_revision}}}},
        socket
      ),
      do: {:noreply, assign(socket, probing?: false, notice: message(:stale_revision))}

  def handle_async(:probe, {:ok, {_, _, {:error, %Error{code: code}}}}, socket),
    do: {:noreply, assign(socket, probing?: false, notice: message(code))}

  def handle_async(:probe, _, socket), do: {:noreply, assign(socket, :probing?, false)}

  def handle_async(:search, {:ok, {:ok, result}}, socket),
    do: {:noreply, assign(socket, :search, %{loading?: false, result: result})}

  def handle_async(:search, _, socket),
    do:
      {:noreply,
       assign(socket, search: nil, notice: "Search is unavailable. Install ripgrep on this host.")}

  def handle_async(:create, {:ok, {:file, path, {:ok, _}}}, socket),
    do: {:noreply, socket |> list_directory() |> open_tab(path)}

  def handle_async(:create, {:ok, {:directory, _, {:ok, _}}}, socket),
    do: {:noreply, socket |> assign(:notice, "Folder created.") |> list_directory()}

  def handle_async(:create, {:ok, {_, _, {:error, %Error{code: code}}}}, socket),
    do: {:noreply, assign(socket, :notice, message(code))}

  def handle_async(:delete, {:ok, {path, {:ok, :deleted}}}, socket) do
    socket =
      socket
      |> assign(:notice, "File deleted.")
      |> list_directory()

    case Enum.find(socket.assigns.tabs, &(&1.path == path)) do
      nil ->
        {:noreply, socket}

      tab ->
        case Sessions.close(tab, false) do
          {:ok, _} ->
            socket = refresh_tabs(socket)

            socket =
              if socket.assigns.tab && socket.assigns.tab.id == tab.id,
                do:
                  socket
                  |> cancel_async(:open)
                  |> cancel_async(:probe)
                  |> assign(tab: nil, document: nil, probing?: false),
                else: socket

            {:noreply, socket}

          _ ->
            {:noreply, probe(socket)}
        end
    end
  end

  def handle_async(:delete, {:ok, {_, {:error, %Error{code: code}}}}, socket),
    do: {:noreply, assign(socket, :notice, message(code))}

  def handle_async(
        :save,
        {:ok, {%{id: id}, result}},
        %{assigns: %{tab: %{id: id} = tab}} = socket
      ) do
    socket = assign(socket, :saving?, false)

    case result do
      {:ok, _} ->
        {:noreply, load_tab(socket, tab, "Saved to disk.")}

      {:error, %Error{code: code}} ->
        {:noreply, socket |> assign(:notice, message(code)) |> probe()}
    end
  end

  # The saved tab is no longer open, so the current document must stay as it is.
  def handle_async(:save, {:ok, {tab, result}}, socket) do
    notice =
      case result do
        {:ok, _} -> "Saved #{tab.path} to disk."
        {:error, %Error{code: code}} -> "#{tab.path} was not saved. #{message(code)}"
      end

    {:noreply, assign(socket, saving?: false, notice: notice)}
  end

  def handle_async(:rebase, {:ok, {:ok, document}}, socket),
    do:
      {:noreply,
       socket
       |> assign(
         document: document,
         notice: "Draft kept against the verified disk version. Review it before saving."
       )
       |> load_browser()}

  def handle_async(:rebase, _, socket),
    do: {:noreply, assign(socket, :notice, "The disk version changed. Compare again.")}

  def handle_async(_, _, socket),
    do:
      {:noreply,
       assign(socket, saving?: false, notice: "The editor operation could not be completed.")}

  @impl true
  def render(assigns) do
    ~H"""
    <section
      id={@id}
      class={"editor-area #{if @explorer?, do: "with-explorer"} #{if !@explorer? and @tabs == [] and is_nil(@notice), do: "is-empty"}"}
    >
      <aside :if={@explorer?} class="panel explorer" aria-label="File explorer">
        <div class="pane-header">
          <div class="pane-title">
            <.icon name="folder" class="icon muted" />
            <h2>Files</h2>
          </div>
          <div class="actions actions-tight">
            <button
              type="button"
              class="secondary btn-sm"
              phx-target={@myself}
              phx-click="up-directory"
              disabled={@directory == ""}
              title="Parent directory"
            >
              <.icon name="up" class="icon" />
              <span>Up</span>
            </button>
            <button
              type="button"
              class="secondary btn-sm"
              phx-target={@myself}
              phx-click="refresh-directory"
              title="Refresh directory"
            >
              <.icon name="refresh" class="icon" />
              <span>Refresh</span>
            </button>
            <button
              type="button"
              class="secondary btn-sm"
              phx-target={@myself}
              phx-click="toggle-hidden"
              aria-pressed={@show_hidden?}
              title="Toggle hidden files"
            >
              <.icon name="eye" class="icon" />
              <span>Hidden files</span>
            </button>
          </div>
        </div>
        <div class="pane-body">
          <div class="path-crumb">
            <code>{if @directory == "", do: @workspace.root, else: @directory}</code>
          </div>
          <div class="explorer-tools">
            <details id="explorer-search" class="accordion">
              <summary>Quick open and search</summary>
              <.form
                for={%{}}
                phx-target={@myself}
                phx-submit="discover"
                id="file-search-form"
                class="form-stack"
              >
                <div class="field">
                  <label for="file-search-query">Search query</label>
                  <input
                    id="file-search-query"
                    name="query"
                    maxlength="256"
                    placeholder="Filename or text…"
                    required
                  />
                </div>
                <div class="field">
                  <label for="file-search-scope">Search in</label>
                  <select id="file-search-scope" name="scope">
                    <option value="files">Filenames</option>
                    <option value="text">File contents</option>
                  </select>
                </div>
                <button type="submit" class="btn-primary btn-sm">
                  <.icon name="search" class="icon" />
                  <span>Search</span>
                </button>
              </.form>
            </details>
            <details id="explorer-create" class="accordion">
              <summary>New file or folder</summary>
              <.form
                for={%{}}
                phx-target={@myself}
                phx-submit="create-entry"
                id="create-entry-form"
                class="form-stack"
              >
                <div class="field">
                  <label for="create-entry-name">Name</label>
                  <input
                    id="create-entry-name"
                    name="name"
                    maxlength="255"
                    placeholder="example.ex"
                    required
                  />
                </div>
                <div class="field">
                  <label for="create-entry-kind">Kind</label>
                  <select id="create-entry-kind" name="kind">
                    <option value="file">Text file</option>
                    <option value="directory">Folder</option>
                  </select>
                </div>
                <button type="submit" class="btn-primary btn-sm" disabled={!@ready?}>
                  <.icon name="plus" class="icon" />
                  <span>Create</span>
                </button>
              </.form>
            </details>
          </div>
          <div :if={@search} class="search-results">
            <div class="row-title">
              <h3>Search results</h3>
              <button
                type="button"
                class="secondary btn-sm"
                phx-click="clear-search"
                phx-target={@myself}
              >Clear</button>
            </div>
            <p :if={@search.loading?} class="banner banner-info">Searching…</p>
            <p :if={@search.result && @search.result.truncated?} class="banner banner-warn">
              Results reached the display limit.
            </p>
            <ul :if={@search.result} class="entry-list">
              <li :for={hit <- search_hits(@search.result)}>
                <button
                  type="button"
                  class="entry search-hit"
                  phx-click="open"
                  phx-target={@myself}
                  phx-value-path={hit.path}
                >
                  <span class="hit-path">{hit.path}</span>
                  <small :if={hit[:line]} class="muted hit-line">L{hit.line}: {hit.text}</small>
                </button>
              </li>
            </ul>
          </div>
          <ul :if={@listing} class="entry-list file-tree">
            <li :for={entry <- visible_entries(@listing.entries, @show_hidden?)} class="tree-row">
              <button
                :if={entry.type == :directory}
                type="button"
                class="entry tree-dir"
                phx-click="enter-directory"
                phx-target={@myself}
                phx-value-name={entry.name}
              >
                <.icon name="folder" class="icon tree-icon tree-icon-dir" />
                <span>{entry.name}/</span>
              </button>
              <button
                :if={entry.type == :regular}
                type="button"
                class="entry tree-file"
                phx-click="open"
                phx-target={@myself}
                phx-value-path={relative(@directory, entry.name)}
              >
                <.icon name="file" class="icon tree-icon" />
                <span>{entry.name}</span>
              </button>
              <button
                :if={entry.type == :regular}
                type="button"
                class="icon-btn tree-delete"
                phx-click="delete-entry"
                phx-target={@myself}
                phx-value-path={relative(@directory, entry.name)}
                disabled={!@ready?}
                aria-label={"Delete #{entry.name}"}
                title={"Delete #{entry.name}"}
                data-confirm={"Delete #{entry.name}? This removes the file from disk."}
              >
                <.icon name="trash" class="icon-xs" />
              </button>
              <span :if={entry.type not in [:directory, :regular]} class="entry muted tree-other">
                {entry.name} · {entry.type}
              </span>
            </li>
          </ul>
          <p :if={@listing && @listing.truncated?} class="banner banner-warn">
            Only the first 1,000 entries are shown.
          </p>
        </div>
      </aside>

      <div :if={@tabs != [] or @notice} class="panel editor-panel">
        <div :if={@tabs != []} class="editor-tabs" role="group" aria-label="Editor tabs">
          <div
            :for={tab <- @tabs}
            class={"editor-tab #{if @tab && @tab.id == tab.id, do: "is-active"}"}
          >
            <button
              type="button"
              class="secondary tab-select"
              phx-target={@myself}
              phx-click="select-tab"
              phx-value-id={tab.id}
              aria-pressed={@tab && @tab.id == tab.id}
            >{tab.path}</button>
            <button
              type="button"
              class="secondary tab-close"
              phx-target={@myself}
              phx-click="close-tab"
              phx-value-id={tab.id}
              aria-label={"Close #{tab.path}"}
            >×</button>
          </div>
        </div>
        <div :if={@notice || @confirm_tab} class="editor-banners">
          <p :if={@notice} id="editor-notice" role="status" class="banner banner-info">{@notice}</p>
          <div :if={@confirm_tab} class="actions">
            <button
              type="button"
              class="secondary btn-sm btn-danger"
              phx-target={@myself}
              phx-click="discard-tab"
              phx-value-id={@confirm_tab}
              data-confirm="Discard this draft and close the tab?"
            >Discard draft and close tab</button>
          </div>
        </div>
        <div :if={@document} class="editor-surface">
          <div class="editor-toolbar">
            <h2 class="mono-title">{@document.tab.path}</h2>
            <div class="actions actions-tight">
              <button
                type="button"
                class="secondary btn-sm"
                id="find-editor"
                phx-hook="EditorAction"
                data-editor-action="find"
              >
                <.icon name="search" class="icon" />
                <span>Find and replace</span>
              </button>
              <button
                type="button"
                class="secondary btn-sm"
                id="wrap-editor"
                phx-hook="EditorAction"
                data-editor-action="wrap"
                aria-pressed="false"
              >
                <.icon name="wrap" class="icon" />
                <span>Wrap lines</span>
              </button>
              <button
                :if={String.downcase(Path.extname(@document.tab.path)) == ".md"}
                type="button"
                class="secondary btn-sm"
                id="preview-editor"
                phx-hook="EditorAction"
                data-editor-action="preview"
                aria-controls="markdown-preview"
                aria-pressed="false"
              >
                <.icon name="eye" class="icon" />
                <span>Markdown preview</span>
              </button>
              <label for="editor-indent" class="toolbar-label">Indentation</label>
              <select id="editor-indent" class="select-sm" phx-hook="EditorIndent">
                <option value="2">2 spaces</option>
                <option value="4">4 spaces</option>
                <option value="8">8 spaces</option>
              </select>
              <button
                id="save-editor"
                type="button"
                class="btn-primary btn-sm"
                phx-hook="EditorAction"
                data-editor-action="save"
                disabled={!@ready? || @document.conflict? || @saving?}
              >
                <.icon name="save" class="icon" />
                <span>Save file</span>
              </button>
            </div>
          </div>
          <div :if={@document.conflict?} class="conflict-card">
            <p role="alert" class="conflict-message">
              Conflict. The disk version changed or is unavailable. Your draft is retained.
            </p>
            <div class="actions">
              <button
                :if={@document.disk}
                type="button"
                class="secondary btn-sm"
                phx-target={@myself}
                phx-click="compare"
              >Compare base, disk and draft</button>
              <button
                :if={@document.disk}
                type="button"
                class="btn-primary btn-sm"
                phx-target={@myself}
                phx-click="rebase"
                data-confirm="Keep the draft against the version you compared?"
              >Keep draft against current disk</button>
              <button
                type="button"
                class="secondary btn-sm btn-danger"
                phx-target={@myself}
                phx-click="reload-disk"
                data-confirm="Discard the saved draft and reopen the disk version?"
              >Discard draft and reload</button>
            </div>
          </div>
          <div
            id="workpane-editor"
            class="editor-hook"
            phx-hook="WorkpaneEditor"
            phx-update="ignore"
            phx-target={@myself}
          >
          </div>
        </div>
      </div>
      <div :if={@explorer? && @tabs == [] && is_nil(@notice)} class="panel editor-empty-stage">
        <div class="empty-stage-inner">
          <.icon name="file" class="empty-icon" />
          <h3>No file open</h3>
          <p class="muted">
            Select a file from the explorer or press <kbd>Ctrl/Cmd+P</kbd> to search.
          </p>
        </div>
      </div>
    </section>
    """
  end

  defp initialize(socket) do
    workspace = socket.assigns.workspace
    view = Sessions.view(workspace.id)

    socket =
      Enum.reduce([:open, :probe, :list, :search, :rebase], socket, &cancel_async(&2, &1))
      |> assign(
        tab: nil,
        tabs: Sessions.tabs(workspace.id),
        document: nil,
        directory: "",
        listing: nil,
        listing_loading?: false,
        show_hidden?: false,
        probing?: false,
        saving?: false,
        confirm_tab: nil,
        notice: nil,
        search: nil
      )

    socket = if socket.assigns.explorer?, do: list_directory(socket), else: socket

    case Sessions.tab(workspace.id, view.active_tab_id || 0) do
      nil -> socket
      tab -> load_tab(socket, tab)
    end
  end

  defp navigate(socket, directory),
    do: socket |> assign(directory: directory, listing: nil, search: nil) |> list_directory()

  defp list_directory(socket) do
    %{workspace: workspace, directory: directory} = socket.assigns

    socket
    |> cancel_async(:list)
    |> assign(:listing_loading?, true)
    |> start_async(:list, fn ->
      with {:ok, host, _} <- Workspaces.backend(workspace),
           do: Files.list_dir(host, workspace.root, directory)
    end)
  end

  defp open_tab(socket, path) do
    case Sessions.open_tab(socket.assigns.workspace.id, path) do
      {:ok, tab} -> socket |> refresh_tabs() |> load_tab(tab)
      {:error, %Error{code: code}} -> assign(socket, :notice, message(code))
    end
  end

  defp save(socket, id, revision) do
    case socket.assigns do
      %{
        document: %{tab: %{id: ^id} = tab, revision: ^revision, dirty?: true, conflict?: false},
        workspace: workspace,
        ready?: true,
        saving?: false
      } ->
        socket
        |> assign(saving?: true, notice: "Saving to disk…")
        |> start_async(:save, fn -> {tab, Editor.save(workspace, tab, revision)} end)

      %{document: %{tab: %{id: ^id}, dirty?: false}} ->
        assign(socket, :notice, "No unsaved changes.")

      _ ->
        assign(
          socket,
          :notice,
          "Save requires a current acknowledged draft and a ready workspace."
        )
    end
  end

  defp load_tab(socket, tab, notice \\ "Opening file…") do
    workspace = socket.assigns.workspace

    socket
    |> cancel_async(:open)
    |> cancel_async(:probe)
    |> assign(tab: tab, document: nil, notice: notice, confirm_tab: nil, probing?: false)
    |> start_async(:open, fn -> Editor.open(workspace, tab) end)
  end

  defp refresh_tabs(socket), do: assign(socket, :tabs, Sessions.tabs(socket.assigns.workspace.id))

  defp close_tab(socket, id, discard?) do
    if tab = tab(socket, id) do
      case Sessions.close(tab, discard?) do
        {:ok, _} ->
          socket = socket |> refresh_tabs() |> assign(notice: nil, confirm_tab: nil)

          if socket.assigns.tab && socket.assigns.tab.id == tab.id,
            do:
              socket
              |> cancel_async(:open)
              |> cancel_async(:probe)
              |> assign(tab: nil, document: nil, probing?: false),
            else: socket

        _ ->
          assign(socket, confirm_tab: tab.id, notice: "This tab contains an unsaved draft.")
      end
    else
      socket
    end
  end

  defp tab(socket, id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} when id > 0 -> Sessions.tab(socket.assigns.workspace.id, id)
      _ -> nil
    end
  end

  defp tab(_, _), do: nil

  defp probe(
         %{assigns: %{document: document, probing?: false, saving?: false, workspace: workspace}} =
           socket
       )
       when not is_nil(document) do
    socket
    |> assign(:probing?, true)
    |> start_async(:probe, fn ->
      {document.tab.id, document.revision, Editor.refresh(workspace, document)}
    end)
  end

  defp probe(socket), do: socket

  defp load_browser(%{assigns: %{document: document}} = socket) when not is_nil(document) do
    tab = document.tab

    push_event(socket, "editor:load", %{
      tab: tab.id,
      path: tab.path,
      text: document.text,
      revision: document.revision,
      base: token(document),
      anchor: tab.anchor,
      head: tab.head,
      scroll: tab.scroll_top
    })
  end

  defp load_browser(socket), do: socket

  defp token(document), do: Base.url_encode64(document.hash <> document.identity, padding: false)
  defp draft_notice(%{dirty?: true}), do: "Draft saved. Unsaved on disk."
  defp draft_notice(_), do: nil

  defp message(:conflict),
    do: "The disk or draft revision changed. Your edits have been retained."

  defp message(:stale_revision),
    do: "A newer draft was saved in another tab. Reopen this file to load it."

  defp message(:too_large), do: "This file or draft exceeds the size or storage limit."
  defp message(:binary), do: "This file contains binary data or is outside UTF-8."
  defp message(:mixed_line_endings), do: "This file has mixed or unsupported line endings."
  defp message(:permission_denied), do: "Permission denied for this folder or file."

  defp message(:outcome_unknown),
    do:
      "The write outcome is unknown. The draft is retained. Review the disk version before retrying."

  defp message(:unsupported), do: "This file type or its permissions are unsupported."
  defp message(:not_found), do: "The file is missing."
  defp message(:disconnected), do: "The host is disconnected. Your saved draft is retained."
  defp message(_), do: "The file operation failed."

  defp visible_entries(entries, true), do: entries

  defp visible_entries(entries, false),
    do: Enum.reject(entries, &String.starts_with?(&1.name, "."))

  defp search_hits(%{paths: paths}), do: Enum.map(paths, &%{path: &1})
  defp search_hits(%{hits: hits}), do: hits
  defp relative("", name), do: name
  defp relative(parent, name), do: PathScope.join(parent, name)
end
