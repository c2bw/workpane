import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import { EditorAction, EditorIndent, WorkpaneEditor } from "./editor.js";
import { GitGraph } from "./git_graph.js";
import { WorkspaceOrder } from "./workspace_order.js";

const THEME_KEY = "workpane:theme";

function applyTheme(theme) {
  const resolved = theme === "light" ? "light" : "dark";
  document.documentElement.dataset.theme = resolved;
  return resolved;
}

function initTheme() {
  try {
    const saved = localStorage.getItem(THEME_KEY);
    if (saved === "light" || saved === "dark") {
      applyTheme(saved);
      return;
    }
  } catch (_) {}
  applyTheme("dark");
}

function toggleTheme() {
  const next = document.documentElement.dataset.theme === "light" ? "dark" : "light";
  applyTheme(next);
  try {
    localStorage.setItem(THEME_KEY, next);
  } catch (_) {}
}

initTheme();

// Handle theme toggle on static pages (e.g. /login) without LiveView
if (!document.querySelector("[data-phx-main]")) {
  document.querySelectorAll("#theme-toggle").forEach((btn) => {
    btn.addEventListener("click", toggleTheme);
  });
}

const ThemeToggle = {
  mounted() {
    this.onClick = () => toggleTheme();
    this.el.addEventListener("click", this.onClick);
  },
  destroyed() {
    this.el.removeEventListener("click", this.onClick);
  },
};

const WorkspaceKeys = {
  mounted() {
    this.onKey = (event) => {
      if (!(event.metaKey || event.ctrlKey) || !this.el.dataset.active) return;
      const key = event.key.toLowerCase();
      if (key === "p" && !event.altKey && !event.shiftKey) {
        event.preventDefault();
        this.pushEvent("quick-open", {});
      } else if (event.altKey && (key === "[" || key === "]")) {
        const items = [...this.el.querySelectorAll(".workspace-button")];
        if (items.length === 0) return;
        const active = items.findIndex((item) => item.hasAttribute("aria-current"));
        const next = (active + (key === "]" ? 1 : -1) + items.length) % items.length;
        if (items[next]) {
          event.preventDefault();
          items[next].click();
        }
      } else if (event.altKey && key === "w") {
        const close = this.el.querySelector(".editor-tabs [aria-pressed=true] + button");
        if (close) { event.preventDefault(); close.click(); }
      }
    };
    document.addEventListener("keydown", this.onKey);
    this.handleEvent("workspace:focus-search", () => requestAnimationFrame(() => {
      const input = this.el.querySelector("#file-search-query");
      if (input) {
        input.closest("details").open = true;
        input.focus();
      }
    }));
  },
  destroyed() { document.removeEventListener("keydown", this.onKey); },
};

const csrfToken = document.querySelector("meta[name='csrf-token']")?.content;
if (csrfToken && document.querySelector("[data-phx-main]")) {
  const liveSocket = new LiveSocket("/live", Socket, {
    params: { _csrf_token: csrfToken },
    hooks: { EditorAction, EditorIndent, GitGraph, ThemeToggle, WorkspaceKeys, WorkspaceOrder, WorkpaneEditor },
    dom: {
      onBeforeElUpdated(from, to) {
        if (from.tagName === "DETAILS" && from.id && from.id === to.id) to.open = from.open;
      },
    },
  });
  liveSocket.connect();
}
