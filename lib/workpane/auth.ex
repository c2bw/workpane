defmodule Workpane.Auth do
  @moduledoc false

  import Ecto.Query
  alias Workpane.Auth.{LoginLimit, Session}
  alias Workpane.Repo

  @session_age 7 * 24 * 60 * 60

  def session_age, do: @session_age

  def authenticate(password, client_key \\ :global)

  def authenticate(password, client_key)
      when is_binary(password) and byte_size(password) in 1..1024 do
    with :ok <- LoginLimit.check(client_key) do
      case password_hash() do
        hash when is_binary(hash) ->
          if Argon2.verify_pass(password, hash) do
            LoginLimit.reset(client_key)
            issue_session(hash)
          else
            LoginLimit.record_failure(client_key)
            {:error, :invalid_credentials}
          end

        _ ->
          LoginLimit.record_failure(client_key)
          {:error, :invalid_credentials}
      end
    end
  end

  def authenticate(_, client_key) do
    with :ok <- LoginLimit.check(client_key) do
      LoginLimit.record_failure(client_key)
      {:error, :invalid_credentials}
    end
  end

  def valid?(token), do: not is_nil(expires_at(token))

  def expires_at(token) when is_binary(token) and byte_size(token) == 43 do
    case password_hash() do
      hash when is_binary(hash) ->
        Repo.one(
          from s in Session,
            where:
              s.token_hash == ^digest(token) and s.credential_hash == ^digest(hash) and
                s.expires_at > ^DateTime.utc_now(:second),
            select: s.expires_at
        )

      _ ->
        nil
    end
  end

  def expires_at(_), do: nil

  def touch(token) when is_binary(token) and byte_size(token) == 43 do
    case password_hash() do
      hash when is_binary(hash) ->
        now = DateTime.utc_now(:second)
        new_expiry = DateTime.add(now, @session_age)

        {count, _} =
          Repo.update_all(
            from(s in Session,
              where:
                s.token_hash == ^digest(token) and s.credential_hash == ^digest(hash) and
                  s.expires_at > ^now
            ),
            set: [expires_at: new_expiry]
          )

        if count > 0, do: new_expiry, else: nil

      _ ->
        nil
    end
  end

  def touch(_), do: nil

  def revoke(token) when is_binary(token) do
    Repo.delete_all(from s in Session, where: s.token_hash == ^digest(token))
    WorkpaneWeb.Endpoint.broadcast(socket_id(token), "disconnect", %{})
    :ok
  end

  def revoke(_), do: :ok

  def socket_id(token), do: "admin:" <> Base.url_encode64(digest(token), padding: false)

  defp issue_session(hash) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    now = DateTime.utc_now(:second)

    Repo.delete_all(
      from s in Session, where: s.expires_at <= ^now or s.credential_hash != ^digest(hash)
    )

    Repo.insert!(%Session{
      token_hash: digest(token),
      credential_hash: digest(hash),
      expires_at: DateTime.add(now, @session_age)
    })

    {:ok, token}
  end

  defp password_hash, do: Application.get_env(:workpane, :admin_password_hash)
  defp digest(bytes), do: :crypto.hash(:sha256, bytes)
end
