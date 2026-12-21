defmodule WorkpaneWeb.HostsLive do
  use WorkpaneWeb, :live_view

  alias Workpane.{HostConnection, Hosts}
  alias Workpane.Hosts.Host
  import WorkpaneWeb.Icons

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Workpane.Viewers.register()
      Phoenix.PubSub.subscribe(Workpane.PubSub, HostConnection.topic())
    end

    {:ok,
     socket
     |> assign(editing: nil, form: nil, roots_text: "", notice: nil)
     |> refresh_hosts()
     |> edit(%Host{type: :local, roots: Hosts.local_roots()})}
  end

  @impl true
  def handle_event("new", %{"type" => "local"}, socket),
    do: {:noreply, edit(socket, %Host{type: :local, roots: Hosts.local_roots()})}

  def handle_event("new", %{"type" => "ssh"}, socket),
    do: {:noreply, edit(socket, %Host{type: :ssh})}

  def handle_event("edit", %{"id" => id}, socket) do
    case id |> parse_id() |> find_host(socket.assigns.hosts) do
      nil -> {:noreply, assign(socket, :notice, "This host is unavailable.")}
      host -> {:noreply, edit(socket, host)}
    end
  end

  def handle_event("save", %{"host" => params}, socket) do
    host = socket.assigns.editing
    roots_text = Map.get(params, "roots_text", "")
    roots = String.split(roots_text, ~r/\r?\n/, trim: true)
    attrs = params |> Map.put("type", Atom.to_string(host.type)) |> Map.put("roots", roots)
    result = if host.id, do: Hosts.update(host, attrs), else: Hosts.create(attrs)

    case result do
      {:ok, saved} ->
        {:noreply, socket |> refresh_hosts() |> edit(saved) |> assign(:notice, "Host saved.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset, as: :host), roots_text: roots_text)}
    end
  end

  def handle_event("retry", %{"id" => id}, socket) do
    if host = find_host(parse_id(id), socket.assigns.hosts), do: HostConnection.retry(host.id)
    {:noreply, assign(socket, :notice, nil)}
  end

  def handle_event("delete", %{"id" => id}, socket) do
    case id |> parse_id() |> find_host(socket.assigns.hosts) do
      nil ->
        {:noreply, assign(socket, :notice, "This host is unavailable.")}

      host ->
        case Hosts.delete(host) do
          {:ok, _} ->
            socket = refresh_hosts(socket)

            socket =
              if socket.assigns.editing && socket.assigns.editing.id == host.id,
                do: edit(socket, %Host{type: :local, roots: Hosts.local_roots()}),
                else: socket

            {:noreply, assign(socket, :notice, "Host removed.")}

          {:error, %Workpane.Backend.Error{code: :conflict}} ->
            {:noreply,
             assign(
               socket,
               :notice,
               "Remove all workspaces registered on this host before removing it."
             )}

          {:error, _} ->
            {:noreply, assign(socket, :notice, "This host could not be removed.")}
        end
    end
  end

  def handle_event("approve", %{"_id" => id, "fingerprint" => fingerprint}, socket) do
    result = HostConnection.approve(parse_id(id), String.trim(fingerprint))

    notice =
      if result == :ok,
        do: "Key approved. Verifying connection.",
        else: "Fingerprint approval failed. Check the current key and try again."

    {:noreply, assign(socket, :notice, notice)}
  end

  @impl true
  def handle_info({:host_changed, _}, socket),
    do: {:noreply, refresh_hosts(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="app-shell hosts-shell">
      <header class="topbar">
        <div class="topbar-left">
          <.link navigate={~p"/"} class="brand">
            <.icon name="logo" class="brand-mark" />
            <span>Workpane</span>
          </.link>
          <span class="topbar-sep" aria-hidden="true">/</span>
          <span class="topbar-crumb">Hosts</span>
        </div>
        <nav class="topbar-right" aria-label="Primary">
          <.link navigate={~p"/"} class="nav-pill">
            <.icon name="folder" class="icon" />
            <span>Workspaces</span>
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
        </nav>
      </header>
      <main class="catalog">
        <section class="catalog-list-col">
          <div class="section-header">
            <div>
              <h1>Hosts</h1>
              <p class="muted">Manage local filesystem roots and SSH development hosts.</p>
            </div>
            <div class="actions">
              <button type="button" class="secondary" phx-click="new" phx-value-type="local">
                <.icon name="plus" class="icon" />
                <span>Add local host</span>
              </button>
              <button type="button" phx-click="new" phx-value-type="ssh">
                <.icon name="server" class="icon" />
                <span>Add SSH host</span>
              </button>
            </div>
          </div>
          <div :if={@hosts == []} class="empty-card">
            <.icon name="server" class="empty-icon" />
            <p>No hosts have been added.</p>
            <p class="muted">Create a local or SSH host profile to start registering workspaces.</p>
          </div>
          <ul class="host-list">
            <li
              :for={host <- @hosts}
              id={"host-#{host.id}"}
              class={"host-card #{if @editing && @editing.id == host.id, do: "is-selected"}"}
            >
              <% status = Map.fetch!(@host_statuses, host.id) %>
              <div class="row-title">
                <div class="host-card-title">
                  <span class={"status-dot status-#{status_tone(status.state)}"} aria-hidden="true"></span>
                  <strong>{host.label}</strong>
                  <span class="badge badge-neutral">{if host.type == :ssh, do: "SSH", else: "Local"}</span>
                </div>
                <span class={"status-pill status-#{status_tone(status.state)}"}>{status_text(
                  status.state
                )}</span>
              </div>
              <p :if={host.type == :ssh} class="host-endpoint">
                <code>{host.username}@{host.hostname}:{host.port}</code>
              </p>
              <p :if={status[:capabilities]} class="host-caps muted">
                <span class="cap-tag">{status.capabilities.git || "Git unavailable"}</span>
                <span class="cap-tag">
                  {if status.capabilities.search?, do: "Search available", else: "Search unavailable"}
                </span>
              </p>
              <div class="actions host-card-actions">
                <button type="button" class="secondary btn-sm" phx-click="edit" phx-value-id={host.id}>
                  Edit
                </button>
                <button
                  type="button"
                  class="secondary btn-sm"
                  phx-click="retry"
                  phx-value-id={host.id}
                >
                  <.icon name="refresh" class="icon" />
                  <span>Test connection</span>
                </button>
                <button
                  type="button"
                  class="secondary btn-sm btn-danger"
                  phx-click="delete"
                  phx-value-id={host.id}
                  data-confirm="Remove this host profile?"
                >
                  Remove
                </button>
              </div>
              <.form
                :if={status[:candidate]}
                for={%{}}
                phx-submit="approve"
                id={"approve-#{host.id}"}
                class="trust-card"
              >
                <input type="hidden" name="_id" value={host.id} />
                <div class="trust-card-title">
                  <.icon name="lock" class="icon" />
                  <strong>Host key verification</strong>
                </div>
                <p>Compare the presented key with a trusted source before approving it.</p>
                <p class="fingerprint-box">
                  <code>{status.candidate.algorithm} {status.candidate.fingerprint}</code>
                </p>
                <div class="field">
                  <label for={"fingerprint-#{host.id}"}>Verified fingerprint</label>
                  <input id={"fingerprint-#{host.id}"} name="fingerprint" required spellcheck="false" />
                </div>
                <button type="submit">Approve key</button>
              </.form>
            </li>
          </ul>
        </section>
        <section class="panel host-editor-panel">
          <div class="panel-header">
            <h2>
              {if @editing.id,
                do: "Edit host",
                else: if(@editing.type == :ssh, do: "New SSH host", else: "New local host")}
            </h2>
            <span class="badge badge-neutral">
              {if @editing.type == :ssh, do: "SSH", else: "Local"}
            </span>
          </div>
          <p :if={@notice} role="status" class="banner banner-info">{@notice}</p>
          <.form for={@form} id="host-form" phx-submit="save" class="form-stack">
            <.field field={@form[:label]} label="Label" required />
            <div :if={@editing.type == :ssh} class="form-grid">
              <.field field={@form[:hostname]} label="Hostname" required />
              <div class="form-row-2">
                <.field field={@form[:port]} label="SSH port" type="number" required />
                <.field field={@form[:username]} label="SSH username" required />
              </div>
              <div class="field">
                <label for={@form[:auth_mode].id}>Authentication</label>
                <select id={@form[:auth_mode].id} name={@form[:auth_mode].name}>
                  {Phoenix.HTML.Form.options_for_select(
                    [{"Dedicated Ed25519 key", "directory"}, {"SSH authentication agent", "agent"}],
                    to_string(@form[:auth_mode].value)
                  )}
                </select>
              </div>
              <.field field={@form[:credential_ref]} label="Credential directory name" />
            </div>
            <div class="field">
              <label for="host-roots">Allowed roots, one absolute path per line</label>
              <textarea id="host-roots" name="host[roots_text]" rows="4" required>{@roots_text}</textarea>
              <.errors field={@form[:roots]} />
            </div>
            <button type="submit" class="btn-primary">Save host</button>
          </.form>
        </section>
      </main>
    </div>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true
  attr :label, :string, required: true
  attr :type, :string, default: "text"
  attr :required, :boolean, default: false

  defp field(assigns) do
    ~H"""
    <div class="field">
      <label for={@field.id}>{@label}</label>
      <input id={@field.id} name={@field.name} value={@field.value} type={@type} required={@required} />
      <.errors field={@field} />
    </div>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true

  defp errors(assigns) do
    ~H"""
    <p :for={{error, opts} <- @field.errors} role="alert">
      {Enum.reduce(opts, error, fn {key, value}, text ->
        String.replace(text, "%{#{key}}", to_string(value))
      end)}
    </p>
    """
  end

  defp refresh_hosts(socket) do
    hosts = Hosts.list()

    assign(socket,
      hosts: hosts,
      host_statuses: Map.new(hosts, &{&1.id, HostConnection.status(&1.id)})
    )
  end

  defp edit(socket, host),
    do:
      assign(socket,
        editing: host,
        form: to_form(Hosts.change(host), as: :host),
        roots_text: Enum.join(host.roots, "\n"),
        notice: nil
      )

  defp find_host(id, hosts), do: Enum.find(hosts, &(&1.id == id))

  defp parse_id(id) do
    case Integer.parse(id) do
      {id, ""} when id > 0 -> id
      _ -> nil
    end
  end

  def status_tone(:ready), do: "ready"
  def status_tone(:connecting), do: "warn"
  def status_tone(:retrying), do: "warn"
  def status_tone(:untrusted_host), do: "warn"
  def status_tone(:host_key_changed), do: "danger"
  def status_tone(:authentication_failed), do: "danger"
  def status_tone(:permission_denied), do: "danger"
  def status_tone(:outside_root), do: "danger"
  def status_tone(:unsupported), do: "danger"
  def status_tone(_), do: "muted"

  def status_text(:ready), do: "Ready"
  def status_text(:connecting), do: "Connecting"
  def status_text(:retrying), do: "Disconnected · retrying"
  def status_text(:untrusted_host), do: "Key approval required"
  def status_text(:host_key_changed), do: "Host key changed"
  def status_text(:authentication_failed), do: "Authentication failed"
  def status_text(:permission_denied), do: "Credential or root unavailable"
  def status_text(:outside_root), do: "Outside configured roots"
  def status_text(:unsupported), do: "Required host capability unavailable"
  def status_text(_), do: "Disconnected"
end
