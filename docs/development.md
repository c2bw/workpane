# Development

Use the Elixir, Erlang/OTP, and Node.js versions in [`.tool-versions`](../.tool-versions). On Linux, have Git and a native build toolchain available. Install Hex and Rebar if your Mix setup does not already have them.

```sh
mix local.hex --force
mix local.rebar --force
mix setup
npm --prefix assets ci
npm --prefix assets run build

export PHX_HOST=localhost
export ADMIN_PASSWORD_HASH="$(mix run --no-start --no-compile -e 'IO.write(Argon2.hash_pwd_salt("your-dev-password"))')"
export LOCAL_ROOTS=/absolute/path/to/projects
mix phx.server
```

Open [http://localhost:4000](http://localhost:4000). The development server binds to all interfaces on port 4000 by default. Use `PORT` to change the listener and `PHX_HOST` to match the hostname in your browser. Rebuild the assets with `npm --prefix assets run build` after frontend changes.

## Verification

Run the following from the checkout:

```sh
mix deps.get
mix format --check-formatted
mix compile --warnings-as-errors
mix test
npm --prefix assets ci
npm --prefix assets run check
npm --prefix assets test
npm --prefix assets run build
```

The integration suites use isolated Docker fixtures. The SSH suite uses the OpenSSH client tools. The browser suite uses Chromium and also needs OpenSSL.

```sh
scripts/test-ssh
docker build -t workpane:local .
npx --prefix assets playwright install --with-deps chromium
scripts/test-release
```

If you already have Chrome or Chromium, set `WORKPANE_TEST_CHROME` to its executable to use it for the release suite. Set `WORKPANE_TEST_SCREENSHOTS=docs/screenshots` to refresh the README images from the fixture.

## Publish container images

[GitHub Actions](../.github/workflows/ci.yml) runs verification on native Linux AMD64 and ARM64 runners. Pushes to `main` publish the tested images to `ghcr.io/<owner>/<repo>` under `sha-<full commit SHA>` and update `latest` after both architectures pass. A pushed release tag such as `v0.1.0` publishes the corresponding versioned image. Stable release tags also update `latest`. A prerelease tag such as `v0.1.0-rc.1` publishes its version and architecture-specific tags.

After the first successful publication, set the GHCR package visibility to public if anonymous pulls are intended. Verify both architectures in the manifest and try the pull from a Docker client without GHCR credentials. If you intend an open-source release, choose a project license. [GitHub package visibility](https://docs.github.com/en/packages/learn-github-packages/configuring-a-packages-access-control-and-visibility)

```sh
docker buildx imagetools inspect ghcr.io/c2bw/workpane:v0.1.0
docker buildx imagetools inspect ghcr.io/c2bw/workpane:latest
docker pull ghcr.io/c2bw/workpane:latest
```

Compose defaults to `ghcr.io/c2bw/workpane`. Set `WORKPANE_IMAGE` to a full image reference when deploying from a fork or another registry. The [GitLab pipeline](../.gitlab-ci.yml) builds and pushes its own `latest` and commit SHA tags on `main`.
