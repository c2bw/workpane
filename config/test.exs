import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :workpane, Workpane.Repo,
  database: Path.expand("../workpane_test.db", __DIR__),
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :workpane, WorkpaneWeb.Endpoint,
  url: [host: "www.example.com", scheme: "http", port: 80],
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "S09oO1uzcFg+WX8LTExqZ6+wvoNrDO6wtatfrqf+WihVAU5ORuD1sNTU83QKK441",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

config :argon2_elixir, t_cost: 1, m_cost: 8

config :workpane, :restore_catalog, false
