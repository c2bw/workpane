defmodule Workpane.Repo do
  use Ecto.Repo, otp_app: :workpane, adapter: Ecto.Adapters.SQLite3

  def prepare_file do
    alias Exqlite.Sqlite3

    with {:ok, connection} <- Sqlite3.open(Keyword.fetch!(config(), :database)) do
      try do
        with :ok <- Sqlite3.set_busy_timeout(connection, 5_000) do
          Sqlite3.execute(connection, "PRAGMA journal_mode = WAL")
        end
      after
        Sqlite3.close(connection)
      end
    end
  end
end
