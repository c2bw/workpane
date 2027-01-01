# Deployment

Start with the [Docker Compose quickstart](../README.md#quickstart-with-docker-compose). Keep Workpane on a private network and register trusted projects. Git runs under the container UID for local projects and under the SSH account for remote ones. Repository configuration, hooks, and helpers can run with that account's permissions.

## Connect project hosts

For remote projects, follow the [SSH setup guide](ssh.md) to create and mount a key, approve the server fingerprint, and register a remote folder.

For local projects, bind mount only the directories Workpane needs and list their **container paths** in `LOCAL_ROOTS`, one absolute path per line. Add this to `compose.override.yaml`:

```yaml
services:
  workpane:
    environment:
      LOCAL_ROOTS: /projects
    volumes:
      - /absolute/path/to/projects:/projects
```

In **Hosts**, create a local host and select the allowed roots. The container runs as UID/GID `1000:1000` by default. Give that account the access it needs for the bind mounts. If you override `WORKPANE_UID` and `WORKPANE_GID`, provision the `/data` mount with matching ownership before startup. The root filesystem is read-only and the container can write to `/data`, `/tmp`, and any writable mounts you add.

Configure upstream Git credentials, signing, hooks, and helpers for noninteractive use under the account that executes Git.

## Access a remote deployment

Compose binds to `127.0.0.1:4000` by default. Forward that port over SSH and open [http://localhost:4000](http://localhost:4000) on your machine:

```sh
ssh -N -L 4000:127.0.0.1:4000 user@development-host
```

If you change `WORKPANE_PORT`, use the configured port on both sides of the tunnel. To serve through a private HTTPS reverse proxy, set `PHX_HOST` to the external hostname, `PHX_SCHEME=https`, and `PHX_EXTERNAL_PORT` when the external port differs from 443. Preserve the configured Host header and forward WebSocket upgrades to Workpane. The external URL determines the accepted WebSocket origin. HTTPS also enables the Secure flag on the session cookie.

## Back up and upgrade

The `workpane_data` Compose volume holds SQLite, including session metadata, the workspace catalog, and drafts. Back up the volume and `.env` together. Keep the backup private because drafts can contain source code. Project files live on their original hosts and have their own backup needs.

```sh
umask 077
docker compose stop workpane
docker compose run --rm --no-deps -T --entrypoint tar workpane -cC /data . > workpane-data.tar
cp .env workpane-backup.env
docker compose up -d --wait
```

For a registry-based upgrade, take a stopped-volume backup first, update `WORKPANE_VERSION` if you pin a release, then run `docker compose pull workpane` and `docker compose up -d --wait`. Startup runs database migrations automatically.

To restore, use an empty volume, the same deployment credentials, and a compatible image. Run these commands from the Compose checkout with the restore image available locally:

```sh
docker volume create workpane-restored
docker run --rm -i --network none -v workpane-restored:/data \
  "$(docker compose config --images workpane)" tar -xC /data < workpane-data.tar
```

Add the following to your Compose override and restore the matching `.env` before starting. If you use custom UID/GID values, make sure the restored volume has matching ownership.

```yaml
services:
  workpane:
    volumes:
      - restored_data:/data
volumes:
  restored_data:
    external: true
    name: workpane-restored
```

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| `Invalid request host` or WebSocket rejection | Match `PHX_HOST`, `PHX_SCHEME`, and the external port to the browser URL. |
| Local repository unavailable | Check the bind mount, UID/GID, and Git's `safe.directory` ownership rules. |
| SSH host disconnected | See [SSH connection troubleshooting](ssh.md#troubleshoot-an-ssh-connection). |
| Upstream Git prompts or fails | Check noninteractive credentials on the machine that runs Git. |
| Save blocked | Check for an external file change, an unsupported file type or encoding, or a stale draft revision. See [guarded saves](adr/0003-guarded-editor-saves.md). |
