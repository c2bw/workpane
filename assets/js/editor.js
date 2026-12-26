import { basicSetup, EditorView } from "codemirror";
import { Compartment, EditorState } from "@codemirror/state";
import { keymap } from "@codemirror/view";
import { openSearchPanel } from "@codemirror/search";
import { indentUnit, StreamLanguage } from "@codemirror/language";

const pending = new Map();
const byteLimit = 2 * 1024 * 1024;
const nonce = () => document.querySelector("meta[name='csp-nonce']")?.content || "";

async function language(path) {
  const filename = path.split("/").at(-1).toLowerCase();
  if (filename === "dockerfile" || filename.startsWith("dockerfile.") || filename.endsWith(".dockerfile")) {
    const { dockerFile } = await import("@codemirror/legacy-modes/mode/dockerfile");
    return StreamLanguage.define(dockerFile);
  }
  const extension = filename.includes(".") ? filename.split(".").at(-1) : "";
  switch (extension) {
    case "ex": case "exs": return (await import("codemirror-lang-elixir")).elixir();
    case "js": case "mjs": case "cjs": case "jsx": case "ts": case "mts": case "tsx": {
      const { javascript } = await import("@codemirror/lang-javascript");
      return javascript({ jsx: extension.endsWith("x"), typescript: extension.includes("ts") });
    }
    case "json": case "jsonc": return (await import("@codemirror/lang-json")).json();
    case "css": case "scss": return (await import("@codemirror/lang-css")).css();
    case "html": case "htm": case "heex": case "xml": case "svg":
      return (await import("@codemirror/lang-html")).html();
    case "md": case "markdown": return (await import("@codemirror/lang-markdown")).markdown();
    case "py": return (await import("@codemirror/lang-python")).python();
    case "yml": case "yaml": return (await import("@codemirror/lang-yaml")).yaml();
    case "sql": return (await import("@codemirror/lang-sql")).sql();
    case "rs": return (await import("@codemirror/lang-rust")).rust();
    case "go": return (await import("@codemirror/lang-go")).go();
    case "c": case "h": case "cc": case "cpp": case "cxx": case "hpp":
      return (await import("@codemirror/lang-cpp")).cpp();
    case "sh": case "bash": case "zsh": {
      const { shell } = await import("@codemirror/legacy-modes/mode/shell");
      return StreamLanguage.define(shell);
    }
    case "toml": {
      const { toml } = await import("@codemirror/legacy-modes/mode/toml");
      return StreamLanguage.define(toml);
    }
    case "erl": case "hrl": {
      const { erlang } = await import("@codemirror/legacy-modes/mode/erlang");
      return StreamLanguage.define(erlang);
    }
    default: return [];
  }
}

const workpaneTheme = EditorView.theme({
  "&": {
    backgroundColor: "var(--bg-editor)",
    color: "var(--text-primary)",
    fontSize: "13px",
  },
  ".cm-content": {
    caretColor: "var(--accent)",
    fontFamily: "var(--font-mono)",
    lineHeight: "1.6",
    padding: "10px 0",
  },
  ".cm-cursor, .cm-dropCursor": {
    borderLeftColor: "var(--accent)",
    borderLeftWidth: "2px",
  },
  "&.cm-focused .cm-selectionBackground, .cm-selectionBackground, .cm-content ::selection": {
    backgroundColor: "var(--accent-soft)",
  },
  ".cm-gutters": {
    backgroundColor: "var(--bg-surface)",
    color: "var(--text-muted)",
    borderRight: "1px solid var(--border)",
    fontFamily: "var(--font-mono)",
  },
  ".cm-activeLineGutter": {
    backgroundColor: "var(--bg-hover)",
    color: "var(--text-primary)",
  },
  ".cm-activeLine": {
    backgroundColor: "var(--editor-active-line)",
  },
  ".cm-panels": {
    backgroundColor: "var(--bg-surface)",
    color: "var(--text-primary)",
    borderColor: "var(--border)",
  },
  ".cm-panels.cm-panels-top": {
    borderBottom: "1px solid var(--border)",
  },
  ".cm-panels.cm-panels-bottom": {
    borderTop: "1px solid var(--border)",
  },
  ".cm-searchMatch": {
    backgroundColor: "var(--warn-soft)",
    outline: "1px solid var(--warn)",
  },
  ".cm-searchMatch.cm-searchMatch-selected": {
    backgroundColor: "var(--accent-soft)",
  },
  ".cm-foldPlaceholder": {
    backgroundColor: "var(--bg-raised)",
    border: "1px solid var(--border)",
    color: "var(--text-secondary)",
  },
});

export const EditorAction = {
  mounted() {
    this.onAction = () => window.dispatchEvent(new Event(`workpane:${this.el.dataset.editorAction}`));
    this.el.addEventListener("click", this.onAction);
  },
  destroyed() { this.el.removeEventListener("click", this.onAction); },
};

export const EditorIndent = {
  mounted() {
    this.onIndent = () => window.dispatchEvent(new CustomEvent("workpane:indent", { detail: Number(this.el.value) }));
    this.el.addEventListener("change", this.onIndent);
  },
  destroyed() { this.el.removeEventListener("change", this.onIndent); },
};

export const WorkpaneEditor = {
  mounted() {
    this.output = document.createElement("div");
    this.output.className = "cm-host";
    this.preview = document.createElement("div");
    this.preview.id = "markdown-preview";
    this.preview.className = "markdown-preview";
    this.preview.setAttribute("role", "region");
    this.preview.setAttribute("aria-label", "Markdown preview");
    this.preview.tabIndex = 0;
    this.preview.hidden = true;
    this.previewContent = document.createElement("div");
    this.previewContent.className = "markdown-preview-content";
    this.preview.append(this.previewContent);
    this.status = document.createElement("p");
    this.status.className = "editor-client-status";
    this.status.setAttribute("role", "status");
    this.comparisons = document.createElement("div");
    this.comparisons.className = "editor-comparisons";
    this.el.append(this.output, this.preview, this.status, this.comparisons);
    this.documents = [];
    this.onSave = () => this.requestSave();
    this.onFind = () => {
      if (!this.view) return;
      this.setPreview(false);
      openSearchPanel(this.view);
    };
    this.onWrap = () => this.toggleWrap();
    this.onPreview = () => this.setPreview(this.preview.hidden);
    this.onIndent = (event) => {
      if (this.view && [2, 4, 8].includes(event.detail)) {
        this.view.dispatch({ effects: this.indent.reconfigure(indentOptions(event.detail)) });
      }
    };
    window.addEventListener("workpane:wrap", this.onWrap);
    window.addEventListener("workpane:preview", this.onPreview);
    window.addEventListener("workpane:indent", this.onIndent);
    window.addEventListener("workpane:find", this.onFind);
    window.addEventListener("workpane:save", this.onSave);
    this.handleEvent("editor:load", (data) => this.load(data));
    this.handleEvent("editor:compare", (data) => this.compare(data));
    this.pushEventTo(this.el, "editor-ready", {});
  },

  load(data) {
    const prior = this.current;
    const same = prior?.tab === data.tab;
    const local = pending.get(data.tab);
    if (!same) this.setPreview(false);

    if (same && this.view && (prior.base === data.base || local?.base !== data.base && local)) {
      if (local && local.base !== data.base) {
        this.status.textContent = "The disk changed before these edits were acknowledged. Copy your pending text before reopening.";
        return;
      }
      this.current = data;
      if (this.view.state.doc.toString() === data.text && !local) return;
    }

    const languageMode = new Compartment();
    this.wrapping = new Compartment();
    this.indent = new Compartment();
    const width = Number(document.querySelector("#editor-indent")?.value || "2");
    const anchor = same && this.view ? this.view.state.selection.main.anchor : data.anchor;
    const head = same && this.view ? this.view.state.selection.main.head : data.head;
    const scroll = same && this.view ? this.view.scrollDOM.scrollTop : data.scroll;
    const text = local?.base === data.base ? local.text : data.text;

    this.teardownView();
    this.current = data;
    this.status.textContent = local && local.base !== data.base ? "An older pending edit is still available in recovery." : "";

    const actions = [
      { key: "Mod-s", preventDefault: true, run: () => { this.onSave(); return true; } },
      { key: "Alt-z", run: () => { this.toggleWrap(); return true; } },
    ];

    this.view = new EditorView({
      parent: this.output,
      state: EditorState.create({
        doc: text,
        selection: { anchor: Math.min(anchor, text.length), head: Math.min(head, text.length) },
        extensions: [
          basicSetup, workpaneTheme, languageMode.of([]), this.wrapping.of(this.wrap ? EditorView.lineWrapping : []),
          this.indent.of(indentOptions(width)), keymap.of(actions),
          EditorView.cspNonce.of(nonce()),
          EditorView.contentAttributes.of({ "aria-label": `Editor for ${data.path}`, spellcheck: "false" }),
          EditorView.updateListener.of((update) => {
            if (update.docChanged) this.changed(update.state.doc.toString());
            if (update.selectionSet || update.docChanged) this.schedulePosition();
          }),
        ],
      }),
    });
    this.view.scrollDOM.scrollTop = scroll;
    this.view.scrollDOM.addEventListener("scroll", this.schedulePositionBound ||= () => this.schedulePosition());
    const view = this.view;
    language(data.path).then((extension) => {
      if (this.view === view) view.dispatch({ effects: languageMode.reconfigure(extension) });
    }).catch(() => {});
    if (local?.base === data.base) this.changed(text);
    if (local && local.base !== data.base) this.recovery(local.text);
    if (!this.preview.hidden) this.renderPreview();
  },

  setPreview(active) {
    const button = document.querySelector("#preview-editor");
    if (active && (!this.view || !button)) return;
    if (active === !this.preview.hidden) return;

    button?.setAttribute("aria-pressed", String(active));
    this.preview.hidden = !active;
    this.output.hidden = active;
    if (active) {
      this.renderPreview();
    } else {
      this.previewContent.replaceChildren();
      this.view?.requestMeasure();
    }
  },

  async renderPreview() {
    try {
      const { renderMarkdown } = await import("./markdown.js");
      if (this.preview.hidden || !this.view) return;
      const text = this.view.state.doc.toString();
      if (text.trim()) {
        this.previewContent.innerHTML = renderMarkdown(text);
      } else {
        this.previewContent.textContent = "This Markdown file is empty.";
      }
    } catch {
      if (!this.preview.hidden && this.view) this.previewContent.textContent = "Markdown preview is unavailable.";
    }
  },

  toggleWrap() {
    if (!this.view) return;
    this.wrap = !this.wrap;
    this.view.dispatch({ effects: this.wrapping.reconfigure(this.wrap ? EditorView.lineWrapping : []) });
    document.querySelector("#wrap-editor")?.setAttribute("aria-pressed", String(this.wrap));
  },

  changed(text) {
    if (!this.current) return;
    if (new TextEncoder().encode(text).length > byteLimit) {
      this.status.textContent = "File exceeds the draft limit. Copy the text before closing this tab.";
      this.oversize = true;
      return;
    }
    this.oversize = false;
    if (!pending.has(this.current.tab) && pending.size >= 16) pending.delete(pending.keys().next().value);
    pending.set(this.current.tab, { text, base: this.current.base });
    this.status.textContent = "Saving draft…";
    clearTimeout(this.draftTimer);
    this.draftTimer = setTimeout(() => this.flush(), 550);
  },

  requestSave() {
    this.saveRequested = true;
    this.flush();
  },

  flush() {
    const current = this.current;
    if (!current || this.oversize) return;
    const edit = pending.get(current.tab);
    const inFlight = this.awaiting;
    if (inFlight?.save && inFlight.edit === edit) this.saveRequested = false;
    // A save must reach the server before any tab switch, so it may follow an unacknowledged
    // autosave. The server handles them in order, and each draft advances the revision by one.
    if (inFlight && (!this.saveRequested || inFlight.save)) return;

    if (edit?.base === current.base) {
      const request = {
        edit, save: Boolean(this.saveRequested), revision: inFlight ? inFlight.revision + 1 : current.revision,
      };
      this.awaiting = request;
      this.saveRequested = false;
      this.pushEventTo(this.el, "editor-draft", {
        tab: current.tab, base: current.base, revision: request.revision, text: edit.text, save: request.save,
      }, (reply) => {
        const latest = this.awaiting === request;
        if (latest) this.awaiting = null;
        if (this.current?.tab !== current.tab || this.current.base !== current.base) return;
        if (!reply.ok) {
          this.saveRequested = false;
          this.status.textContent = "Draft could not be acknowledged. Your text remains in this editor.";
          this.recovery(edit.text);
          return;
        }
        this.current.revision = reply.revision;
        if (!latest) return;
        if (pending.get(current.tab) === edit) pending.delete(current.tab);
        this.status.textContent = "";
        if (this.saveRequested || pending.has(current.tab)) this.flush();
      });
    } else if (this.saveRequested && !edit && !inFlight) {
      this.saveRequested = false;
      this.pushEventTo(this.el, "editor-save", { tab: current.tab, revision: current.revision });
    }
  },

  schedulePosition() {
    clearTimeout(this.positionTimer);
    this.positionTimer = setTimeout(() => {
      if (!this.current || !this.view) return;
      const { anchor, head } = this.view.state.selection.main;
      const scroll = Math.round(this.view.scrollDOM.scrollTop);
      const key = `${this.current.tab}:${anchor}:${head}:${scroll}`;
      if (this.lastPositionKey === key) return;
      this.lastPositionKey = key;
      this.pushEventTo(this.el, "editor-position", {
        tab: this.current.tab, anchor, head, scroll,
      });
    }, 1800);
  },

  recovery(text) {
    this.recoveryBox?.remove();
    const details = document.createElement("details");
    const summary = document.createElement("summary");
    summary.textContent = "Copy pending text";
    const copy = document.createElement("textarea");
    copy.readOnly = true;
    copy.value = text;
    copy.setAttribute("aria-label", "Pending text recovery");
    details.append(summary, copy);
    this.status.after(details);
    this.recoveryBox = details;
  },

  async compare(data) {
    this.clearCompare();
    const { MergeView } = await import("@codemirror/merge");
    const readOnly = [workpaneTheme, EditorView.editable.of(false), EditorState.readOnly.of(true), EditorView.cspNonce.of(nonce())];
    for (const [label, before, after] of [
      ["Base and disk", data.base, data.disk],
      ["Disk and draft", data.disk, data.draft],
    ]) {
      const title = document.createElement("h3");
      title.textContent = label;
      const body = document.createElement("div");
      this.comparisons.append(title, body);
      this.documents.push(new MergeView({ parent: body, a: { doc: before, extensions: readOnly }, b: { doc: after, extensions: readOnly } }));
    }
  },

  clearCompare() {
    this.documents.forEach((view) => view.destroy());
    this.documents = [];
    this.comparisons.replaceChildren();
  },

  teardownView() {
    this.view?.destroy();
    this.view = null;
    this.recoveryBox?.remove();
    this.clearCompare();
  },

  disconnected() {
    this.status.textContent = "Offline. Unacknowledged edits are kept in this tab.";
    this.awaiting = null;
  },

  reconnected() {
    this.pushEventTo(this.el, "editor-ready", {});
    this.flush();
  },

  destroyed() {
    clearTimeout(this.draftTimer);
    clearTimeout(this.positionTimer);
    window.removeEventListener("workpane:save", this.onSave);
    window.removeEventListener("workpane:find", this.onFind);
    window.removeEventListener("workpane:wrap", this.onWrap);
    window.removeEventListener("workpane:preview", this.onPreview);
    window.removeEventListener("workpane:indent", this.onIndent);
    this.teardownView();
  },
};

function indentOptions(width) {
  return [EditorState.tabSize.of(width), indentUnit.of(" ".repeat(width))];
}
