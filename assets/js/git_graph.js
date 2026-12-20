const laneSpacing = 17;
const laneColors = ["--accent", "--info", "--purple", "--warn", "--danger"];

function lanes(value) {
  return value ? value.split(",").map(Number) : [];
}

function pad(value) {
  return String(value).padStart(2, "0");
}

function formatLocalTime(iso) {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return null;
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function formatTimes(graph) {
  for (const el of graph.querySelectorAll("time[datetime]")) {
    const formatted = formatLocalTime(el.getAttribute("datetime"));
    if (formatted) {
      el.textContent = formatted;
    }
  }
}

function drawGraph(graph) {
  const width = Number(graph.dataset.lanes) * laneSpacing + 16;
  graph.style.setProperty("--graph-width", `${width}px`);
  const bounds = graph.getBoundingClientRect();
  if (!bounds.height) return;

  const canvas = graph.querySelector("canvas");
  const scale = Math.min(window.devicePixelRatio || 1, 2);
  canvas.width = Math.ceil(width * scale);
  canvas.height = Math.ceil(bounds.height * scale);
  canvas.style.width = `${width}px`;
  canvas.style.height = `${bounds.height}px`;

  const context = canvas.getContext("2d");
  const theme = getComputedStyle(graph);
  const colors = laneColors.map((name) => theme.getPropertyValue(name).trim());
  const surface = theme.getPropertyValue("--bg-surface").trim();
  const color = (lane) => colors[lane % colors.length];
  const x = (lane) => 16 + lane * laneSpacing;

  context.scale(scale, scale);
  context.lineWidth = 2;
  context.lineCap = "round";

  for (const row of graph.querySelectorAll(".commit-item")) {
    const rect = row.getBoundingClientRect();
    const top = rect.top - bounds.top;
    const bottom = top + rect.height;
    const middle = (top + bottom) / 2;
    const lane = Number(row.dataset.lane);
    const targets = lanes(row.dataset.targets);

    for (const passing of lanes(row.dataset.passing)) {
      context.strokeStyle = color(passing);
      context.beginPath();
      context.moveTo(x(passing), top);
      context.lineTo(x(passing), bottom);
      context.stroke();
    }

    if (row.dataset.incoming === "true") {
      context.strokeStyle = color(lane);
      context.beginPath();
      context.moveTo(x(lane), top);
      context.lineTo(x(lane), middle);
      context.stroke();
    }

    for (const target of targets) {
      const bend = (middle + bottom) / 2;
      context.strokeStyle = color(target);
      context.beginPath();
      context.moveTo(x(lane), middle);
      context.bezierCurveTo(x(lane), bend, x(target), bend, x(target), bottom);
      context.stroke();
    }

    if (row.dataset.continues === "true") {
      const tail = targets.includes(lane) ? x(lane) + laneSpacing / 2 : x(lane);
      context.strokeStyle = color(lane);
      context.setLineDash([2, 4]);
      context.beginPath();
      context.moveTo(x(lane), middle);
      context.lineTo(tail, bottom - 2);
      context.stroke();
      context.setLineDash([]);
    }

    const merge = row.dataset.merge === "true";
    context.strokeStyle = color(lane);
    context.fillStyle = merge ? surface : color(lane);
    context.beginPath();
    context.arc(x(lane), middle, merge ? 5 : 3.5, 0, 2 * Math.PI);
    context.fill();
    context.stroke();
  }
}

export const GitGraph = {
  mounted() {
    this.scheduleDraw = () => {
      cancelAnimationFrame(this.frame);
      this.frame = requestAnimationFrame(() => drawGraph(this.el));
    };
    this.resize = new ResizeObserver(this.scheduleDraw);
    this.resize.observe(this.el);
    this.theme = new MutationObserver(this.scheduleDraw);
    this.theme.observe(document.documentElement, { attributeFilter: ["data-theme"] });
    formatTimes(this.el);
    this.scheduleDraw();
  },
  updated() {
    formatTimes(this.el);
    this.scheduleDraw();
  },
  destroyed() {
    cancelAnimationFrame(this.frame);
    this.resize.disconnect();
    this.theme.disconnect();
  },
};
