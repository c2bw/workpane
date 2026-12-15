defmodule Workpane.Bootstrap do
  @moduledoc false

  def print_credentials do
    case IO.binread(:stdio, :line) do
      password when is_binary(password) ->
        password = String.trim_trailing(password, "\n")

        unless String.valid?(password) and byte_size(password) in 16..1024 do
          raise "Use a password of at least 16 characters, with a maximum of 1024 bytes"
        end

        {:ok, _} = Application.ensure_all_started(:argon2_elixir)
        hash = Argon2.hash_pwd_salt(password)
        secret = Base.encode64(:crypto.strong_rand_bytes(64))

        IO.puts("SECRET_KEY_BASE='#{secret}'\nADMIN_PASSWORD_HASH='#{hash}'")

      _ ->
        raise "Supply the administrator password on standard input"
    end
  end
end
