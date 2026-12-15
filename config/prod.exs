import Config

# Do not print debug messages in production
config :logger, level: :info

# Runtime production configuration, including reading
# of environment variables, is done on config/runtime.exs.

config :elixir_make, :force_build, exqlite: true

config :workpane, WorkpaneWeb.Endpoint, cache_static_manifest: "priv/static/cache_manifest.json"
