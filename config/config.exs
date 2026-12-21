# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :workpane,
  ecto_repos: [Workpane.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configures the endpoint
config :workpane, WorkpaneWeb.Endpoint,
  url: [host: "localhost", scheme: "http", port: 4000],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: WorkpaneWeb.ErrorHTML, json: WorkpaneWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Workpane.PubSub,
  live_view: [signing_salt: "Lw1+4uY+"]

# Configures Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason
config :phoenix, :filter_parameters, {:keep, []}

config :workpane, Workpane.Repo,
  journal_mode: :wal,
  synchronous: :normal,
  temp_store: :memory,
  busy_timeout: 5_000,
  pool_size: 4,
  log: false

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
