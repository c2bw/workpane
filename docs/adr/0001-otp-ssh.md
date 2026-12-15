# 0001. OTP SSH for OpenSSH hosts

## Decision

Use the OTP 29.0.4 SSH client directly for exec and SFTP. One authenticated connection supports separate channels. The same allowlist selects local executables and remote commands. Local execution uses erlexec for native argv, separate output streams, and process-group cleanup. Remote execution uses one POSIX argument encoder and coreutils `timeout` on the target Linux host, with fixed command construction.

The key callback returns a candidate for an unknown or changed key and aborts the connection. Approval records the exact key blob, key type, SHA-256 fingerprint, host, port, and approval time in SQLite. Host-key rotation requires an explicit approval against the previously stored blob. The connection callback never stores keys. Support dedicated unencrypted OpenSSH Ed25519 keys named `id_ed25519`, or an explicit SSH authentication-agent socket. The OpenSSH integration fixture loads an encrypted Ed25519 key into its agent before connecting. The application opens no forwarded agent channel or PTY.

Exec captures stdout and stderr separately, with bounded bytes per stream, an SSH flow-control window, and a wall-clock deadline. The server-side deadline lets idle processes release their OpenSSH session even if their client channel has already closed. The transport reports `outcome_unknown` if a sent mutation loses its response. A timeout does not establish that the remote operation had no effect.

On Debian 13 with OpenSSH 10.0, OTP SFTP 3 automatically uses the server’s `posix-rename@openssh.com` extension. The fixture verifies replacement of an existing target with exact binary contents and mode bits. Use `mktemp` in the destination directory to obtain an exclusively created temporary regular file with mode 0600. OTP’s SFTP open API lacks an exclusive-create mode in this version. Guarded writes independently validate target identity, bytes, type, and scope before replacement. See [ADR 0003](0003-guarded-editor-saves.md). The last-check/rename race remains when another process writes concurrently. SFTP replacement is verified for the fixture server and filesystem. Metadata beyond tested mode bits and durability across a remote power loss remain unverified.

[OTP SSH connection API](https://www.erlang.org/docs/29/apps/ssh/ssh_connection.html) · [OTP SFTP API](https://www.erlang.org/docs/29/apps/ssh/ssh_sftp.html) · [OpenSSH extension protocol](https://github.com/openssh/openssh-portable/blob/master/PROTOCOL)
