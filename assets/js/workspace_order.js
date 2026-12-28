const DRAG_THRESHOLD = 5;

// Drag a workspace up and down its host's list: it follows the pointer and the others slide aside.
// Status polls can patch the list mid-drag, so the drag is tracked by workspace ID and only
// shifts items visually until the drop.
// Touch is excluded because dragging there scrolls the sidebar.
export const WorkspaceOrder = {
  mounted() {
    this.onDown = (event) => {
      const item = event.target.closest("li[data-workspace-id]");
      if (!item || event.button !== 0 || event.pointerType === "touch") return;
      this.finish();
      this.drag = {
        id: item.dataset.workspaceId, pointer: event.pointerId,
        x: event.clientX, y: event.clientY, active: false, before: undefined,
        grab: event.clientY - item.getBoundingClientRect().top,
      };
      window.addEventListener("pointermove", this.onMove);
      window.addEventListener("pointerup", this.onUp);
      window.addEventListener("pointercancel", this.onCancel);
      window.addEventListener("keydown", this.onKey, true);
    };
    this.onMove = (event) => {
      const drag = this.drag;
      if (event.pointerId !== drag.pointer) return;
      if (!drag.active) {
        if (Math.hypot(event.clientX - drag.x, event.clientY - drag.y) < DRAG_THRESHOLD) return;
        drag.active = true;
        this.el.setPointerCapture(event.pointerId);
        document.documentElement.classList.add("workspace-dragging");
      }
      drag.y = event.clientY;
      this.paint();
      const item = this.items().find((item) => item.dataset.workspaceId === drag.id);
      item?.scrollIntoView({ block: "nearest" });
      this.paint();
    };
    this.onUp = (event) => {
      const drag = this.drag;
      if (event.pointerId !== drag.pointer) return;
      if (drag.active) this.suppressClick();
      const moved = drag.active && this.settle();
      this.finish();
      if (moved) this.pushEvent("place-workspace", { id: drag.id, before: drag.before });
    };
    this.onCancel = (event) => {
      if (event.pointerId === this.drag.pointer) this.finish();
    };
    this.onKey = (event) => {
      if (event.key !== "Escape" || !this.drag.active) return;
      event.preventDefault();
      event.stopPropagation();
      // The button is still held; swallow the click its release would produce.
      window.addEventListener("pointerup", () => this.suppressClick(), { once: true });
      this.finish();
    };
    this.el.addEventListener("pointerdown", this.onDown);
  },
  updated() {
    if (this.drag?.active) this.paint();
  },
  destroyed() {
    this.finish();
  },
  items() {
    return [...this.el.querySelectorAll("li[data-workspace-id]")];
  },
  // Offsets ignore transforms, so they always describe the undragged layout.
  paint() {
    const drag = this.drag;
    const items = this.items();
    const index = items.findIndex((item) => item.dataset.workspaceId === drag.id);
    if (index < 0) return this.finish();
    const dragged = items[index];
    const height = dragged.offsetHeight;
    const pointer = drag.y - drag.grab - this.el.getBoundingClientRect().top;
    const top = Math.max(0, Math.min(pointer, this.el.offsetHeight - height));
    const step = height + (parseFloat(getComputedStyle(this.el).rowGap) || 0);
    drag.before = null;
    items.forEach((item, i) => {
      if (i === index) return;
      const middle = item.offsetTop + item.offsetHeight / 2;
      const below = i < index ? top < middle : top + height <= middle;
      const shift = below === i > index ? 0 : below ? step : -step;
      item.style.transform = shift ? `translateY(${shift}px)` : "";
      if (below) drag.before ??= item.dataset.workspaceId;
    });
    dragged.classList.add("is-dragging");
    this.el.classList.add("is-sorting");
    dragged.style.transform = `translateY(${top - dragged.offsetTop}px)`;
  },
  // Leaves the workspace where it was dropped while the server saves the order.
  settle() {
    const { id, before } = this.drag;
    const items = this.items();
    const item = items.find((item) => item.dataset.workspaceId === id);
    const next = items.find((item) => item.dataset.workspaceId === before) ?? null;
    if (!item || item.nextElementSibling === next) return false;
    this.el.insertBefore(item, next);
    return true;
  },
  suppressClick() {
    const swallow = (event) => {
      event.preventDefault();
      event.stopImmediatePropagation();
    };
    window.addEventListener("click", swallow, { capture: true, once: true });
    setTimeout(() => window.removeEventListener("click", swallow, true), 0);
  },
  finish() {
    window.removeEventListener("pointermove", this.onMove);
    window.removeEventListener("pointerup", this.onUp);
    window.removeEventListener("pointercancel", this.onCancel);
    window.removeEventListener("keydown", this.onKey, true);
    if (!this.drag) return;
    if (this.el.hasPointerCapture(this.drag.pointer)) this.el.releasePointerCapture(this.drag.pointer);
    this.drag = null;
    document.documentElement.classList.remove("workspace-dragging");
    this.el.classList.remove("is-sorting");
    for (const item of this.items()) {
      item.classList.remove("is-dragging");
      item.style.transform = "";
    }
  },
};
