defmodule WorkpaneWeb.SourceControl do
  use WorkpaneWeb, :html
  import WorkpaneWeb.Icons

  attr :git, :any, required: true
  attr :snapshot, :map, required: true

  attr :mutation, :any, required: true
  attr :commit_message, :string, required: true
  attr :network_operation, :string, required: true
  attr :branch_operation, :string, required: true
  attr :git_flow_status, :any, required: true
  attr :git_flow_form, :map, required: true

  def changes(assigns) do
    ~H"""
    <section class="panel source-control" aria-label="Source control">
      <div class="pane-header">
        <div class="pane-title">
          <h2>Source control</h2>
        </div>
        <button
          type="button"
          class="secondary btn-sm"
          phx-click="refresh-workspace"
          title="Refresh Git status"
        >
          <.icon name="refresh" class="icon" />
          <span>Refresh</span>
        </button>
      </div>
      <div class="pane-body">
        <p :if={is_nil(@git)} class="muted empty-hint">Git status is unavailable.</p>
        <div :if={@git} class="sc-stack">
          <% ready = @snapshot[:state] == :ready && is_nil(@mutation) %>
          <div class="branch-bar">
            <span class="branch-name">
              <.icon name="branch" class="icon" />
              <strong>{branch(@git)}</strong>
            </span>
            <span :if={@git.upstream} class="upstream-pill" title={@git.upstream}>
              <span class="upstream-name">{@git.upstream}</span>
              <.upstream_counts git={@git} />
            </span>
          </div>
          <p :if={@snapshot[:state] == :stale} role="status" class="banner banner-warn">
            Last known status · stale
          </p>
          <% autostage? = @git.staged == 0 and (@git.unstaged > 0 or @git.untracked > 0) %>
          <% push_target =
            if @git.staged == 0 and @git.unstaged == 0 and @git.untracked == 0 and
                 @git.conflicted == 0 and @git.state == :attached and @git.ahead > 0,
               do: upstream_target(@git) %>
          <.form
            for={%{}}
            id="commit-form"
            phx-submit="commit"
            phx-change="commit-message"
            class="commit-box"
          >
            <label for="commit-message" class="sr-only">Commit message</label>
            <textarea
              id="commit-message"
              name="message"
              phx-debounce="500"
              rows="3"
              maxlength="16384"
              placeholder={
                if autostage?,
                  do: "Commit message (will stage all changes)…",
                  else: "Commit message for staged index…"
              }
              required
            >{@commit_message}</textarea>
            <button
              :if={push_target}
              type="button"
              class="btn-primary btn-block"
              phx-click="mutate-network"
              phx-value-operation="push"
              phx-value-remote={elem(push_target, 0)}
              phx-value-branch={elem(push_target, 1)}
              disabled={!ready}
            >
              Push ↑{@git.ahead}
            </button>
            <button
              :if={is_nil(push_target)}
              type="submit"
              class="btn-primary btn-block"
              disabled={!ready or (@git.staged == 0 and not autostage?) or @git.conflicted > 0}
            >
              {if autostage?, do: "Stage all & commit", else: "Commit current index"}
            </button>
          </.form>
          <div class="sc-sections">
            <.files title="Staged" side="staged" items={entries(@git, :staged)} ready?={ready} />
            <.files title="Changes" side="unstaged" items={entries(@git, :unstaged)} ready?={ready} />
            <.files
              title="Untracked"
              side="untracked"
              items={entries(@git, :untracked)}
              ready?={ready}
            />
            <.files title="Conflicts" side="conflict" items={entries(@git, :conflict)} ready?={false} />
          </div>
          <div class="sc-tools">
            <details id="remote-operations" class="accordion">
              <summary>Remote operations</summary>
              <% {default_remote, default_remote_branch} = remote_defaults(@git) %>
              <.form for={%{}} id="network-form" phx-submit="mutate-network" class="form-stack">
                <div class="field">
                  <label for="network-operation">Operation</label>
                  <select
                    id="network-operation"
                    name="operation"
                    phx-change="select-network-operation"
                  >
                    <option value="fetch" selected={@network_operation == "fetch"}>Fetch</option>
                    <option value="pull" selected={@network_operation == "pull"}>
                      Pull (fast-forward only)
                    </option>
                    <option value="push" selected={@network_operation == "push"}>Push</option>
                  </select>
                </div>
                <div class="field">
                  <label for="network-remote">Remote</label>
                  <input
                    id="network-remote"
                    name="remote"
                    value={default_remote}
                    required
                    maxlength="200"
                  />
                </div>
                <div class="field">
                  <label for="network-branch">Remote branch for pull or push</label>
                  <input
                    id="network-branch"
                    name="branch"
                    value={default_remote_branch}
                    maxlength="200"
                  />
                </div>
                <button type="submit" class="btn-primary btn-sm" disabled={!ready}>
                  Run remote operation
                </button>
              </.form>
            </details>
            <details id="branch-operations" class="accordion">
              <summary>Branches</summary>
              <.form for={%{}} id="branch-form" phx-submit="mutate-branch" class="form-stack">
                <div class="field">
                  <label for="branch-operation">Operation</label>
                  <select id="branch-operation" name="operation" phx-change="select-branch-operation">
                    <option value="switch" selected={@branch_operation == "switch"}>
                      Switch branch
                    </option>
                    <option value="create" selected={@branch_operation == "create"}>
                      Create and switch
                    </option>
                    <option
                      value="merge"
                      selected={@branch_operation == "merge"}
                      disabled={@git.state != :attached}
                    >
                      Merge into current branch
                    </option>
                  </select>
                </div>
                <div class="field">
                  <label for="branch-name">Branch name</label>
                  <input
                    id="branch-name"
                    name="branch"
                    required
                    maxlength="200"
                    placeholder="feature/name"
                  />
                </div>
                <button
                  type="submit"
                  class="btn-primary btn-sm"
                  disabled={
                    !ready or @git.entries != [] or
                      (@branch_operation == "merge" and @git.state != :attached)
                  }
                >
                  Run branch operation
                </button>
              </.form>
            </details>
            <.git_flow
              status={@git_flow_status}
              form={@git_flow_form}
              ready?={ready}
              clean?={@git.entries == [] and @git.state == :attached}
            />
          </div>
        </div>
        <button
          type="button"
          class="secondary btn-block history-trigger"
          phx-click="history"
          disabled={@snapshot[:state] != :ready}
        >
          <.icon name="history" class="icon" />
          <span>Branch graph</span>
        </button>
      </div>
    </section>
    """
  end

  attr :status, :any, required: true
  attr :form, :map, required: true
  attr :ready?, :boolean, required: true
  attr :clean?, :boolean, required: true

  defp git_flow(assigns) do
    ~H"""
    <details id="git-flow-operations" class="accordion">
      <summary>Git Flow</summary>
      <%= case @status do %>
        <% {:ready, _edition, topics} when map_size(topics) > 0 -> %>
          <% operations =
            for topic <- ~w(feature release hotfix),
                Map.has_key?(topics, topic),
                action <- ~w(start finish) do
              {"#{String.capitalize(action)} #{topic}", "#{action}-#{topic}"}
            end %>
          <% selected = @form.operation || elem(hd(operations), 1) %>
          <.form
            for={%{}}
            id="git-flow-form"
            phx-change="change-git-flow"
            phx-submit="mutate-git-flow"
            class="form-stack"
          >
            <div class="field">
              <label for="git-flow-operation">Operation</label>
              <select id="git-flow-operation" name="operation">
                {Phoenix.HTML.Form.options_for_select(operations, selected)}
              </select>
            </div>
            <div class="field">
              <label for="git-flow-name">Name without branch prefix</label>
              <input id="git-flow-name" name="name" value={@form.name} required maxlength="200" />
            </div>
            <div :if={selected in ~w(finish-release finish-hotfix)} class="field">
              <label for="git-flow-tag-mode">Tag</label>
              <select id="git-flow-tag-mode" name="tag_mode">
                <option value="default" selected={@form.tag_mode == "default"}>
                  Use repository settings
                </option>
                <option value="skip" selected={@form.tag_mode == "skip"}>Skip tag creation</option>
              </select>
            </div>
            <div :if={String.starts_with?(selected, "finish-")} class="field">
              <label for="git-flow-retention">Local topic branch after finish</label>
              <select id="git-flow-retention" name="retention">
                <option value="remove" selected={@form.retention == "remove"}>Remove</option>
                <option value="keep" selected={@form.retention == "keep"}>Keep</option>
              </select>
            </div>
            <p :if={!@clean?} class="muted">
              Switch to a branch with a clean worktree to run Git Flow.
            </p>
            <button type="submit" class="btn-primary btn-sm" disabled={!@ready? or !@clean?}>
              Run Git Flow operation
            </button>
          </.form>
        <% status -> %>
          <div class="git-flow-status form-stack">
            <p role="status" class="muted">{git_flow_status_text(status)}</p>
            <button
              :if={status not in [:unknown, :loading]}
              type="button"
              class="secondary btn-sm"
              phx-click="check-git-flow"
              disabled={!@ready?}
            >
              Recheck Git Flow
            </button>
          </div>
      <% end %>
    </details>
    """
  end

  defp git_flow_status_text(status) when status in [:unknown, :loading], do: "Checking Git Flow…"
  defp git_flow_status_text(:missing), do: "git flow is not installed on this host."

  defp git_flow_status_text(:unconfigured),
    do: "Run git flow init in this repository, then recheck."

  defp git_flow_status_text(:unsupported),
    do: "This Git Flow edition is unsupported. Use AVH or git-flow-next."

  defp git_flow_status_text(:error), do: "Git Flow availability could not be checked."

  defp git_flow_status_text({:ready, _, _}),
    do: "No feature, release, or hotfix types are configured."

  attr :title, :string, required: true
  attr :side, :string, required: true
  attr :items, :list, required: true
  attr :ready?, :boolean, required: true

  defp files(assigns) do
    ~H"""
    <section aria-label={@title} class={"sc-group sc-group-#{@side}"}>
      <div class="sc-group-header">
        <h3>{@title}</h3>
        <span class={"count-pill count-#{@side}"}>{length(@items)}</span>
      </div>
      <ul :if={@items != []} class="entry-list">
        <li :for={item <- @items} class="change-row">
          <button
            :if={item.supported?}
            type="button"
            class="entry change-entry"
            phx-click="review-file"
            phx-value-path={item.path}
            phx-value-side={@side}
          >
            <span class="change-path">{format_path(item)}</span>
            <small class={"git-badge git-badge-#{badge_tone(marker(item, @side), @side)}"}>
              {marker(item, @side)}
            </small>
          </button>
          <span :if={!item.supported?} class="entry muted">Filename encoding or path unsupported</span>
          <button
            :if={item.supported? and @side != "conflict"}
            type="button"
            class="secondary change-action"
            phx-click="mutate-file"
            phx-value-path={item.path}
            phx-value-side={@side}
            disabled={!@ready?}
            aria-label={"#{if(@side == "staged", do: "Unstage", else: "Stage")} #{item.path}"}
          >
            {if @side == "staged", do: "Unstage", else: "Stage"}
          </button>
        </li>
      </ul>
    </section>
    """
  end

  attr :review, :map, required: true
  attr :mode, :atom, required: true
  attr :stale?, :boolean, required: true

  def diff(assigns) do
    ~H"""
    <section class="panel diff-panel" aria-label="Diff">
      <div class="pane-header diff-header">
        <div class="diff-title-group">
          <.icon name="file" class="icon muted" />
          <h2 class="mono-title">{@review.title}</h2>
          <span
            :if={@review[:side] != :conflict && @review[:diff] && @review.diff.lines != []}
            class="diff-stat"
          >
            <span class="stat-add">+{@review.diff.additions}</span>
            <span class="stat-sep">/</span>
            <span class="stat-del">−{@review.diff.deletions}</span>
          </span>
        </div>
        <div class="actions">
          <div class="segmented" role="group" aria-label="Diff view mode">
            <button
              type="button"
              class="secondary btn-sm"
              phx-click="diff-mode"
              phx-value-mode="unified"
              aria-pressed={@mode == :unified}
            >Unified</button>
            <button
              type="button"
              class="secondary btn-sm"
              phx-click="diff-mode"
              phx-value-mode="split"
              aria-pressed={@mode == :split}
            >Side by side</button>
          </div>
          <button
            :if={@review.kind == :file}
            type="button"
            class="secondary btn-sm"
            phx-click="edit-review"
          >
            <.icon name="edit" class="icon" />
            <span>Edit file</span>
          </button>
          <button type="button" class="secondary btn-sm" phx-click="close-review">
            <.icon name="close" class="icon" />
            <span>Close diff</span>
          </button>
        </div>
      </div>
      <div class="diff-body">
        <p :if={@stale?} role="status" class="banner banner-warn">Diff may be stale.</p>
        <p :if={@review.status == :loading} role="status" class="banner banner-info">Loading diff…</p>
        <p :if={@review.status == :error} role="status" class="banner banner-error">
          This diff could not be loaded.
        </p>
        <div :if={@review[:diff]} class="diff-content">
          <% diff = @review.diff %>
          <p :if={diff.state == :too_large} class="banner banner-warn">
            Diff exceeds the display limit.
          </p>
          <p :if={diff.state == :binary} class="banner banner-info">
            Binary content · Git metadata only
          </p>
          <p :if={diff.state == :encoding} class="banner banner-warn">
            Diff contains text outside UTF-8.
          </p>
          <p :if={diff.state == :text && diff.lines == []} class="empty-hint muted">
            No changes to display.
          </p>
          <div :if={diff.lines != []} class="diff-scroll" tabindex="0">
            <div :if={@mode == :unified} class="diff-lines">
              <div :for={line <- diff.lines} class={"diff-line diff-#{line.kind}"}>
                <span class="line-number">{line.before}</span>
                <span class="line-number">{line.after}</span>
                <code>{prefix(line.kind)}{line.text}</code>
              </div>
            </div>
            <div :if={@mode == :split} class="diff-lines split">
              <div :for={{before, after_line} <- split_rows(diff.lines)} class="diff-pair">
                <div :if={before && before.kind == :meta} class="diff-line diff-meta wide">
                  <code>{before.text}</code>
                </div>
                <div
                  :if={!before || before.kind != :meta}
                  class={"diff-line diff-#{before && before.kind}"}
                >
                  <span class="line-number">{before && before.before}</span><code>{before &&
                    before.text}</code>
                </div>
                <div
                  :if={!before || before.kind != :meta}
                  class={"diff-line diff-#{after_line && after_line.kind}"}
                >
                  <span class="line-number">{after_line && after_line.after}</span><code>{after_line &&
                    after_line.text}</code>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </section>
    """
  end

  attr :history, :map, required: true
  attr :selected_oid, :string, default: nil

  def history(assigns) do
    ~H"""
    <section class="panel history-panel" aria-label="Branch graph">
      <div class="pane-header">
        <div class="pane-title">
          <.icon name="history" class="icon muted" />
          <h2>Branch graph</h2>
        </div>
        <div class="actions">
          <button
            type="button"
            class="secondary btn-sm"
            phx-click="refresh-history"
            disabled={@history.status == :loading}
            aria-label="Refresh branch graph"
            title="Refresh branch graph"
          >
            <.icon name="refresh" class="icon" />
          </button>
          <button type="button" class="secondary btn-sm" phx-click="close-history">
            <.icon name="close" class="icon" />
            <span>Close graph</span>
          </button>
        </div>
      </div>
      <div class="pane-body" aria-busy={to_string(@history.status == :loading)}>
        <p
          :if={@history.status == :loading && @history.items == []}
          role="status"
          class="banner banner-info"
        >
          Loading history…
        </p>
        <p :if={@history.status == :error} role="status" class="banner banner-error">
          History could not be loaded.
        </p>
        <p :if={@history.status == :ready && @history.items == []} class="empty-hint muted">
          No commits on this page.
        </p>
        <div :if={@history.items != []} class="history-scroll">
          <div
            id={"git-graph-#{@history.offset}"}
            phx-hook="GitGraph"
            class="git-graph"
            data-lanes={@history.lanes}
          >
            <ol class="commit-list entry-list">
              <li
                :for={commit <- @history.items}
                id={"graph-commit-#{commit.oid}"}
                class="commit-item"
                data-lane={commit.lane}
                data-incoming={to_string(commit.incoming?)}
                data-passing={Enum.join(commit.passing, ",")}
                data-targets={Enum.join(commit.targets, ",")}
                data-continues={to_string(commit.continues?)}
                data-merge={to_string(length(commit.parents) > 1)}
              >
                <button
                  type="button"
                  class="entry commit-entry"
                  phx-click="review-commit"
                  phx-value-oid={commit.oid}
                  aria-pressed={to_string(@selected_oid == commit.oid)}
                >
                  <span class="commit-subject">{commit.subject}</span>
                  <span :if={commit.refs != []} class="commit-refs">
                    <span :for={{kind, label} <- commit.refs} class={"commit-ref commit-ref-#{kind}"}>
                      {label}
                    </span>
                  </span>
                  <span class="commit-meta muted">
                    <span :if={length(commit.parents) > 1} class="sr-only">
                      Merge commit with {length(commit.parents)} parents.
                    </span>
                    <code class="commit-oid" title={commit.oid}>{String.slice(commit.oid, 0, 8)}</code>
                    <span>{commit.author}</span>
                    <time datetime={commit.date} title={commit.date}>{format_commit_time(commit.date)}</time>
                    <span
                      :if={commit.additions > 0 or commit.deletions > 0}
                      class="commit-stat"
                      aria-label={"#{commit.additions} additions, #{commit.deletions} deletions"}
                    >
                      <span class="stat-add">+{commit.additions}</span>
                      <span class="stat-sep">/</span>
                      <span class="stat-del">−{commit.deletions}</span>
                    </span>
                  </span>
                </button>
              </li>
            </ol>
            <canvas aria-hidden="true"></canvas>
          </div>
        </div>
        <div :if={@history.offset != 0 || @history.has_older?} class="actions history-pager">
          <button
            type="button"
            class="secondary btn-sm"
            phx-click="history-previous"
            disabled={@history.offset == 0 || @history.status == :loading}
          >Newer</button>
          <button
            type="button"
            class="secondary btn-sm"
            phx-click="history-next"
            disabled={!@history.has_older? || @history.status == :loading}
          >Older</button>
        </div>
      </div>
    </section>
    """
  end

  attr :git, :map, required: true
  attr :class, :string, default: nil

  def upstream_counts(assigns) do
    ~H"""
    <span
      :if={@git.upstream}
      class={["upstream-counts", @class]}
      title={"#{@git.upstream}: #{@git.ahead} ahead, #{@git.behind} behind"}
      aria-label={"#{@git.ahead} ahead, #{@git.behind} behind #{@git.upstream}"}
    >
      <span class={if(@git.ahead == 0, do: "upstream-ahead is-zero", else: "upstream-ahead")}>
        ↑{@git.ahead}
      </span>
      <span class={if(@git.behind == 0, do: "upstream-behind is-zero", else: "upstream-behind")}>
        ↓{@git.behind}
      </span>
    </span>
    """
  end

  def entries(git, :staged),
    do: Enum.filter(git.entries, &(&1.kind not in [:untracked, :conflict] and &1.index != "."))

  def entries(git, :unstaged),
    do: Enum.filter(git.entries, &(&1.kind not in [:untracked, :conflict] and &1.worktree != "."))

  def entries(git, :untracked), do: Enum.filter(git.entries, &(&1.kind == :untracked))
  def entries(git, :conflict), do: Enum.filter(git.entries, &(&1.kind == :conflict))

  def branch(%{state: :unborn, branch: branch}), do: "#{branch} (unborn)"
  def branch(%{state: :detached, head: head}), do: "Detached at #{String.slice(head, 0, 8)}"
  def branch(%{branch: branch}), do: branch

  defp upstream_target(%{upstream: upstream}) when is_binary(upstream) do
    case String.split(upstream, "/", parts: 2) do
      [remote, branch] when remote != "" and branch != "" -> {remote, branch}
      _ -> nil
    end
  end

  defp upstream_target(_), do: nil

  defp remote_defaults(git) do
    case upstream_target(git) do
      {remote, branch} -> {remote, branch}
      nil -> {"origin", git.branch}
    end
  end

  defp format_commit_time(<<date::binary-size(10), "T", time::binary-size(5), _::binary>>),
    do: "#{date} #{time}"

  defp format_commit_time(date), do: String.slice(date, 0, 16)

  defp format_path(%{original_path: nil, path: path}), do: path
  defp format_path(%{original_path: original, path: path}), do: "#{original} → #{path}"
  defp marker(item, "staged"), do: item.index
  defp marker(item, _), do: item.worktree

  defp badge_tone(_, "conflict"), do: "conflict"
  defp badge_tone("?", _), do: "untracked"
  defp badge_tone("A", _), do: "add"
  defp badge_tone("D", _), do: "del"
  defp badge_tone("R", _), do: "rename"
  defp badge_tone(_, "staged"), do: "add"
  defp badge_tone(_, _), do: "mod"
  defp prefix(:add), do: "+"
  defp prefix(:delete), do: "-"
  defp prefix(:context), do: " "
  defp prefix(_), do: ""

  defp split_rows(lines) do
    lines
    |> Enum.chunk_by(&(&1.kind in [:add, :delete]))
    |> Enum.flat_map(fn
      [%{kind: kind} | _] = rows when kind in [:add, :delete] ->
        {before, after_rows} = Enum.split_with(rows, &(&1.kind == :delete))
        pair(before, after_rows)

      rows ->
        Enum.map(rows, &{&1, &1})
    end)
  end

  defp pair([], []), do: []
  defp pair([left | before], [right | after_rows]), do: [{left, right} | pair(before, after_rows)]
  defp pair([], remaining), do: Enum.map(remaining, &{nil, &1})
  defp pair(remaining, []), do: Enum.map(remaining, &{&1, nil})
end
