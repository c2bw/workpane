import Config

config :workpane, Workpane.Repo, database: Path.expand("../workpane_dev.db", __DIR__)

config :workpane, WorkpaneWeb.Endpoint,
  code_reloader: false,
  debug_errors: true,
  secret_key_base: "development-only-7GfkiFthLWGuvm081-yQe1Dg1hIyNNQIHkRtxi2T1Mo0VQjH"

config :phoenix, :plug_init_mode, :runtime

config :logger, level: :info
