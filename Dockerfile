FROM node:22.23.2-bookworm-slim@sha256:48e4b67d85f87bd551df43704e24d252f56cc5f8e9718841aace50f19948f0f9 AS node
FROM mirror.gcr.io/hexpm/elixir:1.20.2-erlang-29.0.4-debian-trixie-20260713-slim@sha256:5a4f24baf7f8963e4e03d0f63bf7d0e44babd1891ce9415b68e4c61846aab7b2 AS build

RUN apt-get update && apt-get install -y --no-install-recommends build-essential ca-certificates git \
    && rm -rf /var/lib/apt/lists/*
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm

WORKDIR /app
ENV MIX_ENV=prod ERL_FLAGS="+S 4:4" REBUILD_ERLEXEC=1
RUN mix local.hex --force && mix local.rebar --force
COPY mix.exs mix.lock ./
COPY config/config.exs config/prod.exs config/
RUN mix deps.get --only prod && mix deps.compile
COPY assets/package*.json assets/
RUN npm --prefix assets ci
COPY assets assets/
COPY lib lib/
COPY priv priv/
COPY config/runtime.exs config/
RUN npm --prefix assets run build -- --minify \
    && mix compile --warnings-as-errors && mix phx.digest && mix release

FROM mirror.gcr.io/library/debian:trixie-20260713-slim@sha256:020c0d20b9880058cbe785a9db107156c3c75c2ac944a6aa7ab59f2add76a7bd
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl git openssh-client ripgrep inotify-tools libstdc++6 libncurses6 libssl3t64 libsctp1 \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -m 0700 -o 1000 -g 1000 /data
WORKDIR /app
COPY --from=build /app/_build/prod/rel/workpane ./
ENV HOME=/data SHELL=/bin/sh LANG=C.UTF-8 LC_ALL=C.UTF-8 \
    RELEASE_TMP=/tmp/workpane ERL_FLAGS="+S 4:4" PHX_SERVER=true
USER 1000:1000
EXPOSE 4000
CMD ["bin/workpane", "start"]
