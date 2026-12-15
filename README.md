# Workpane

Workpane is a self-hosted Git workbench and text editor for Linux development hosts. From a browser, review Git changes, browse files, and edit projects on the machine running Workpane or on a host connected over SSH. It is designed for one administrator on a private network.

![Workpane showing Git status and a side-by-side diff](docs/screenshots/git-review.png)

## Run with Docker Compose

Install Docker Engine and Docker Compose v2.24 or newer. From a checkout, pull the published image:

```sh
docker compose pull workpane
```

The default image is `ghcr.io/c2bw/workpane:latest`. Set `WORKPANE_VERSION` to a published tag to pin a release. To run from source, build the image before bootstrapping:

```sh
docker build -t workpane:local .
export WORKPANE_IMAGE=workpane:local
```

Then run:

```sh
./scripts/bootstrap
docker compose up -d --wait
```

Open [http://localhost:4000](http://localhost:4000) and sign in with the administrator password you chose during bootstrap. Keep the generated `.env` file private and retain it across upgrades. If you built from source, keep `WORKPANE_IMAGE=workpane:local` in your environment or add it to the generated `.env` for subsequent Compose commands.

## Open a project

1. Open **Hosts** and configure a local Linux host or an SSH connection. Follow the [local folder setup](docs/deployment.md#connect-project-hosts) or the [SSH setup guide](docs/ssh.md) for keys, host verification, and remote folders.
2. In **Workspaces**, select a Git worktree root or a plain folder on a ready host.
3. Use **Source Control** to review staged and unstaged changes, conflicts, and recent commits. Use **Explorer** to browse or search files and open them in the editor.

## Review and edit

- Review unified or split diffs, stage or unstage changes, and commit. **Commit current index** uses the staged index. When the index is empty, **Stage all & commit** stages all changes before committing.
- Fetch, push, and pull with fast-forward only. Switching branches requires a clean worktree. Configure Git credentials on the machine where Git runs.
- Edit UTF-8 files up to 2 MiB in CodeMirror. SQLite retains acknowledged drafts and restores workspace state across browser reloads and container restarts. **Save file** writes the draft to disk. If the file changed on disk, Workpane shows the original, disk, and draft versions so you can resolve the conflict.
- Use `Ctrl/Cmd+P` to open or search for files, `Ctrl/Cmd+S` to save, and `Ctrl/Cmd+F` to find and replace. The top bar switches between light and dark themes.

![Workpane showing the editor's disk and draft comparison after a conflicting change](docs/screenshots/editor-conflict.png)

## Documentation

- [Deployment](docs/deployment.md) covers local mounts, SSH, private access, and backups.
- [Development](docs/development.md) covers running from source, verification, and publishing container images.
- Architecture decisions cover [SSH transport](docs/adr/0001-otp-ssh.md), [administrator sessions](docs/adr/0002-admin-sessions.md), and [guarded saves](docs/adr/0003-guarded-editor-saves.md).
