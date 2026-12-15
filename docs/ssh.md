# Connect a host over SSH

This example connects Workpane to `developer@dev.example.com` on port `22` and opens the Git checkout at `/home/developer/projects/my-app`. Substitute your SSH hostname, port, account, and project paths. Workpane connects directly from the container and uses SSH commands and SFTP on the Linux server.

| Where | Example | Purpose |
| --- | --- | --- |
| Machine running Docker | `$HOME/.local/share/workpane/ssh/dev-server/id_ed25519` | Private key that Workpane uses to sign in |
| Inside the Workpane container | `/ssh/dev-server/id_ed25519` | The same key through a read-only bind mount |
| Remote SSH account | `/home/developer/.ssh/authorized_keys` | Contains the matching public key |
| Remote SSH server | `/home/developer/projects` | Allowed root shown in the workspace browser |
| Remote SSH server | `/home/developer/projects/my-app` | Folder you select as a workspace |

## 1. Create and authorize a dedicated key

On the machine running Docker, create a key pair outside the Workpane checkout. The **Dedicated Ed25519 key** mode uses a regular file named `id_ed25519` and requires an empty passphrase. If you want a passphrase-protected key, use the [SSH agent setup](#use-an-ssh-authentication-agent).

```sh
ssh_keys="$HOME/.local/share/workpane/ssh"
install -d -m 700 "$ssh_keys" "$ssh_keys/dev-server"
ssh-keygen -t ed25519 -N '' -C workpane-dev-server -f "$ssh_keys/dev-server/id_ed25519"
```

On the SSH server, use a trusted console or an already verified administrator session to get its host-key fingerprint. For a server using the default Ed25519 host key, run `ssh-keygen -E sha256 -lf /etc/ssh/ssh_host_ed25519_key.pub`. If your server uses a different key, get the fingerprint of the configured public host key for that algorithm. Save the `SHA256:…` fingerprint for any first-connection prompts and for Workpane's approval step.

On the Docker host, use your existing access to authorize the new **public** key for the remote account. Check the server fingerprint if prompted.

```sh
ssh-copy-id -i "$ssh_keys/dev-server/id_ed25519.pub" -p 22 developer@dev.example.com
```

If `ssh-copy-id` is unavailable or the account needs an administrator to provision keys, append the contents of `id_ed25519.pub` as a single line in the remote account's `~/.ssh/authorized_keys`, or ask the server administrator to add it. Keep the existing entries. The remote account should own its SSH files, with mode `700` on `~/.ssh` and `600` on `authorized_keys`. Keep the private `id_ed25519` file on the Docker host. [OpenSSH authorized keys documentation](https://man.openbsd.org/sshd#AUTHORIZED_KEYS_FILE_FORMAT)

Test the key and the remote project path before configuring Workpane:

```sh
ssh -o BatchMode=yes -o IdentitiesOnly=yes -o IdentityAgent=none \
  -i "$ssh_keys/dev-server/id_ed25519" -p 22 developer@dev.example.com \
  'ls -la /home/developer/projects'
```

If you installed the public key through an administrator, verify the server's fingerprint when establishing trust in your SSH client before running the batch-mode check.

## 2. Mount the credentials in Workpane

Add this to `compose.override.yaml` beside `compose.yaml`. Merge it into the existing `workpane` service if you already have an override.

```yaml
services:
  workpane:
    environment:
      SSH_CREDENTIAL_DIR: /ssh
    volumes:
      - type: bind
        source: ${HOME}/.local/share/workpane/ssh
        target: /ssh
        read_only: true
        bind:
          create_host_path: false
```

Run Compose with the same home directory used to create the key, or replace the bind source with the absolute path on the Docker host. The container runs as UID/GID `1000:1000` by default. Keep the private key at mode `600` and make sure the container UID can read it and traverse the mounted directories. If you generated the key under a different UID, make the mounted copy and its directories accessible to the configured container account while keeping them private.

```sh
docker compose up -d --wait workpane
docker compose exec -T workpane test -r /ssh/dev-server/id_ed25519
```

The bind mount supplies credentials. Workpane browses project files directly over SSH using the remote paths in the next step.

## 3. Add the SSH host and approve its key

In **Hosts**, choose **Add SSH host** and enter these values for the example:

| Field | Value |
| --- | --- |
| **Label** | `Dev server` |
| **Hostname** | `dev.example.com` |
| **SSH port** | `22` |
| **SSH username** | `developer` |
| **Authentication** | **Dedicated Ed25519 key** |
| **Credential directory name** | `dev-server` |
| **Allowed roots, one absolute path per line** | `/home/developer/projects` |

**Credential directory name** is the single folder name directly under `SSH_CREDENTIAL_DIR`. With `/ssh` and `dev-server`, Workpane looks for `/ssh/dev-server/id_ed25519`.

**Allowed roots** are existing directories on the remote SSH server. Enter full paths and use one line per root. For example, enter `/home/developer/projects` and add `/srv/team-notes` on a second line if that directory exists and the remote account can access it. Use narrow roots that contain the projects you want to open. You can also use the project directory itself as a root. The SSH account needs permission to traverse parent directories and list each root. Editing requires write access to the project, including the parent directories where Workpane saves files.

Choose **Save host**. When **Key approval required** appears, compare the fingerprint shown in **Host key verification** with the independently verified server fingerprint from step 1. If they match, enter the `SHA256:…` value in **Verified fingerprint** and select **Approve key**. Wait for **Ready**. If the key changes later, confirm the rotation with the server administrator and verify the new fingerprint before approving it.

## 4. Register a project folder

1. Open **Workspaces** and choose **Add workspace** under **Dev server**.
2. Select `/home/developer/projects` and open `my-app/`.
3. Choose **Register this folder**. Workpane recognizes a Git worktree root and can also register an ordinary folder. If you start inside a worktree and Workpane offers **Register Git root**, choose it for Git review or choose **Register as plain folder** to keep the selected subfolder. The Git worktree root must be within an allowed root.

Install Git on the remote server for source control and `ripgrep` for project search. Fetch, pull, and push use the remote account's Git and SSH configuration. Set up that account's upstream credentials separately from the key Workpane uses to connect to the server.

## Use an SSH authentication agent

Start a dedicated agent on the Docker host, load your private key, and authorize the corresponding public key on the server as in step 1:

```sh
eval "$(ssh-agent -s)"
ssh-add /absolute/path/to/id_ed25519
ssh-add -l
```

Confirm the expected key is listed. Run Compose from the same shell so it can use `SSH_AUTH_SOCK`. Mount that socket into Workpane:

```yaml
services:
  workpane:
    environment:
      SSH_AGENT_SOCKET: /run/workpane-ssh-agent.sock
    volumes:
      - type: bind
        source: ${SSH_AUTH_SOCK:?Set SSH_AUTH_SOCK to the dedicated agent socket}
        target: /run/workpane-ssh-agent.sock
        read_only: true
        bind:
          create_host_path: false
```

The container UID needs permission to connect to the socket. Start or recreate Workpane after configuring the mount. In the SSH host form, select **SSH authentication agent** and leave **Credential directory name** blank. Configure remote roots and verify the host fingerprint as above. If you restart the agent and it replaces the socket, update `SSH_AUTH_SOCK` in the Compose shell and recreate the container with `docker compose up -d --force-recreate --wait workpane`.

## Troubleshoot an SSH connection

| Symptom | Check |
| --- | --- |
| **Credential or root unavailable** | Check the read-only mount, exact key filename, and container UID access. If the key is readable, verify that each allowed root exists on the remote server and that the SSH account can browse it. |
| **Authentication failed** | Check the SSH username and port, the matching public key in the remote account's authorized keys, and whether the chosen mode uses a readable unencrypted key or a loaded agent key. |
| **Disconnected · retrying** | Check that the Docker host and container can resolve the hostname and reach the SSH port. Enter the actual hostname and port from the Docker network. |
| **Required host capability unavailable** | Check that the account can run SSH commands and use SFTP. The integration fixture uses Debian 13 and OpenSSH 10.0 with a POSIX shell and GNU utilities. |
| **Host key changed** | Verify the new host fingerprint independently before approving it. |
| Project folder is missing | Check the allowed root and remote directory permissions. Add the Git worktree root or its parent as an allowed root if the checkout is outside the current roots. |

After fixing a connection issue, select **Test connection** in **Hosts**.
