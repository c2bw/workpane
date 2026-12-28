import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import http from "node:http";
import { mkdirSync, writeFileSync } from "node:fs";
import { chromium } from "playwright";

const url = process.env.WORKPANE_TEST_URL;
const password = process.env.WORKPANE_TEST_PASSWORD;
const project = process.env.WORKPANE_TEST_PROJECT;
const screenshots = process.env.WORKPANE_TEST_SCREENSHOTS;

async function screenshot(page, name) {
  if (!screenshots) return;
  mkdirSync(screenshots, { recursive: true });
  await page.screenshot({ path: `${screenshots}/${name}.png`, fullPage: true });
}

function socketStatus(origin, cookie = "", token = "") {
  const requestUrl = new URL("/live/websocket", url);
  requestUrl.search = new URLSearchParams({ vsn: "2.0.0", _csrf_token: token }).toString();

  return new Promise((resolve, reject) => {
    const req = http.request(requestUrl, {
      headers: {
        Origin: origin,
        Cookie: cookie,
        Connection: "Upgrade",
        Upgrade: "websocket",
        "Sec-WebSocket-Version": "13",
        "Sec-WebSocket-Key": "8Y41nmvE8XvwKv+G6Bxvpw==",
      },
      timeout: 5000,
    });
    req.on("response", (response) => {
      response.resume();
      resolve(response.statusCode);
    });
    req.on("upgrade", (response, socket) => {
      socket.destroy();
      resolve(response.statusCode);
    });
    req.on("timeout", () => req.destroy(new Error("WebSocket smoke check timed out")));
    req.on("error", reject);
    req.end();
  });
}

const browser = await chromium.launch({
  executablePath: process.env.WORKPANE_TEST_CHROME || undefined,
});

try {
  assert.equal(await socketStatus(url), 403);

  const page = await browser.newPage();
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.goto(url);
  assert.equal(new URL(page.url()).pathname, "/login");
  await page.getByLabel("Administrator password").fill(password);
  const login = page.waitForResponse((response) =>
    new URL(response.url()).pathname === "/login" && response.request().method() === "POST"
  );
  await page.getByRole("button", { name: "Sign in" }).click();
  const loginResponse = await login;
  assert.equal(loginResponse.status(), 302, await loginResponse.text().catch(() => ""));

  await page.waitForURL(new URL("/", url).href);
  await page.locator("[data-phx-main].phx-connected").waitFor();
  assert.equal(await page.getByRole("heading", { name: "Workspaces" }).count(), 1);
  const stylesheet = await page.locator("link[rel=stylesheet]").getAttribute("href");
  const css = await page.request.get(new URL(stylesheet, url).href);
  assert(css.ok());

  const cookies = await page.context().cookies();
  const session = cookies.find(({ name }) => name === "_workpane_session");
  assert(session?.httpOnly);
  assert.equal(session.sameSite, "Strict");
  const token = await page.locator("meta[name=csrf-token]").getAttribute("content");
  assert.equal(await socketStatus("https://elsewhere.invalid", `${session.name}=${session.value}`, token), 403);
  const compose = (...args) => execFileSync("docker", ["compose", ...args], {
    cwd: project,
    encoding: "utf8",
  });

  await page.getByRole("link", { name: "Hosts" }).click();
  await page.waitForURL(new URL("/hosts", url).href);
  await page.locator("[data-phx-main].phx-connected").waitFor();
  await page.getByLabel("Label").fill("Local");
  await page.getByRole("button", { name: "Save host" }).click();
  await page.locator(".host-list li").filter({ hasText: "Local" }).getByText("Ready", { exact: true }).waitFor();

  await page.getByRole("button", { name: "Add SSH host" }).click();
  await page.getByLabel("Label").fill("Fixture SSH");
  await page.getByLabel("Hostname").fill("sshd");
  await page.getByLabel("SSH port").fill("2222");
  await page.getByLabel("SSH username").fill("workpane");
  await page.getByLabel("Credential directory name").fill("dev");
  await page.getByLabel("Allowed roots").fill("/home/workpane");
  await page.getByRole("button", { name: "Save host" }).click();
  await page.getByText("Key approval required", { exact: true }).waitFor();
  const [, fingerprint] = compose("exec", "-T", "sshd", "ssh-keygen", "-lf", "/var/lib/workpane-test/host.pub").trim().split(/\s+/);
  await page.getByLabel("Verified fingerprint").fill(fingerprint);
  await page.getByRole("button", { name: "Approve key" }).click();
  await page.locator(".host-list li").filter({ hasText: "Fixture SSH" }).getByText("Ready", { exact: true }).waitFor();

  await page.getByRole("link", { name: "Workspaces" }).click();
  await page.waitForURL(new URL("/", url).href);
  await page.locator("[data-phx-main].phx-connected").waitFor();
  for (const [host, root, folder] of [
    ["Local", "/projects", "local notebook"],
    ["Local", "/projects", "local repository"],
    ["Fixture SSH", "/home/workpane", "plain folder"],
    ["Fixture SSH", "/home/workpane", "repo with 'quotes' & more"],
  ]) {
    await page.getByRole("region", { name: host, exact: true }).getByRole("button", { name: "Add workspace" }).click();
    await page.getByRole("button", { name: root, exact: true }).click();
    await page.getByRole("button", { name: folder + "/", exact: true }).click();
    await page.getByRole("button", { name: "Register this folder" }).click();
    await page.locator("#active-workspace").getByRole("heading", { name: folder, exact: true }).waitFor();
  }

  const settings = page.locator("#active-workspace");
  const remoteList = page.getByRole("region", { name: "Fixture SSH", exact: true }).locator(".workspace-list");
  await settings.getByText("Workspace settings", { exact: true }).click();
  await settings.getByRole("button", { name: "Move up", exact: true }).click();
  await remoteList.getByRole("button").first().getByText("repo with 'quotes' & more", { exact: true }).waitFor();
  const localItems = page.getByRole("region", { name: "Local", exact: true }).locator(".workspace-list li");
  for (const dragged of ["local repository", "local notebook"]) {
    const from = await localItems.filter({ has: page.getByText(dragged, { exact: true }) }).boundingBox();
    const first = await localItems.first().boundingBox();
    await page.mouse.move(from.x + 40, from.y + from.height / 2);
    await page.mouse.down();
    await page.mouse.move(first.x + 40, first.y + 4, { steps: 8 });
    await page.mouse.up();
    await localItems.first().getByText(dragged, { exact: true }).waitFor();
  }
  await settings.getByRole("heading", { name: "repo with 'quotes' & more", exact: true }).waitFor();
  await settings.getByRole("button", { name: "Close workspace", exact: true }).click();
  await page.getByText("Select a workspace to open it.").waitFor();
  await remoteList.getByRole("button", { name: /repo with/ }).click();

  const saved = await page.context().storageState();
  await page.close();
  compose("up", "-d", "--force-recreate", "--wait", "--wait-timeout", "60", "workpane");
  const restored = await browser.newPage({ storageState: saved });
  await restored.goto(url);
  await restored.locator("[data-phx-main].phx-connected").waitFor();
  await restored.locator("#active-workspace").getByRole("heading", { name: "repo with 'quotes' & more" }).waitFor();
  assert.equal(await restored.locator(".workspace-list li").count(), 4);
  assert.equal(await restored.locator("#active-workspace").getByText("Git worktree").count(), 1);
  await restored.locator("#active-workspace").getByText("Ready", { exact: true }).waitFor();
  compose("stop", "sshd");
  await restored.locator("#active-workspace").getByText("Stale", { exact: true }).waitFor();
  compose("start", "sshd");
  await restored.locator("#active-workspace").getByText("Ready", { exact: true }).waitFor();
  const review = restored.getByRole("region", { name: "Diff", exact: true });
  const changes = restored.getByRole("region", { name: "Changes", exact: true });
  const history = restored.getByRole("region", { name: "Branch graph", exact: true });
  const gitFlow = restored.locator("#git-flow-operations");
  await gitFlow.locator("summary").click();
  await gitFlow.getByText("git flow is not installed on this host.", { exact: true }).waitFor();
  const remoteRoot = "/home/workpane/repo with 'quotes' & more";
  const writeRemote = (text) => compose("exec", "-T", "-u", "workpane", "sshd", "sh", "-c", 'printf "%s\n" "$1" > "$2"', "fixture", text, remoteRoot + "/notes.txt");
  writeRemote("first external remote change");
  await changes.getByRole("button", { name: /^notes\.txt/ }).click();
  await review.getByText("first external remote change", { exact: false }).waitFor();
  const remoteEditedAt = performance.now();
  writeRemote("second external remote change");
  await review.getByText("second external remote change", { exact: false }).waitFor();
  console.log(`SSH selected-diff refresh after an external edit: ${Math.round(performance.now() - remoteEditedAt)} ms.`);
  await review.getByRole("button", { name: "Side by side" }).click();
  await restored.locator(".diff-lines.split").waitFor();
  await screenshot(restored, "git-review");
  compose("exec", "-T", "-u", "workpane", "sshd", "git", "-C", remoteRoot, "add", "--", "notes.txt");
  await restored.getByRole("region", { name: "Staged" }).getByRole("button", { name: /^notes\.txt/ }).waitFor();
  await restored.getByRole("button", { name: "Branch graph", exact: true }).click();
  await history.getByRole("button", { name: /^Initial remote commit/ }).waitFor();
  compose("exec", "-T", "-u", "workpane", "sshd", "git", "-C", remoteRoot, "-c", "user.name=Workpane Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "External remote commit");
  await history.getByRole("button", { name: /^External remote commit/ }).waitFor();
  compose("exec", "-T", "-u", "workpane", "sshd", "git", "-C", remoteRoot, "switch", "-c", "review-m2");
  await restored.getByRole("region", { name: "Source control", exact: true }).getByText("review-m2", { exact: true }).waitFor();
  await history.getByText("HEAD → review-m2", { exact: true }).waitFor();
  await history.getByRole("button", { name: /^External remote commit/ }).click();
  await review.getByText("second external remote change", { exact: true }).waitFor();

  await restored.locator(".workspace-list").getByRole("button", { name: /local repository/ }).click();
  writeFileSync(project + "/projects/local repository/notes.txt", "first external local change\n");
  await changes.getByRole("button", { name: /^notes\.txt/ }).click();
  await review.getByText("first external local change", { exact: false }).waitFor();
  const localEditedAt = performance.now();
  writeFileSync(project + "/projects/local repository/notes.txt", "second external local change\n");
  await review.getByText("second external local change", { exact: false }).waitFor();
  console.log(`Local selected-diff refresh after an external edit: ${Math.round(performance.now() - localEditedAt)} ms.`);

  await restored.getByRole("button", { name: "Stage notes.txt", exact: true }).click();
  await restored.getByRole("button", { name: "Unstage notes.txt", exact: true }).click();
  await restored.getByRole("button", { name: "Stage notes.txt", exact: true }).click();
  await restored.getByRole("button", { name: "Unstage notes.txt", exact: true }).waitFor();
  await restored.getByRole("button", { name: "Branch graph", exact: true }).click();
  await history.getByRole("button", { name: /^Initial local commit/ }).waitFor();
  await restored.getByLabel("Commit message").fill("Browser fixture commit");
  await restored.getByRole("button", { name: "Commit current index" }).click();
  await restored.locator("#git-result").getByText("Commit completed.", { exact: true }).waitFor();
  await history.getByRole("button", { name: /^Browser fixture commit/ }).waitFor();
  await restored.getByRole("button", { name: "Explorer", exact: true }).click();
  await restored.getByRole("complementary", { name: "File explorer" }).getByRole("button", { name: "notes.txt", exact: true }).click();
  const localEditor = restored.getByRole("textbox", { name: "Editor for notes.txt" });
  await localEditor.getByText("second external local change").waitFor();
  writeFileSync(project + "/projects/local repository/notes.txt", "clean editor auto-refresh\n");
  await localEditor.getByText("clean editor auto-refresh").waitFor();

  const previewButton = restored.getByRole("button", { name: "Markdown preview" });
  assert.equal(await previewButton.count(), 0);
  writeFileSync(project + "/projects/local repository/preview.MD", "# Preview fixture\n");
  const explorer = restored.getByRole("complementary", { name: "File explorer" });
  await explorer.getByRole("button", { name: "Refresh", exact: true }).click();
  await explorer.getByRole("button", { name: "preview.MD", exact: true }).click();
  const markdownEditor = restored.getByRole("textbox", { name: "Editor for preview.MD" });
  await markdownEditor.getByText("# Preview fixture").waitFor();
  await markdownEditor.press("Control+a");
  await restored.keyboard.insertText([
    "# Preview draft",
    "",
    "**Bold text**",
    "",
    "| Item |",
    "| ---: |",
    "| First |",
    "",
    "[Example](https://example.com) [Unsafe](javascript:0)",
    "",
    '<b id="raw-markup">Raw HTML</b>',
    "",
    "![Image description](https://example.com/image.png)",
  ].join("\n"));
  await previewButton.click();
  const preview = restored.getByRole("region", { name: "Markdown preview" });
  await preview.getByRole("heading", { name: "Preview draft" }).waitFor();
  assert.equal(await previewButton.getAttribute("aria-pressed"), "true");
  assert.equal(await preview.locator("strong").textContent(), "Bold text");
  assert.equal(await preview.getByRole("cell", { name: "First" }).evaluate((cell) => getComputedStyle(cell).textAlign), "right");
  assert.equal(await preview.getByRole("link", { name: "Example" }).getAttribute("href"), "https://example.com");
  assert.equal(await preview.getByRole("link", { name: "Unsafe" }).count(), 0);
  assert.equal(await preview.locator("#raw-markup, img").count(), 0);
  await preview.getByText("Image description", { exact: true }).waitFor();
  await previewButton.click();
  await markdownEditor.getByText("# Preview draft").waitFor();
  assert.equal(await previewButton.getAttribute("aria-pressed"), "false");

  await restored.locator(".workspace-list").getByRole("button", { name: /repo with/ }).click();
  await restored.getByRole("button", { name: "Explorer", exact: true }).click();
  await restored.getByRole("complementary", { name: "File explorer" }).getByRole("button", { name: "editor.txt", exact: true }).click();
  const editor = restored.getByRole("textbox", { name: "Editor for editor.txt" });
  await editor.getByText("editor fixture").waitFor();
  await editor.press("Control+a");
  await restored.keyboard.insertText("acknowledged SSH draft\nsecond line\n");
  await restored.locator("#editor-notice").getByText("Draft saved.", { exact: false }).waitFor();
  await restored.close();

  compose("up", "-d", "--force-recreate", "--wait", "--wait-timeout", "60", "workpane");
  const editing = await browser.newPage({ storageState: saved });
  editing.on("pageerror", (error) => errors.push(error.message));
  await editing.goto(url);
  const reopened = editing.getByRole("textbox", { name: "Editor for editor.txt" });
  await reopened.getByText("acknowledged SSH draft").waitFor();
  compose("exec", "-T", "-u", "workpane", "sshd", "sh", "-c", 'printf "%s\r\n" "$1" > "$2"', "fixture", "external disk edit", remoteRoot + "/editor.txt");
  await editing.getByText(/Conflict. The disk version changed/).waitFor();
  assert.equal(await editing.getByRole("button", { name: "Save file" }).isDisabled(), true);
  await editing.getByRole("button", { name: "Compare base, disk and draft" }).click();
  await editing.getByRole("heading", { name: "Disk and draft" }).waitFor();
  await screenshot(editing, "editor-conflict");
  editing.on("dialog", async (dialog) => dialog.accept());
  await editing.getByRole("button", { name: "Keep draft against current disk" }).click();
  await editing.getByRole("button", { name: "Save file" }).click();
  await editing.locator("#editor-notice").getByText("Saved to disk.", { exact: true }).waitFor();
  assert.equal(compose("exec", "-T", "-u", "workpane", "sshd", "cat", remoteRoot + "/editor.txt"), "acknowledged SSH draft\r\nsecond line\r\n");
  assert.equal(compose("exec", "-T", "-u", "workpane", "sshd", "stat", "-c", "%a", remoteRoot + "/editor.txt").trim(), "750");
  const volume = process.env.COMPOSE_PROJECT_NAME + "_backup_restore";
  await editing.close();
  compose("stop", "sshd");
  compose("stop", "workpane");
  const backup = execFileSync("docker", ["compose", "run", "--rm", "--no-deps", "-T", "--entrypoint", "tar", "workpane", "-cC", "/data", "."], {
    cwd: project,
    maxBuffer: 16 * 1024 * 1024,
    stdio: ["ignore", "pipe", "inherit"],
  });
  assert(backup.length > 1024);
  execFileSync("docker", ["volume", "create", volume]);
  execFileSync("docker", ["run", "--rm", "-i", "--network", "none", "-v", volume + ":/data", "workpane:local", "tar", "-xC", "/data"], { input: backup });
  writeFileSync(project + "/restore.compose.yaml", `services:
  workpane:
    volumes:
      - restored_data:/data
volumes:
  restored_data:
    external: true
    name: ${volume}
`);
  compose("-f", "compose.yaml", "-f", "compose.override.yaml", "-f", "restore.compose.yaml",
    "up", "-d", "--force-recreate", "--wait", "--wait-timeout", "60", "workpane");
  const backedUp = await browser.newPage({ storageState: saved });
  await backedUp.goto(url);
  await backedUp.locator("[data-phx-main].phx-connected").waitFor();
  await backedUp.locator(".editor-tab.is-active")
    .getByRole("button", { name: "editor.txt", exact: true }).waitFor();
  await backedUp.locator("#editor-notice")
    .getByText(/The host is disconnected|Directory is unavailable/).waitFor();
  compose("start", "sshd");
  await backedUp.getByRole("textbox", { name: "Editor for editor.txt" }).getByText("acknowledged SSH draft").waitFor();
  assert.equal(await backedUp.locator(".workspace-list li").count(), 4);
  await backedUp.getByRole("button", { name: "Sign out" }).click();
  await backedUp.waitForURL(new URL("/login", url).href);
  const replay = await browser.newPage({ storageState: saved });
  await replay.goto(url);
  assert.equal(new URL(replay.url()).pathname, "/login");
  assert.deepEqual(errors, []);
  console.log("Release smoke passed (login, LiveView, Origin, SQLite persistence, workspace restoration, host reconnect, live Git review, guarded SSH editor save, backup restore, session revocation).");
} finally {
  await browser.close();
}
