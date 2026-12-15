import { build } from "esbuild";
import { fileURLToPath } from "node:url";

const path = (relative) => fileURLToPath(new URL(relative, import.meta.url));

await build({
  entryPoints: [{ in: path("js/app.js"), out: "app" }, { in: path("css/app.css"), out: "app" }],
  outdir: path("../priv/static/assets"),
  nodePaths: [path("../deps")],
  bundle: true,
  format: "esm",
  splitting: true,
  chunkNames: "chunks/[name]-[hash]",
  minify: process.argv.includes("--minify"),
  target: "es2022",
});
