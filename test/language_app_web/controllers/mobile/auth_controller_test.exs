defmodule LanguageAppWeb.Mobile.AuthControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  import Ecto.Query

  alias LanguageApp.Accounts
  alias LanguageApp.Accounts.UserToken
  alias LanguageApp.RateLimiter
  alias LanguageApp.Repo

  @password "password1234"

  describe "POST /api/v1/auth/register" do
    test "registers a user, auto-accepts terms, returns 201 token + user" do
      conn =
        post(build_conn(), "/api/v1/auth/register", %{
          "username" => "mobile_new",
          "password" => @password,
          "password_confirmation" => @password
        })

      assert conn.status == 201
      assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
      assert get_resp_header(conn, "set-cookie") == []

      body = json_response(conn, 201)
      assert is_binary(body["token"]) and body["token"] != ""

      user = Accounts.get_user_by_username("mobile_new")
      assert body["user"]["id"] == user.id
      assert body["user"]["username"] == "mobile_new"
      assert body["user"]["credits"] == 150
      assert is_binary(body["user"]["termsAcceptedAt"])
      assert is_binary(body["user"]["createdAt"])

      assert Accounts.terms_accepted?(user)
      assert user.terms_accepted_at != nil
      assert user.terms_version == LanguageApp.Terms.current_version()

      assert %{id: lookup_id} = Accounts.get_user_by_mobile_token(body["token"])
      assert lookup_id == user.id

      token_row = Repo.one(from t in UserToken, where: t.user_id == ^user.id)
      assert token_row.context == "mobile_api"

      # No web session token or cookie is created by mobile registration.
      session_tokens =
        Repo.aggregate(
          from(t in UserToken, where: t.user_id == ^user.id and t.context == "session"),
          :count,
          :id
        )

      assert session_tokens == 0
    end

    test "password_confirmation is optional" do
      conn =
        post(build_conn(), "/api/v1/auth/register", %{
          "username" => "no_confirm",
          "password" => @password
        })

      assert conn.status == 201
      assert Accounts.get_user_by_username("no_confirm")
    end

    test "returns 422 validation_error with fields for invalid username/password" do
      conn =
        post(build_conn(), "/api/v1/auth/register", %{
          "username" => "x",
          "password" => "short"
        })

      assert conn.status == 422
      body = json_response(conn, 422)
      assert body["error"]["code"] == "validation_error"
      assert is_binary(body["error"]["message"])
      assert "username" in Map.keys(body["error"]["fields"])
      assert "password" in Map.keys(body["error"]["fields"])
      assert is_list(body["error"]["fields"]["username"])
      assert Accounts.get_user_by_username("x") == nil
    end

    test "returns 422 with password_confirmation field when confirmation mismatches" do
      conn =
        post(build_conn(), "/api/v1/auth/register", %{
          "username" => "confirm_user",
          "password" => @password,
          "password_confirmation" => "different1234"
        })

      assert conn.status == 422
      body = json_response(conn, 422)
      fields = body["error"]["fields"]
      assert "password_confirmation" in Map.keys(fields)
      assert "does not match password" in fields["password_confirmation"]
      assert Accounts.get_user_by_username("confirm_user") == nil
    end

    test "returns 422 for duplicate username (case-insensitive)" do
      user = user_fixture(%{username: "learner_one"})

      conn =
        post(build_conn(), "/api/v1/auth/register", %{
          "username" => "LEARNER_ONE",
          "password" => @password
        })

      assert conn.status == 422
      body = json_response(conn, 422)
      assert "has already been taken" in body["error"]["fields"]["username"]
      assert Accounts.get_user_by_username("learner_one").id == user.id
    end

    test "bypasses Turnstile verification even when enabled" do
      original = Application.get_env(:language_app, :turnstile)
      on_exit(fn -> Application.put_env(:language_app, :turnstile, original) end)

      Application.put_env(
        :language_app,
        :turnstile,
        Keyword.put(original, :verify, true)
      )

      conn =
        post(build_conn(), "/api/v1/auth/register", %{
          "username" => "no_turnstile",
          "password" => @password
        })

      assert conn.status == 201
      assert Accounts.get_user_by_username("no_turnstile")
    end

    test "rate limits registration by IP (5 per window) with Retry-After" do
      for i <- 1..5 do
        conn =
          post(build_conn(), "/api/v1/auth/register", %{
            "username" => "ab#{i}",
            "password" => "short"
          })

        assert conn.status == 422
      end

      limited =
        post(build_conn(), "/api/v1/auth/register", %{
          "username" => "valid_after_limit",
          "password" => @password
        })

      assert limited.status == 429
      assert [retry_after] = get_resp_header(limited, "retry-after")
      assert retry_after =~ ~r/^\d+$/
      body = json_response(limited, 429)
      assert body["error"]["code"] == "rate_limited"
      assert Accounts.get_user_by_username("valid_after_limit") == nil

      RateLimiter.reset()

      retry =
        post(build_conn(), "/api/v1/auth/register", %{
          "username" => "valid_after_limit",
          "password" => @password
        })

      assert retry.status == 201
    end

    test "rate limits registration by normalized username (3 per window)" do
      for _ <- 1..3 do
        conn =
          post(build_conn(), "/api/v1/auth/register", %{
            "username" => "target_name",
            "password" => "short"
          })

        assert conn.status == 422
      end

      limited =
        post(build_conn(), "/api/v1/auth/register", %{
          "username" => "TARGET_NAME",
          "password" => @password
        })

      assert limited.status == 429
      body = json_response(limited, 429)
      assert body["error"]["code"] == "rate_limited"
      assert Accounts.get_user_by_username("target_name") == nil
    end
  end

  describe "POST /api/v1/auth/login" do
    test "returns 200 token + user and records login without creating a session token" do
      user = user_fixture(%{username: "mobile_login", password: @password})

      conn =
        post(build_conn(), "/api/v1/auth/login", %{
          "username" => "mobile_login",
          "password" => @password
        })

      assert conn.status == 200
      assert get_resp_header(conn, "set-cookie") == []
      body = json_response(conn, 200)
      assert is_binary(body["token"])
      assert body["user"]["id"] == user.id
      assert body["user"]["username"] == "mobile_login"
      assert body["user"]["credits"] == 150

      assert %{id: id} = Accounts.get_user_by_mobile_token(body["token"])
      assert id == user.id

      session_tokens =
        Repo.aggregate(
          from(t in UserToken, where: t.user_id == ^user.id and t.context == "session"),
          :count,
          :id
        )

      assert session_tokens == 0

      reloaded = Accounts.get_user(user.id)
      assert reloaded.last_login_at != nil
    end

    test "returns 401 invalid_credentials for wrong password or unknown user" do
      _user = user_fixture(%{username: "known_user", password: @password})

      wrong =
        post(build_conn(), "/api/v1/auth/login", %{
          "username" => "known_user",
          "password" => "wrong-password"
        })

      assert wrong.status == 401
      body = json_response(wrong, 401)
      assert body["error"]["code"] == "invalid_credentials"
      assert body["error"]["message"] == "Invalid username or password"

      unknown =
        post(build_conn(), "/api/v1/auth/login", %{
          "username" => "missing_user",
          "password" => @password
        })

      assert unknown.status == 401
      assert json_response(unknown, 401)["error"]["code"] == "invalid_credentials"
    end

    test "missing credentials return 401 without hitting the username bucket" do
      conn = post(build_conn(), "/api/v1/auth/login", %{})
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "invalid_credentials"
    end

    test "rate limits login by IP (10 per window) with Retry-After" do
      for i <- 1..10 do
        conn =
          post(build_conn(), "/api/v1/auth/login", %{
            "username" => "unknown_#{i}",
            "password" => @password
          })

        assert conn.status == 401
      end

      limited =
        post(build_conn(), "/api/v1/auth/login", %{
          "username" => "unknown_11",
          "password" => @password
        })

      assert limited.status == 429
      assert [retry_after] = get_resp_header(limited, "retry-after")
      assert retry_after =~ ~r/^\d+$/
      assert json_response(limited, 429)["error"]["code"] == "rate_limited"
    end

    test "rate limits login by normalized username (5 per window)" do
      _user = user_fixture(%{username: "limit_login", password: @password})

      for _ <- 1..5 do
        conn =
          post(build_conn(), "/api/v1/auth/login", %{
            "username" => "limit_login",
            "password" => "wrong-password"
          })

        assert conn.status == 401
      end

      limited =
        post(build_conn(), "/api/v1/auth/login", %{
          "username" => "LIMIT_LOGIN",
          "password" => @password
        })

      assert limited.status == 429
      assert json_response(limited, 429)["error"]["code"] == "rate_limited"
    end
  end

  describe "DELETE /api/v1/auth/session" do
    test "revokes only the presented mobile token and returns 204 no body" do
      user = user_fixture(%{username: "logout_user", password: @password})
      {token1, _} = Accounts.generate_mobile_token(user)
      {token2, _} = Accounts.generate_mobile_token(user)
      {session_token, _} = Accounts.generate_user_session_token(user)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token1}")
        |> delete("/api/v1/auth/session")

      assert conn.status == 204
      assert conn.resp_body == ""

      assert Accounts.get_user_by_mobile_token(token1) == nil
      assert %{id: id} = Accounts.get_user_by_mobile_token(token2)
      assert id == user.id

      assert {session_user, _} = Accounts.get_user_by_session_token(session_token)
      assert session_user.id == user.id
    end

    test "requires a valid bearer token and returns a 401 envelope" do
      conn = delete(build_conn(), "/api/v1/auth/session")
      assert conn.status == 401
      body = json_response(conn, 401)
      assert body["error"]["code"] == "unauthorized"

      invalid =
        build_conn()
        |> put_req_header("authorization", "Bearer not-real")
        |> delete("/api/v1/auth/session")

      assert invalid.status == 401
    end

    test "logout is idempotent for an already-revoked token only as 401 on retry" do
      user = user_fixture(%{username: "logout_twice", password: @password})
      {token, _} = Accounts.generate_mobile_token(user)

      first =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> delete("/api/v1/auth/session")

      assert first.status == 204

      second =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> delete("/api/v1/auth/session")

      assert second.status == 401
    end
  end
end
