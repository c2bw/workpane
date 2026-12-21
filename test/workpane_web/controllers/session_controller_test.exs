defmodule WorkpaneWeb.SessionControllerTest do
  use WorkpaneWeb.ConnCase

  import Phoenix.LiveViewTest

  setup do
    hash = Argon2.hash_pwd_salt("a private test password")
    Application.put_env(:workpane, :admin_password_hash, hash)
    Workpane.Auth.LoginLimit.clear()
    on_exit(fn -> Application.delete_env(:workpane, :admin_password_hash) end)
    :ok
  end

  test "readiness queries the migrated database" do
    assert %{"status" => "ready"} = build_conn() |> get(~p"/healthz") |> json_response(200)
  end

  test "rejects unauthenticated access, wrong host and wrong origin" do
    assert redirected_to(get(build_conn(), ~p"/")) == "/login"
    assert response(get(%{build_conn() | host: "other.example"}, ~p"/"), 400)

    assert response(
             get(build_conn() |> put_req_header("origin", "https://other.example"), ~p"/login"),
             403
           )
  end

  test "login reaches LiveView and logout revokes the existing token" do
    form = login_form()

    conn =
      post(form, ~p"/login", %{
        "_csrf_token" => csrf_token(form),
        "password" => "a private test password"
      })

    assert redirected_to(conn) == "/"
    auth_conn = recycle(conn)
    assert {:ok, _view, html} = live(auth_conn, ~p"/")
    assert html =~ "Workspaces"

    session_conn = get(auth_conn, ~p"/")
    saved_cookie = recycle(session_conn)

    assert redirected_to(
             post(recycle(session_conn), ~p"/logout", %{"_csrf_token" => csrf_token(session_conn)})
           ) == "/login"

    assert redirected_to(get(saved_cookie, ~p"/")) == "/login"
  end

  test "login is held to five password checks per window" do
    form = login_form()
    params = %{"_csrf_token" => csrf_token(form), "password" => "wrong password"}

    for _ <- 1..5 do
      assert html_response(post(recycle(form), ~p"/login", params), 401) =~ "Incorrect password"
    end

    assert html_response(post(recycle(form), ~p"/login", params), 429) =~
             "Too many sign-in attempts"

    # A different client IP is not locked out by another client's failed attempts.
    other_form = get(%{build_conn() | remote_ip: {10, 0, 0, 2}}, ~p"/login")

    other_conn =
      post(%{recycle(other_form) | remote_ip: {10, 0, 0, 2}}, ~p"/login", %{
        "_csrf_token" => csrf_token(other_form),
        "password" => "a private test password"
      })

    assert redirected_to(other_conn) == "/"
  end

  test "session cookie lasts 7 days and rolls forward on authenticated access" do
    form = login_form()

    login_conn =
      post(form, ~p"/login", %{
        "_csrf_token" => csrf_token(form),
        "password" => "a private test password"
      })

    assert redirected_to(login_conn) == "/"
    assert login_conn.resp_cookies["_workpane_session"].max_age == 604_800

    [session] = Workpane.Repo.all(Workpane.Auth.Session)
    near_expiry = DateTime.add(DateTime.utc_now(:second), 3600)

    Workpane.Repo.update_all(
      Workpane.Auth.Session,
      set: [expires_at: near_expiry]
    )

    refreshed_conn = get(recycle(login_conn), ~p"/")
    assert html_response(refreshed_conn, 200) =~ "Workspaces"
    assert refreshed_conn.resp_cookies["_workpane_session"].max_age == 604_800

    [updated_session] = Workpane.Repo.all(Workpane.Auth.Session)
    assert updated_session.token_hash == session.token_hash
    assert DateTime.diff(updated_session.expires_at, DateTime.utc_now(:second)) > 6 * 86_400

    expired_at = DateTime.add(DateTime.utc_now(:second), -10)
    Workpane.Repo.update_all(Workpane.Auth.Session, set: [expires_at: expired_at])

    expired_conn = get(recycle(refreshed_conn), ~p"/")
    assert redirected_to(expired_conn) == "/login"
  end

  defp login_form, do: get(build_conn(), ~p"/login")

  defp csrf_token(conn) do
    [_, token] =
      Regex.run(~r/<meta name="csrf-token" content="([^"]+)"/, html_response(conn, 200))

    token
  end
end
