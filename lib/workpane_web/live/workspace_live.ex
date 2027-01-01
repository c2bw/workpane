defmodule WorkpaneWeb.WorkspaceLive do
  use WorkpaneWeb, :live_view

  alias Workpane.{Files, Git, HostConnection, Hosts, Sessions, WorkspaceServer, Workspaces}
  alias Workpane.Backend.{Error, PathScope}
  alias Workpane.Git.{Flow, History}
  alias WorkpaneWeb.{HostsLive, SourceControl}
  import WorkpaneWeb.Icons

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Workpane.Viewers.register()

      Enum.each([HostConnection.topic(), Workspaces.topic(), WorkspaceServer.topic()], fn topic ->
        Phoenix.PubSub.subscribe(Workpane.PubSub, topic)
      end)
    end

    {:ok,
     socket
     |> assign(
       selected_id: nil,
       browser: nil,
       listing: nil,
       busy: false,
       notice: nil,
       suggested: nil,
       active: nil,
       git_status: nil,
       review: nil,
       restore_review: nil,
       review_loading?: false,
       diff_mode: :unified,
       history: nil,
       mutation: nil,
       commit_message: "",
       network_operation: "fetch",
       branch_operation: "switch",
       git_flow_status: :unknown,
       git_flow_form: %{operation: nil, name: "", tag_mode: "default", retention: "remove"},
       git_result: nil,
       panel: :git
     )
     |> refresh_catalog()}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    {:noreply, socket |> assign(:selected_id, parse_id(id)) |> refresh_catalog()}
  end

  def handle_params(_params, _uri, socket) do
    {:noreply, socket |> assign(:selected_id, nil) |> refresh_catalog()}
  end

  @impl true
  def handle_event("browse-host", %{"id" => id}, socket) do
    id = parse_id(id)

    case HostConnection.backend(id) do
      {:ok, _, roots, _, _} ->
        {:noreply,
         assign(socket,
           browser: %{host_id: id, roots: roots, root: nil, relative: ""},
           listing: nil,
           notice: nil
         )}

      {:error, _} ->
        {:noreply, assign(socket, :notice, "Connect the host from Hosts before browsing it.")}
    end
  end

  def handle_event("browse-root", %{"root" => root}, %{assigns: %{browser: browser}} = socket) do
    if browser && root in browser.roots,
      do: {:noreply, browse(socket, %{browser | root: root, relative: ""})},
      else: {:noreply, socket}
  end

  def handle_event(
        "browse-folder",
        %{"name" => name},
        %{assigns: %{browser: browser, listing: listing}} = socket
      ) do
    if browser && listing &&
         Enum.any?(listing.entries, &(&1.name == name and &1.type == :directory)) do
      relative = if browser.relative == "", do: name, else: browser.relative <> "/" <> name
      {:noreply, browse(socket, %{browser | relative: relative})}
    else
      {:noreply, socket}
    end
  end

  def handle_event("browse-up", _, %{assigns: %{browser: browser}} = socket) do
    case browser do
      %{relative: relative} when relative != "" ->
        parent = relative |> String.split("/") |> Enum.drop(-1) |> Enum.join("/")
        {:noreply, browse(socket, %{browser | relative: parent})}

      %{root: _} ->
        {:noreply, assign(socket, browser: %{browser | root: nil}, listing: nil)}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event(
        "register",
        _,
        %{assigns: %{browser: %{root: root} = browser, busy: false}} = socket
      )
      when is_binary(root), do: {:noreply, register(socket, browser, :auto)}

  def handle_event(
        "register-folder",
        _,
        %{assigns: %{browser: %{root: root} = browser, busy: false}} = socket
      )
      when is_binary(root), do: {:noreply, register(socket, browser, :folder)}

  def handle_event(
        "register-repository",
        _,
        %{assigns: %{browser: browser, suggested: path, busy: false}} = socket
      )
      when is_binary(path) do
    case Enum.find(browser.roots, &PathScope.within?(path, &1)) do
      nil ->
        {:noreply, assign(socket, :notice, "Repository root is outside the configured roots.")}

      root ->
        {:noreply,
         register(
           socket,
           %{browser | root: root, relative: PathScope.relative_to(path, root)},
           :auto
         )}
    end
  end

  def handle_event("close-browser", _, socket) do
    {:noreply,
     socket
     |> cancel_async(:browse)
     |> assign(browser: nil, listing: nil, busy: false, suggested: nil)}
  end

  def handle_event(action, %{"id" => id}, socket)
      when action in ["select", "close", "remove", "monitor", "up", "down"] do
    case workspace_by_id(id) do
      nil -> {:noreply, assign(socket, :notice, "This workspace is unavailable.")}
      workspace -> {:noreply, update_workspace(socket, workspace, action)}
    end
  end

  def handle_event("place-workspace", %{"id" => id, "before" => before_id}, socket) do
    before = before_id && workspace_by_id(before_id)

    case workspace_by_id(id) do
      workspace when is_nil(workspace) or (is_nil(before) and not is_nil(before_id)) ->
        {:noreply, assign(socket, :notice, "This workspace is unavailable.")}

      workspace ->
        {:noreply, persist(socket, Workspaces.place(workspace, before && before.id))}
    end
  end

  def handle_event("rename", %{"_id" => id, "label" => label}, socket) do
    case workspace_by_id(id) do
      nil -> {:noreply, socket}
      workspace -> {:noreply, persist(socket, Workspaces.update(workspace, %{label: label}))}
    end
  end

  def handle_event("refresh-workspace", _, socket) do
    if socket.assigns.active, do: WorkspaceServer.refresh(socket.assigns.active.id)
    {:noreply, socket}
  end

  def handle_event("review-file", %{"path" => path, "side" => side}, socket) do
    with %{kind: :git} <- socket.assigns.active,
         %{entries: _} = git <- socket.assigns.git_status,
         side when not is_nil(side) <- diff_side(side),
         %{supported?: true} = entry <-
           Enum.find(SourceControl.entries(git, side), &(&1.path == path)) do
      {:noreply, open_review(socket, %{kind: :file, entry: entry, side: side, title: path})}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("review-commit", %{"oid" => oid}, socket) do
    if socket.assigns.history && Enum.any?(socket.assigns.history.items, &(&1.oid == oid)),
      do:
        {:noreply,
         open_review(socket, %{
           kind: :commit,
           oid: oid,
           title: "Commit #{String.slice(oid, 0, 8)}"
         })},
      else: {:noreply, socket}
  end

  def handle_event("diff-mode", %{"mode" => mode}, %{assigns: %{active: %{id: id}}} = socket)
      when mode in ["unified", "split"] do
    mode = if mode == "split", do: :split, else: :unified
    Sessions.diff_mode(id, mode)
    {:noreply, assign(socket, :diff_mode, mode)}
  end

  def handle_event("close-review", _, socket) do
    if socket.assigns.active, do: Sessions.review(socket.assigns.active.id, nil)

    {:noreply,
     socket
     |> cancel_async(:review)
     |> assign(review: nil, restore_review: nil, review_loading?: false)}
  end

  def handle_event("history", _, socket), do: {:noreply, load_history(socket, 0)}

  def handle_event("refresh-history", _, %{assigns: %{history: %{offset: offset}}} = socket),
    do: {:noreply, load_history(socket, offset)}

  def handle_event("history-previous", _, %{assigns: %{history: %{offset: offset}}} = socket),
    do: {:noreply, load_history(socket, max(0, offset - History.page_size()))}

  def handle_event(
        "history-next",
        _,
        %{assigns: %{history: %{offset: offset, has_older?: true}}} = socket
      ),
      do: {:noreply, load_history(socket, offset + History.page_size())}

  def handle_event("close-history", _, socket),
    do: {:noreply, socket |> cancel_async(:history) |> assign(:history, nil)}

  def handle_event("quick-open", _, %{assigns: %{active: %{id: id}}} = socket) do
    Sessions.set_panel(id, :explorer)
    {:noreply, socket |> assign(:panel, :explorer) |> push_event("workspace:focus-search", %{})}
  end

  def handle_event(
        "show-panel",
        %{"panel" => name},
        %{assigns: %{active: %{id: id} = workspace}} = socket
      )
      when name in ["git", "explorer"] do
    panel = if name == "git" and workspace.kind == :git, do: :git, else: :explorer
    Sessions.set_panel(id, panel)
    {:noreply, assign(socket, :panel, panel)}
  end

  def handle_event("edit-review", _, %{assigns: %{review: %{kind: :file, entry: entry}}} = socket) do
    send_update(WorkpaneWeb.EditorPane, id: "editor-pane", intent: {:open, entry.path})
    {:noreply, socket}
  end

  def handle_event(
        "commit-message",
        %{"message" => message},
        %{assigns: %{active: %{id: id}}} = socket
      )
      when is_binary(message) and byte_size(message) <= 16_384 do
    Sessions.commit_message(id, message)
    {:noreply, assign(socket, :commit_message, message)}
  end

  def handle_event("commit", %{"message" => message}, %{assigns: %{active: %{id: id}}} = socket)
      when is_binary(message) and byte_size(message) <= 16_384 do
    Sessions.commit_message(id, message)
    {:noreply, mutate(assign(socket, :commit_message, message), {:commit, message})}
  end

  def handle_event("mutate-file", %{"path" => path, "side" => side}, socket) do
    with %{entries: _} = git <- socket.assigns.git_status,
         side when side in [:staged, :unstaged, :untracked] <- diff_side(side),
         %{supported?: true} = entry <-
           Enum.find(SourceControl.entries(git, side), &(&1.path == path)) do
      {:noreply, mutate(socket, {if(side == :staged, do: :unstage, else: :stage), entry})}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("select-network-operation", %{"operation" => operation}, socket)
      when operation in ["fetch", "pull", "push"],
      do: {:noreply, assign(socket, :network_operation, operation)}

  def handle_event("select-branch-operation", %{"operation" => operation}, socket)
      when operation in ["switch", "create", "merge"],
      do: {:noreply, assign(socket, :branch_operation, operation)}

  def handle_event("mutate-network", %{"operation" => "fetch", "remote" => remote}, socket),
    do: {:noreply, mutate(socket, {:fetch, remote})}

  def handle_event(
        "mutate-network",
        %{"operation" => "pull", "remote" => remote, "branch" => branch},
        socket
      ),
      do: {:noreply, mutate(socket, {:pull, remote, branch})}

  def handle_event(
        "mutate-network",
        %{"operation" => "push", "remote" => remote, "branch" => branch},
        socket
      ),
      do: {:noreply, mutate(socket, {:push, remote, branch})}

  def handle_event("mutate-branch", %{"operation" => "switch", "branch" => branch}, socket),
    do: {:noreply, mutate(socket, {:switch, branch})}

  def handle_event("mutate-branch", %{"operation" => "create", "branch" => branch}, socket),
    do: {:noreply, mutate(socket, {:create_branch, branch})}

  def handle_event("mutate-branch", %{"operation" => "merge", "branch" => branch}, socket),
    do: {:noreply, mutate(socket, {:merge, branch})}

  def handle_event("check-git-flow", _, socket), do: {:noreply, check_git_flow(socket)}

  def handle_event(
        "change-git-flow",
        %{"operation" => operation, "name" => name} = params,
        socket
      )
      when is_binary(operation) and byte_size(operation) <= 16 and
             is_binary(name) and byte_size(name) <= 200 do
    same_operation? = operation == socket.assigns.git_flow_form.operation
    tag_mode = if same_operation? and params["tag_mode"] == "skip", do: "skip", else: "default"
    retention = if same_operation? and params["retention"] == "keep", do: "keep", else: "remove"

    {:noreply,
     assign(socket, :git_flow_form, %{
       operation: operation,
       name: name,
       tag_mode: tag_mode,
       retention: retention
     })}
  end

  def handle_event(
        "mutate-git-flow",
        %{"operation" => operation, "name" => name} = params,
        socket
      )
      when is_binary(operation) and byte_size(operation) <= 16 do
    case String.split(operation, "-", parts: 2) do
      [action, topic] when action in ~w(start finish) and topic in ~w(feature release hotfix) ->
        options = %{
          tag: Map.get(params, "tag_mode", "default"),
          retention: Map.get(params, "retention", "remove")
        }

        {:noreply, mutate(socket, {:git_flow, action, topic, name, options})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:mutation, {:ok, {:ok, output}}, socket) do
    {operation, id, request} = socket.assigns.mutation

    if operation == :commit do
      {:commit, submitted} = request
      Sessions.clear_commit_message(id, submitted)
    end

    socket =
      if operation == :commit and active_id(socket.assigns.active) == id,
        do: assign(socket, :commit_message, Sessions.view(id).commit_message),
        else: socket

    socket =
      assign(socket,
        mutation: nil,
        git_result: %{
          workspace_id: id,
          message: mutation_title(operation) <> " completed.",
          detail: output
        }
      )

    {:noreply, reload_history(socket, id)}
  end

  def handle_async(:mutation, {:ok, {:error, %Error{} = error}}, socket) do
    {_, id, _} = socket.assigns.mutation
    message = mutation_result_message(error, socket.assigns.mutation)

    {:noreply,
     assign(socket,
       mutation: nil,
       git_result: %{workspace_id: id, message: message, detail: error.detail}
     )}
  end

  def handle_async(:mutation, _, socket) do
    {_, id, _} = socket.assigns.mutation

    {:noreply,
     assign(socket,
       mutation: nil,
       git_result: %{
         workspace_id: id,
         message: "Git operation outcome could not be confirmed.",
         detail: nil
       }
     )}
  end

  def handle_async(:review, {:ok, {:ok, diff}}, %{assigns: %{review: review}} = socket)
      when not is_nil(review),
      do:
        {:noreply,
         assign(socket,
           review: Map.merge(review, %{status: :ready, diff: diff}),
           review_loading?: false
         )}

  def handle_async(:review, _, %{assigns: %{review: review}} = socket) when not is_nil(review),
    do: {:noreply, assign(socket, review: %{review | status: :error}, review_loading?: false)}

  def handle_async(:history, {:ok, {:ok, page}}, %{assigns: %{history: history}} = socket)
      when not is_nil(history),
      do: {:noreply, assign(socket, :history, %{Map.merge(history, page) | status: :ready})}

  def handle_async(:history, _, %{assigns: %{history: history}} = socket)
      when not is_nil(history),
      do: {:noreply, assign(socket, :history, %{history | status: :error})}

  def handle_async(:git_flow_status, {:ok, {:ok, status}}, socket),
    do: {:noreply, assign(socket, :git_flow_status, status)}

  def handle_async(:git_flow_status, _, socket),
    do: {:noreply, assign(socket, :git_flow_status, :error)}

  def handle_async(key, _, socket) when key in [:review, :history], do: {:noreply, socket}

  def handle_async(:browse, {:ok, {:ok, listing}}, socket),
    do: {:noreply, assign(socket, listing: listing, busy: false)}

  def handle_async(:register, {:ok, {:ok, workspace}}, socket),
    do:
      {:noreply,
       socket
       |> assign(browser: nil, listing: nil, busy: false, suggested: nil)
       |> push_patch(to: ~p"/workspaces/#{workspace.id}")}

  def handle_async(
        :register,
        {:ok, {:error, %Error{code: :conflict, detail: %{git_root: root}}}},
        socket
      ) do
    {:noreply, assign(socket, suggested: root, busy: false)}
  end

  def handle_async(_, {:ok, {:error, %Error{} = error}}, socket),
    do: {:noreply, assign(socket, busy: false, notice: error_text(error.code))}

  def handle_async(_, _, socket),
    do:
      {:noreply,
       assign(socket, busy: false, notice: "The workspace operation could not be completed.")}

  @impl true
  def handle_info({:workspace_catalog, _}, socket), do: {:noreply, refresh_catalog(socket)}
  def handle_info({:host_changed, _}, socket), do: {:noreply, refresh_hosts(socket)}

  def handle_info({:workspace_snapshot, id, snapshot}, socket) do
    previous_revision = get_in(socket.assigns.snapshots, [id, :revision])
    previous_git = socket.assigns.git_status
    socket = update(socket, :snapshots, &Map.put(&1, id, snapshot))

    if match?(%{id: ^id}, socket.assigns.active) do
      git_status = WorkspaceServer.git_status(id)
      socket = assign(socket, :git_status, git_status)

      socket =
        if snapshot.state == :ready and
             (previous_revision != snapshot[:revision] or is_nil(previous_git)) do
          socket = socket |> refresh_history() |> maybe_check_git_flow()

          if socket.assigns.review_loading?,
            do: socket,
            else: socket |> restore_review() |> refresh_review(previous_git)
        else
          socket
        end

      {:noreply, socket}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="app-shell">
      <header class="topbar">
        <div class="topbar-left">
          <.link navigate={~p"/"} class="brand">
            <.icon name="logo" class="brand-mark" />
            <span>Workpane</span>
          </.link>
          <span :if={@active} class="topbar-sep" aria-hidden="true">/</span>
          <span :if={@active} class="topbar-crumb">{@active.label}</span>
          <span :if={@active && @snapshots[@active.id][:git]} class="topbar-branch">
            <.icon name="branch" class="icon" />
            <span>{SourceControl.branch(@snapshots[@active.id].git)}</span>
          </span>
        </div>
        <nav class="topbar-right" aria-label="Primary">
          <button
            :if={@active}
            type="button"
            class="secondary btn-sm quick-open-trigger"
            phx-click="quick-open"
            title="Quick open and search (Ctrl/Cmd+P)"
          >
            <.icon name="search" class="icon" />
            <span>Search</span>
            <kbd>⌘P</kbd>
          </button>
          <.link navigate={~p"/hosts"} class="nav-pill">
            <.icon name="server" class="icon" />
            <span>Hosts</span>
          </.link>
          <button
            type="button"
            class="icon-btn theme-toggle"
            id="theme-toggle"
            phx-hook="ThemeToggle"
            aria-label="Toggle color theme"
            title="Toggle color theme"
          >
            <.icon name="sun" class="icon icon-sun" />
            <.icon name="moon" class="icon icon-moon" />
          </button>
          <.form for={%{}} action={~p"/logout"} method="post" class="inline-form">
            <button type="submit" class="secondary btn-sm">
              <.icon name="logout" class="icon" />
              <span>Sign out</span>
            </button>
          </.form>
        </nav>
      </header>
      <main
        class="workbench"
        id="workspace-shortcuts"
        phx-hook="WorkspaceKeys"
        data-active={@active && @active.id}
      >
        <aside class="workspace-sidebar">
          <div class="sidebar-header">
            <h1>Workspaces</h1>
            <span class="count-pill">{length(@workspaces)}</span>
          </div>
          <div :if={@hosts == []} class="empty-sidebar">
            <p class="muted">
              <.link navigate={~p"/hosts"}>Add a host</.link> to register a workspace.
            </p>
          </div>
          <div class="sidebar-scroll">
            <section :for={host <- @hosts} aria-label={host.label} class="host-group">
              <% status = Map.fetch!(@host_statuses, host.id) %>
              <div class="host-group-header">
                <div class="host-group-title">
                  <span
                    class={"status-dot status-#{HostsLive.status_tone(status.state)}"}
                    aria-hidden="true"
                  ></span>
                  <h2>{host.label}</h2>
                </div>
                <span class="host-status-label muted">{HostsLive.status_text(status.state)}</span>
              </div>
              <ul class="workspace-list" id={"workspace-list-#{host.id}"} phx-hook="WorkspaceOrder">
                <li
                  :for={workspace <- Enum.filter(@workspaces, &(&1.host_id == host.id))}
                  id={"workspace-item-#{workspace.id}"}
                  data-workspace-id={workspace.id}
                >
                  <% snap = @snapshots[workspace.id] || %{} %>
                  <button
                    type="button"
                    class="workspace-button"
                    phx-click="select"
                    phx-value-id={workspace.id}
                    aria-current={if @active && @active.id == workspace.id, do: "page", else: nil}
                    id={"workspace-#{workspace.id}"}
                  >
                    <span class="ws-row-top">
                      <span class="ws-name">{workspace.label}</span>
                      <span
                        class={"ws-dot status-dot status-#{workspace_tone(workspace, @snapshots)}"}
                        aria-hidden="true"
                      ></span>
                    </span>
                    <small class="ws-path muted">{workspace.root}</small>
                    <small :if={snap[:git]} class="workspace-git">
                      <span class="ws-branch-group">
                        <strong class="ws-branch">
                          <.icon name="branch" class="icon-xs" />
                          <span>{SourceControl.branch(snap.git)}</span>
                        </strong>
                        <SourceControl.upstream_counts git={snap.git} class="ws-upstream" />
                      </span>
                      <span class="ws-counts">
                        <span :if={snap.git.staged > 0} class="ws-pill ws-pill-staged">+{snap.git.staged}</span>
                        <span :if={snap.git.unstaged > 0} class="ws-pill ws-pill-mod">~{snap.git.unstaged}</span>
                        <span :if={snap.git.untracked > 0} class="ws-pill ws-pill-untracked">?{snap.git.untracked}</span>
                        <span
                          :if={
                            snap.git.staged == 0 and snap.git.unstaged == 0 and
                              snap.git.untracked == 0
                          }
                          class="ws-clean muted"
                        >clean</span>
                      </span>
                    </small>
                    <small class="ws-state muted">
                      {workspace_status(workspace, @snapshots)}{if !workspace.open, do: " · Closed"}
                    </small>
                  </button>
                </li>
              </ul>
              <button
                type="button"
                disabled={status.state != :ready or @busy}
                phx-click="browse-host"
                phx-value-id={host.id}
                class="secondary btn-sm add-ws-btn"
              >
                <.icon name="plus" class="icon" />
                <span>Add workspace</span>
              </button>
            </section>
          </div>
        </aside>

        <section class="workspace-content">
          <p :if={@notice} role="status" class="banner banner-info workspace-notice">{@notice}</p>
          <div :if={@browser} class="panel browser-panel" id="workspace-browser">
            <div class="pane-header">
              <div class="pane-title">
                <.icon name="folder" class="icon muted" />
                <h2>Choose a workspace folder</h2>
              </div>
              <button
                type="button"
                class="secondary btn-sm"
                phx-click="close-browser"
                disabled={@busy}
              >
                <.icon name="close" class="icon" />
                <span>Close</span>
              </button>
            </div>
            <div class="pane-body">
              <ul :if={@browser.root == nil} class="entry-list root-picker">
                <li :for={root <- @browser.roots}>
                  <button
                    type="button"
                    class="entry tree-dir"
                    phx-click="browse-root"
                    phx-value-root={root}
                  >
                    <.icon name="folder" class="icon tree-icon tree-icon-dir" />
                    <span>{root}</span>
                  </button>
                </li>
              </ul>
              <div :if={@browser.root} class="browser-dir">
                <div class="browser-bar">
                  <div class="path-crumb">
                    <code>{PathScope.join(@browser.root, @browser.relative)}</code>
                  </div>
                  <div class="actions">
                    <button
                      type="button"
                      class="secondary btn-sm"
                      disabled={@busy}
                      phx-click="browse-up"
                    >
                      <.icon name="up" class="icon" />
                      <span>Up</span>
                    </button>
                    <button
                      type="button"
                      class="btn-primary btn-sm"
                      phx-click="register"
                      disabled={@busy or is_nil(@listing)}
                    >
                      Register this folder
                    </button>
                  </div>
                </div>
                <p :if={@busy} role="status" class="banner banner-info">Working…</p>
                <div :if={@suggested} class="banner banner-warn suggested-box">
                  <p>Git worktree root <code>{@suggested}</code></p>
                  <div class="actions">
                    <button
                      type="button"
                      class="btn-primary btn-sm"
                      phx-click="register-repository"
                      disabled={@busy}
                    >
                      Register Git root
                    </button>
                    <button
                      type="button"
                      class="secondary btn-sm"
                      phx-click="register-folder"
                      disabled={@busy}
                    >
                      Register as plain folder
                    </button>
                  </div>
                </div>
                <ul :if={@listing} class="entry-list file-tree">
                  <li :for={item <- @listing.entries}>
                    <button
                      :if={item.type == :directory}
                      type="button"
                      class="entry tree-dir"
                      disabled={@busy}
                      phx-click="browse-folder"
                      phx-value-name={item.name}
                    >
                      <.icon name="folder" class="icon tree-icon tree-icon-dir" />
                      <span>{item.name}/</span>
                    </button>
                    <span :if={item.type != :directory} class="entry muted tree-other">
                      <.icon name="file" class="icon tree-icon" />
                      <span>{item.name}{if item.type == :symlink, do: " (symlink)"}</span>
                    </span>
                  </li>
                </ul>
                <p :if={@listing && @listing.truncated?} class="banner banner-warn">
                  Only the first 1,000 entries are shown.
                </p>
                <p :if={@listing && @listing.omitted > 0} class="banner banner-warn">
                  {@listing.omitted} filenames could not be displayed.
                </p>
              </div>
            </div>
          </div>

          <div :if={@active && !@browser} class="workspace-header" id="active-workspace">
            <div class="ws-header-main">
              <div class="ws-header-identity">
                <h2>{@active.label}</h2>
                <span class={"status-pill status-#{workspace_tone(@active, @snapshots)}"}>
                  {workspace_status(@active, @snapshots)}
                </span>
                <span class="badge badge-neutral">
                  {if @active.kind == :git, do: "Git worktree", else: "Plain folder"}
                </span>
              </div>
              <div class="ws-header-sub">
                <code class="workspace-location">{@active.root}</code>
                <time
                  :if={@snapshots[@active.id][:checked_at]}
                  class="workspace-checked muted"
                  datetime={DateTime.to_iso8601(@snapshots[@active.id].checked_at)}
                >
                  Checked {Calendar.strftime(@snapshots[@active.id].checked_at, "%H:%M:%S UTC")}
                </time>
              </div>
            </div>
            <div class="ws-header-controls">
              <div
                :if={@active.kind == :git}
                class="segmented"
                role="group"
                aria-label="Workspace mode"
              >
                <button
                  type="button"
                  class="secondary btn-sm"
                  phx-click="show-panel"
                  phx-value-panel="git"
                  aria-pressed={@panel == :git}
                >
                  <.icon name="branch" class="icon" />
                  <span>Source control</span>
                </button>
                <button
                  type="button"
                  class="secondary btn-sm"
                  phx-click="show-panel"
                  phx-value-panel="explorer"
                  aria-pressed={@panel == :explorer}
                >
                  <.icon name="folder" class="icon" />
                  <span>Explorer</span>
                </button>
              </div>
              <details class="workspace-settings" id={"workspace-settings-#{@active.id}"}>
                <summary class="secondary btn-sm settings-summary">
                  <.icon name="settings" class="icon" />
                  <span>Workspace settings</span>
                </summary>
                <div class="settings-popover">
                  <.form for={%{}} phx-submit="rename" class="form-stack">
                    <input type="hidden" name="_id" value={@active.id} />
                    <div class="field">
                      <label for="workspace-label">Workspace label</label>
                      <input
                        id="workspace-label"
                        name="label"
                        value={@active.label}
                        required
                        maxlength="120"
                      />
                    </div>
                    <button type="submit" class="btn-primary btn-sm">Rename</button>
                  </.form>
                  <div class="settings-divider"></div>
                  <div class="settings-actions">
                    <button
                      :for={
                        {event, label} <- [
                          {"up", "Move up"},
                          {"down", "Move down"},
                          {"close", "Close workspace"}
                        ]
                      }
                      type="button"
                      class="secondary btn-sm"
                      phx-click={event}
                      phx-value-id={@active.id}
                    >{label}</button>
                    <button
                      type="button"
                      class="secondary btn-sm"
                      phx-click="monitor"
                      phx-value-id={@active.id}
                    >
                      {if @active.monitor, do: "Stop monitoring", else: "Start monitoring"}
                    </button>
                    <button
                      type="button"
                      class="secondary btn-sm btn-danger"
                      phx-click="remove"
                      phx-value-id={@active.id}
                      data-confirm="Remove this workspace registration? The host folder will be kept."
                    >Remove workspace</button>
                  </div>
                </div>
              </details>
            </div>
          </div>

          <div :if={@active && !@browser} class="workspace-stage">
            <.live_component
              module={WorkpaneWeb.EditorPane}
              id="editor-pane"
              workspace={@active}
              snapshot={Map.get(@snapshots, @active.id, %{})}
              explorer?={@panel == :explorer or @active.kind == :folder}
              admin_token={@admin_token}
            />
            <div
              :if={@active.kind == :git && @panel == :git}
              class="review-layout"
            >
              <SourceControl.changes
                git={@git_status}
                snapshot={Map.get(@snapshots, @active.id, %{})}
                mutation={@mutation}
                commit_message={@commit_message}
                network_operation={@network_operation}
                branch_operation={@branch_operation}
                git_flow_status={@git_flow_status}
                git_flow_form={@git_flow_form}
              />
              <% git_result = result_for(@git_result, @active) %>
              <div class="review-stage">
                <p :if={@mutation} role="status" class="banner banner-info">
                  {mutation_progress(@mutation, @active, @workspaces)}
                </p>
                <div :if={git_result} role="status" id="git-result" class="panel git-result-card">
                  <p>{git_result.message}</p>
                  <pre :if={is_binary(git_result.detail) and git_result.detail != ""}>{git_result.detail}</pre>
                </div>
                <SourceControl.history
                  :if={@history}
                  history={@history}
                  selected_oid={if(@review && @review.kind == :commit, do: @review.oid)}
                />
                <SourceControl.diff
                  :if={@review}
                  review={@review}
                  mode={@diff_mode}
                  stale?={@snapshots[@active.id][:state] != :ready}
                />
                <div :if={!@review && !@history && !git_result} class="panel empty-stage">
                  <div class="empty-stage-inner">
                    <.icon name="branch" class="empty-icon" />
                    <h3>Select a file to inspect its diff</h3>
                    <p class="muted">
                      Choose any staged, modified, or untracked file from Source control, or switch to Explorer to edit files directly.
                    </p>
                  </div>
                </div>
              </div>
            </div>
          </div>

          <div :if={!@active && !@browser && @workspaces != []} class="panel empty-stage">
            <div class="empty-stage-inner">
              <.icon name="logo" class="empty-icon" />
              <h3>Select a workspace to open it.</h3>
              <p class="muted">
                Pick a workspace from the sidebar to review Git changes or edit files.
              </p>
            </div>
          </div>
          <div :if={!@active && !@browser && @workspaces == []} class="panel empty-stage">
            <div class="empty-stage-inner">
              <.icon name="folder" class="empty-icon" />
              <h3>Welcome to Workpane</h3>
              <p class="muted">
                Connect a local or SSH host from <.link navigate={~p"/hosts"}>host settings</.link>, then register a folder from the sidebar.
              </p>
            </div>
          </div>
        </section>
      </main>
      <footer class="statusbar">
        <div class="statusbar-left">
          <span :if={@active} class="status-item">
            <span
              class={"status-dot status-#{workspace_tone(@active, @snapshots)}"}
              aria-hidden="true"
            ></span>
            <span>{@active.label}</span>
          </span>
          <span :if={@active && @snapshots[@active.id][:git]} class="status-item">
            <.icon name="branch" class="icon-xs" />
            <span>{SourceControl.branch(@snapshots[@active.id].git)}</span>
          </span>
          <span :if={!@active} class="status-item muted">No active workspace</span>
        </div>
        <div class="statusbar-right muted">
          <span class="status-item"><kbd>⌘P</kbd> Search</span>
          <span class="status-item"><kbd>⌘S</kbd> Save</span>
          <span class="status-item"><kbd>⌥Z</kbd> Wrap</span>
        </div>
      </footer>
    </div>
    """
  end

  defp refresh_catalog(socket) do
    workspaces = Workspaces.list()
    snapshots = Map.new(workspaces, &{&1.id, WorkspaceServer.snapshot(&1.id)})
    active = resolve_active(workspaces, socket.assigns[:selected_id])

    if connected?(socket) do
      Workpane.Viewers.focus(active && active.id)
    end

    socket =
      if active_id(active) != active_id(socket.assigns.active) do
        socket
        |> cancel_async(:review)
        |> cancel_async(:history)
        |> cancel_async(:git_flow_status)
        |> assign(
          review: nil,
          review_loading?: false,
          history: nil,
          network_operation: "fetch",
          branch_operation: "switch",
          git_flow_status: :unknown,
          git_flow_form: %{operation: nil, name: "", tag_mode: "default", retention: "remove"}
        )
        |> load_preferences(active)
      else
        socket
      end

    assign(socket,
      workspaces: workspaces,
      active: active,
      snapshots: snapshots,
      git_status: if(active, do: WorkspaceServer.git_status(active.id))
    )
    |> refresh_hosts()
    |> then(fn socket ->
      if connected?(socket),
        do: socket |> restore_review() |> maybe_check_git_flow(),
        else: socket
    end)
  end

  defp maybe_check_git_flow(%{assigns: %{git_flow_status: :unknown}} = socket),
    do: check_git_flow(socket)

  defp maybe_check_git_flow(socket), do: socket

  defp check_git_flow(%{assigns: %{active: %{kind: :git} = workspace}} = socket) do
    if socket.assigns.snapshots[workspace.id][:state] == :ready do
      socket
      |> cancel_async(:git_flow_status)
      |> assign(:git_flow_status, :loading)
      |> start_async(:git_flow_status, fn ->
        with {:ok, host, generation} <- Workspaces.backend(workspace) do
          current_result(workspace, generation, Flow.status(host, workspace.root))
        end
      end)
    else
      socket
    end
  end

  defp check_git_flow(socket), do: socket

  defp mutate(
         %{assigns: %{active: %{kind: :git} = workspace, git_status: git, mutation: nil}} = socket,
         request
       )
       when not is_nil(git) do
    if socket.assigns.snapshots[workspace.id][:state] == :ready do
      socket
      |> assign(mutation: {elem(request, 0), workspace.id, request}, git_result: nil)
      |> start_async(:mutation, fn -> Workspaces.mutate(workspace, request, git) end)
    else
      assign(socket, :git_result, %{
        workspace_id: workspace.id,
        message: "Refresh the workspace before making changes.",
        detail: nil
      })
    end
  end

  defp mutate(socket, _), do: socket

  defp result_for(%{workspace_id: id} = result, %{id: id}), do: result
  defp result_for(_, _), do: nil

  defp mutation_progress({operation, id, _}, %{id: id}, _workspaces),
    do: mutation_title(operation) <> " in progress…"

  defp mutation_progress({operation, id, _}, _active, workspaces) do
    label =
      case Enum.find(workspaces, &(&1.id == id)) do
        nil -> "another workspace"
        workspace -> workspace.label
      end

    "#{mutation_title(operation)} in progress in #{label}…"
  end

  defp mutation_title(:stage), do: "Stage"
  defp mutation_title(:unstage), do: "Unstage"
  defp mutation_title(:create_branch), do: "Branch creation"
  defp mutation_title(:switch), do: "Branch switch"
  defp mutation_title(:git_flow), do: "Git Flow operation"
  defp mutation_title(operation), do: operation |> Atom.to_string() |> String.capitalize()

  defp mutation_result_message(
         %Error{code: :git_failed, detail: detail},
         {:git_flow, _, {:git_flow, "finish", topic, _, %{tag: "default"}}}
       )
       when topic in ~w(release hotfix) and is_binary(detail) do
    if detail =~ ~r/\btag\b[^\n]*\balready exists\b/i do
      "Git Flow found an existing tag. Verify it points to the intended commit before retrying with Skip tag creation."
    else
      mutation_error(:git_failed)
    end
  end

  defp mutation_result_message(error, _), do: mutation_error(error.code)

  defp mutation_error(:conflict),
    do:
      "The workspace changed or is not in the required state. Review the current status before trying again."

  defp mutation_error(:outcome_unknown),
    do:
      "The connection interrupted a Git operation. Its outcome is unknown. Review the refreshed state before trying again."

  defp mutation_error(:busy), do: "Another operation is in progress for this repository."

  defp mutation_error(:invalid_input),
    do: "Check the commit message, configured remote name, or branch name."

  defp mutation_error(:disconnected), do: "The workspace is disconnected or stale."
  defp mutation_error(_), do: "Git operation failed."

  defp load_preferences(socket, nil),
    do: assign(socket, panel: :git, commit_message: "", restore_review: nil)

  defp load_preferences(socket, workspace) do
    view = Sessions.view(workspace.id)

    assign(socket,
      panel: view.panel,
      commit_message: view.commit_message,
      diff_mode: view.diff_mode,
      restore_review: view
    )
  end

  defp active_id(nil), do: nil
  defp active_id(workspace), do: workspace.id

  defp diff_side("staged"), do: :staged
  defp diff_side("unstaged"), do: :unstaged
  defp diff_side("untracked"), do: :untracked
  defp diff_side("conflict"), do: :conflict
  defp diff_side(_), do: nil

  defp restore_review(
         %{assigns: %{restore_review: %{review_commit: oid}, active: %{kind: :git}}} = socket
       )
       when is_binary(oid) do
    open_review(socket, %{kind: :commit, oid: oid, title: "Commit #{String.slice(oid, 0, 8)}"})
  end

  defp restore_review(
         %{assigns: %{restore_review: %{review_path: path, review_side: side}, git_status: git}} =
           socket
       )
       when is_binary(path) and not is_nil(git) and not is_nil(side) do
    case Enum.find(SourceControl.entries(git, side), &(&1.path == path and &1.supported?)) do
      nil -> assign(socket, :restore_review, nil)
      entry -> open_review(socket, %{kind: :file, entry: entry, side: side, title: path})
    end
  end

  defp restore_review(socket), do: socket

  defp open_review(socket, request) do
    Sessions.review(socket.assigns.active.id, request)

    socket
    |> cancel_async(:review)
    |> assign(
      review: Map.put(request, :status, :loading),
      restore_review: nil,
      review_loading?: false
    )
    |> run_review(request)
  end

  defp refresh_review(%{assigns: %{review_loading?: true}} = socket, _previous_git), do: socket

  defp refresh_review(
         %{assigns: %{review: %{kind: :file} = review, git_status: git}} = socket,
         previous_git
       )
       when not is_nil(git) do
    case Enum.find(SourceControl.entries(git, review.side), &(&1.path == review.entry.path)) do
      nil ->
        assign(
          socket,
          :review,
          Map.merge(review, %{
            status: :ready,
            diff: %{state: :text, lines: [], additions: 0, deletions: 0}
          })
        )

      entry ->
        staged_unchanged? =
          review.side == :staged and review.status == :ready and entry == review.entry and
            not is_nil(previous_git) and previous_git.head == git.head

        if staged_unchanged?,
          do: socket,
          else: run_review(socket, %{review | entry: entry})
    end
  end

  defp refresh_review(socket, _previous_git), do: socket

  defp run_review(socket, request) do
    workspace = socket.assigns.active

    socket
    |> assign(:review_loading?, true)
    |> start_async(:review, fn ->
      with {:ok, host, generation} <- Workspaces.backend(workspace) do
        result =
          case request do
            %{kind: :file, entry: entry, side: side} ->
              Git.Diff.file(host, workspace.root, entry, side)

            %{kind: :commit, oid: oid} ->
              Git.Diff.commit(host, workspace.root, oid)
          end

        current_result(workspace, generation, result)
      end
    end)
  end

  defp refresh_history(
         %{
           assigns: %{
             history: %{status: status, position: previous_position, offset: offset},
             git_status: %{head: head, branch: branch}
           }
         } = socket
       )
       when status != :loading and ({head, branch} != previous_position or status == :error),
       do: load_history(socket, offset)

  defp refresh_history(socket), do: socket

  defp reload_history(
         %{assigns: %{active: %{id: id}, history: %{offset: offset}}} = socket,
         id
       ),
       do: load_history(socket, offset)

  defp reload_history(socket, _), do: socket

  defp load_history(%{assigns: %{active: %{kind: :git} = workspace}} = socket, offset)
       when offset in 0..10_000 do
    page =
      case socket.assigns.history do
        %{offset: ^offset} = history -> history
        _ -> %{items: [], lanes: 0, has_older?: false}
      end

    git_status = socket.assigns.git_status

    socket
    |> cancel_async(:history)
    |> assign(
      :history,
      Map.merge(page, %{
        status: :loading,
        offset: offset,
        position: git_status && {git_status.head, git_status.branch}
      })
    )
    |> start_async(:history, fn ->
      with {:ok, host, generation} <- Workspaces.backend(workspace) do
        current_result(workspace, generation, History.graph(host, workspace.root, offset))
      end
    end)
  end

  defp load_history(socket, _), do: socket

  defp current_result(workspace, generation, result) do
    case HostConnection.backend(workspace.host_id) do
      {:ok, _, _, _, ^generation} -> result
      _ -> Error.result(:disconnected)
    end
  end

  defp refresh_hosts(socket) do
    hosts = Hosts.list()

    assign(socket,
      hosts: hosts,
      host_statuses: Map.new(hosts, &{&1.id, HostConnection.status(&1.id)})
    )
  end

  defp browse(socket, browser) do
    socket
    |> cancel_async(:browse)
    |> assign(browser: browser, listing: nil, busy: true, suggested: nil, notice: nil)
    |> start_async(:browse, fn ->
      with {:ok, host, roots, _, generation} <- HostConnection.backend(browser.host_id),
           true <- browser.root in roots,
           {:ok, listing} <- Files.list_dir(host, browser.root, browser.relative),
           {:ok, _, _, _, ^generation} <- HostConnection.backend(browser.host_id) do
        {:ok, listing}
      else
        false -> Error.result(:outside_root)
        {:ok, _, _, _, _} -> Error.result(:disconnected)
        error -> error
      end
    end)
  end

  defp register(socket, browser, mode) do
    socket
    |> assign(busy: true, notice: nil)
    |> start_async(:register, fn ->
      Workspaces.register(browser.host_id, browser.root, browser.relative, mode)
    end)
  end

  defp workspace_by_id(id) do
    if id = parse_id(id), do: Workspaces.get(id)
  end

  defp parse_id(value) do
    case Integer.parse(value) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  defp resolve_active(workspaces, id) when is_integer(id) do
    Enum.find(workspaces, &(&1.id == id and &1.open))
  end

  defp resolve_active(workspaces, _nil) do
    case Workspaces.active() do
      %{id: id} -> Enum.find(workspaces, &(&1.id == id))
      _ -> nil
    end
  end

  defp update_workspace(socket, workspace, "select") do
    case Workspaces.select(workspace) do
      {:ok, selected} ->
        socket
        |> assign(:notice, nil)
        |> push_patch(to: ~p"/workspaces/#{selected.id}")

      other ->
        persist(socket, other)
    end
  end

  defp update_workspace(socket, workspace, "close") do
    case Workspaces.update(workspace, %{open: false}) do
      {:ok, _} ->
        socket = assign(socket, :notice, nil)

        if socket.assigns[:selected_id] == workspace.id,
          do: push_patch(socket, to: ~p"/"),
          else: maybe_refresh_catalog(socket)

      other ->
        persist(socket, other)
    end
  end

  defp update_workspace(socket, workspace, "monitor"),
    do: persist(socket, Workspaces.update(workspace, %{monitor: not workspace.monitor}))

  defp update_workspace(socket, workspace, "remove") do
    case Workspaces.remove(workspace) do
      {:ok, _} ->
        socket = assign(socket, :notice, nil)

        if socket.assigns[:selected_id] == workspace.id,
          do: push_patch(socket, to: ~p"/"),
          else: maybe_refresh_catalog(socket)

      other ->
        persist(socket, other)
    end
  end

  defp update_workspace(socket, workspace, "up"),
    do: persist(socket, Workspaces.move(workspace, :up))

  defp update_workspace(socket, workspace, "down"),
    do: persist(socket, Workspaces.move(workspace, :down))

  defp persist(socket, {:ok, _}), do: socket |> assign(:notice, nil) |> maybe_refresh_catalog()

  defp persist(socket, {:error, %Error{code: :conflict}}),
    do:
      assign(
        socket,
        :notice,
        "This workspace contains saved drafts. Review or discard them before removal."
      )

  defp persist(socket, _), do: assign(socket, :notice, "The workspace could not be updated.")

  defp maybe_refresh_catalog(socket) do
    # Connected sockets receive the {:workspace_catalog, _} PubSub broadcast immediately.
    if connected?(socket), do: socket, else: refresh_catalog(socket)
  end

  defp workspace_status(%{monitor: false}, _), do: "Monitoring paused"

  defp workspace_status(%{id: id}, snapshots) do
    case snapshots[id] do
      %{state: :ready} -> "Ready"
      _ -> "Stale"
    end
  end

  defp workspace_tone(%{monitor: false}, _), do: "muted"

  defp workspace_tone(%{id: id}, snapshots) do
    case snapshots[id] do
      %{state: :ready} -> "ready"
      _ -> "warn"
    end
  end

  defp error_text(:outside_root), do: "That folder is outside the allowed roots."
  defp error_text(:permission_denied), do: "Permission denied for this folder."
  defp error_text(:not_found), do: "The folder is unavailable."
  defp error_text(:disconnected), do: "The host is disconnected."
  defp error_text(:busy), do: "The host is busy. Try again."
  defp error_text(:git_failed), do: "Git could not inspect this folder."
  defp error_text(_), do: "The folder could not be opened."
end
