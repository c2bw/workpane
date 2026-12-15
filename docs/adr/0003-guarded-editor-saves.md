# 0003. Draft revisions and guarded file replacement

SQLite stores tab order and UTF-16 selection offsets, workspace review preferences, and acknowledged drafts. The draft row tracks its base bytes, SHA-256 hash, file identity, and current revision. Writes compare the expected revision. A stale browser cannot replace a newer acknowledged draft. A saved file clears the matching draft revision, preserving a newer draft if it arrived during the save.

Explicit save uses the same workspace mutation lease as Git. It checks canonical containment, rejects symlink traversal, confirms the file identity and SHA-256 base, and writes an exclusively created temporary sibling. It preserves supported permission bits and verifies compatible ownership. It checks the original again, replaces it with local rename or OpenSSH POSIX SFTP rename, and reads back the new bytes. Local saves sync the temporary file before replacement and the parent directory after replacement where the filesystem supports it. The last-check/rename race remains when another process writes concurrently. A lost response leaves the draft intact.

Support UTF-8, BOM, LF and CRLF. Mixed line endings, special files, hard links and special mode bits receive a clear blocked or read-only state. Ownership changes, ACLs, extended attributes and remote power-loss durability are outside the verified contract. An interrupted remote operation can leave a temporary sibling behind.

The editor loads language modules on demand from the release. CodeMirror owns selection, scroll and in-browser undo. A per-response CSP nonce allows CodeMirror styles while the application continues to serve scripts and language assets locally.
