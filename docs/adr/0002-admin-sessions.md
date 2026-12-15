# 0002. Single administrator and durable sessions

Use one deployment-managed Argon2id credential and browser sessions with a rolling seven-day expiry. Bootstrap creates the credential hash and signing secret once. The browser holds a signed session cookie, and SQLite contains SHA-256 digests of the random session tokens. Recreating the container with its original configuration and volume preserves active sessions. Logging out revokes the token in SQLite and disconnects its LiveView socket. Changing the password hash invalidates sessions tied to the previous credential.

Enforce the external hostname and WebSocket Origin policy, CSRF on forms and LiveView connection, and authorization on HTTP, socket, and LiveView event entry points. Use a single rolling-window sign-in limiter for the private single-administrator deployment. It needs no forwarded client IP and bounds Argon2 checks for all clients together. The limit resets when the process restarts.

[LiveView security model](https://phoenix-live-view.hexdocs.pm/security-model.html)
