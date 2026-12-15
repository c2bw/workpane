import Config

port = String.to_integer(System.get_env("PORT", "4000"))
host = System.get_env("PHX_HOST", "localhost") |> String.downcase()
scheme = System.get_env("PHX_SCHEME", "http")

default_external_port =
  if scheme == "https",
    do: "443",
    else: System.get_env("WORKPANE_PORT", to_string(port))

external_port =
  case System.get_env("PHX_EXTERNAL_PORT") do
    value when is_binary(value) and value != "" -> String.to_integer(value)
    _ -> String.to_integer(default_external_port)
  end

server? = System.get_env("PHX_SERVER") == "true"

unless scheme in ["http", "https"] and host =~ ~r/\A[a-z0-9][a-z0-9.-]*\z/ and
         port in 1..65_535 and external_port in 1..65_535 do
  raise "Invalid HTTP endpoint configuration"
end

if config_env() != :test do
  config :workpane, :admin_password_hash, System.get_env("ADMIN_PASSWORD_HASH")

  config :workpane, WorkpaneWeb.Endpoint,
    http: [ip: {0, 0, 0, 0}, port: port],
    url: [host: host, scheme: scheme, port: external_port]
end

if config_env() == :prod do
  config :workpane, Workpane.Repo,
    database: System.get_env("DATABASE_PATH", "/data/workpane.sqlite3")

  if server? do
    secret = System.fetch_env!("SECRET_KEY_BASE")
    hash = System.fetch_env!("ADMIN_PASSWORD_HASH")

    unless byte_size(secret) >= 64 and
             hash =~ ~r/\A\$argon2id\$v=19\$m=\d+,t=\d+,p=\d+\$[A-Za-z0-9+\/]+\$[A-Za-z0-9+\/]+\z/ do
      raise "Set SECRET_KEY_BASE and ADMIN_PASSWORD_HASH using the bootstrap command"
    end

    config :workpane, WorkpaneWeb.Endpoint, server: true, secret_key_base: secret
  end
end

config :workpane,
  local_roots: System.get_env("LOCAL_ROOTS", "") |> String.split("\n", trim: true),
  ssh_credential_dir: System.get_env("SSH_CREDENTIAL_DIR", "/ssh"),
  ssh_agent_socket: System.get_env("SSH_AGENT_SOCKET")
