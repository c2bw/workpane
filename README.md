# Workpane

Workpane is a self-hosted Git workbench and text editor for Linux development hosts. From a browser, review Git changes, browse files, and edit projects on the machine running Workpane or on a host connected over SSH.

![Workpane showing Git status and a side-by-side diff](docs/screenshots/git-review.png)

## Quickstart with Docker Compose

You need Git, Docker Engine, and Docker Compose v2.24 or newer.

1. Get the Compose file and pull the published image:

   ```sh
   git clone https://github.com/c2bw/workpane.git
   cd workpane
   docker compose pull workpane
   ```

2. To work on projects from this machine, create `compose.override.yaml` and replace `/absolute/path/to/projects` with your projects folder. Skip this step if you only connect over SSH.

   ```yaml
   services:
     workpane:
       environment:
         LOCAL_ROOTS: /projects
       volumes:
         - /absolute/path/to/projects:/projects
   ```

   The container runs as UID/GID `1000:1000`, which needs read and write access to that folder. See [local folder setup](docs/deployment.md#connect-project-hosts) for other accounts.

3. Choose an administrator password of at least 16 characters, then start Workpane:

   ```sh
   ./scripts/bootstrap
   docker compose up -d --wait
   ```

4. Open [http://localhost:4000](http://localhost:4000), sign in with that password, and [open a project](#open-a-project).

Bootstrap writes credentials to `.env`. Keep that file private and retain it across upgrades. To pin a release, set `WORKPANE_VERSION` to a published tag in your environment before pulling, then add it to `.env` after bootstrapping.

### Build the image from source

Instead of pulling in step 1, build the image from the checkout:

```sh
docker build -t workpane:local .
export WORKPANE_IMAGE=workpane:local
```

Continue with step 2. After bootstrapping, add `WORKPANE_IMAGE=workpane:local` to `.env` so later Compose commands use your build.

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
