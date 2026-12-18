defmodule LanguageAppWeb.AuthFlowTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Accounts
  alias LanguageApp.RateLimiter

  @password "password1234"

  defp set_now(ms) do
    RateLimiter.set_clock(fn -> ms end)
  end

  defp document(conn, status) do
    conn
    |> html_response(status)
    |> LazyHTML.from_document()
  end

  defp has_selector?(document, selector) do
    document |> LazyHTML.query(selector) |> Enum.count() > 0
  end

  defp put_turnstile(overrides) do
    previous = Application.get_env(:language_app, :turnstile)

    Application.put_env(
      :language_app,
      :turnstile,
      Keyword.merge(previous || [], overrides)
    )

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:language_app, :turnstile)
      else
        Application.put_env(:language_app, :turnstile, previous)
      end
    end)
  end

  defp registration_params(username) do
    %{
      "user" => %{
        "username" => username,
        "password" => @password,
        "password_confirmation" => @password
      }
    }
  end

  describe "GET /users/register" do
    test "renders the registration form", %{conn: conn} do
      conn = get(conn, ~p"/users/register")
      document = document(conn, 200)

      assert has_selector?(document, "#registration-form")
      assert has_selector?(document, "#registration-form input[name='user[username]']")
      assert has_selector?(document, "#registration-form input[name='user[password]']")

      assert has_selector?(
               document,
               "#registration-form input[name='user[password_confirmation]']"
             )

      assert has_selector?(document, "#registration-form input[name='_csrf_token']")
      assert has_selector?(document, "#registration-form #turnstile-widget.cf-turnstile")
      assert has_selector?(document, "#turnstile-widget[data-sitekey]")
      assert has_selector?(document, "#registration-submit")
      assert has_selector?(document, "a[href='/users/log-in']")
    end
  end

  describe "POST /users/register Turnstile verification" do
    setup do
      RateLimiter.reset()
      set_now(5_000_000)
      :ok
    end

    test "rejects a missing Turnstile token", %{conn: conn} do
      put_turnstile(verify: true)

      conn = post(conn, ~p"/users/register", registration_params("missing_token"))

      assert response(conn, 422)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Security check failed"
      assert Accounts.get_user_by_username("missing_token") == nil
    end

    test "rejects a failed Turnstile verification and sends the token to Cloudflare", %{
      conn: conn
    } do
      test_pid = self()

      put_turnstile(
        verify: true,
        site_key: "test-site-key",
        secret_key: "test-secret-key",
        http_client: fn url, opts ->
          send(test_pid, {:turnstile_request, url, opts})

          {:ok,
           %{
             status: 200,
             body: %{"success" => false, "error-codes" => ["invalid-input-response"]}
           }}
        end
      )

      conn =
        post(
          conn,
          ~p"/users/register",
          Map.put(registration_params("bad_captcha"), "cf-turnstile-response", "bad-token")
        )

      assert response(conn, 422)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) =~ "Security check failed"
      assert Accounts.get_user_by_username("bad_captcha") == nil

      assert_receive {:turnstile_request, url, opts}
      assert url == "https://challenges.cloudflare.com/turnstile/v0/siteverify"
      assert opts[:form][:secret] == "test-secret-key"
      assert opts[:form][:response] == "bad-token"
      assert opts[:form][:remoteip] == "127.0.0.1"
    end

    test "creates the account when Turnstile verification succeeds", %{conn: conn} do
      put_turnstile(
        verify: true,
        site_key: "test-site-key",
        secret_key: "test-secret-key",
        http_client: fn _url, _opts ->
          {:ok, %{status: 200, body: %{"success" => true}}}
        end
      )

      conn =
        post(
          conn,
          ~p"/users/register",
          Map.put(registration_params("captcha_ok"), "cf-turnstile-response", "good-token")
        )

      assert redirected_to(conn) == "/"
      assert Accounts.get_user_by_username("captcha_ok") != nil
    end
  end

  describe "POST /users/register" do
    test "creates a user, logs them in, and redirects to /", %{conn: conn} do
      conn =
        post(conn, ~p"/users/register", %{
          "user" => %{
            "username" => "New_Learner",
            "password" => @password,
            "password_confirmation" => @password
          }
        })

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Welcome, new_learner!"

      token = get_session(conn, :user_token)
      assert is_binary(token)

      assert {user, %DateTime{}} = Accounts.get_user_by_session_token(token)
      assert user.username == "new_learner"
      assert Accounts.get_user_by_username("new_learner").id == user.id
      refute user.hashed_password == @password

      # Flash survives the redirect and is rendered in the layout
      follow_up = conn |> recycle() |> get(~p"/")
      assert has_selector?(document(follow_up, 200), "#flash-info")
    end

    test "re-renders the form with errors for invalid input", %{conn: conn} do
      conn =
        post(conn, ~p"/users/register", %{
          "user" => %{
            "username" => "ab",
            "password" => "short",
            "password_confirmation" => "mismatch"
          }
        })

      assert response(conn, 422)
      document = document(conn, 422)

      assert has_selector?(document, "#registration-form")
      assert has_selector?(document, "#registration-form .text-error")
      assert Accounts.list_users() == []
    end

    test "re-renders the form with errors for a duplicate username", %{conn: conn} do
      user_fixture(%{username: "taken_name"})

      conn =
        post(conn, ~p"/users/register", %{
          "user" => %{"username" => "TAKEN_NAME", "password" => @password}
        })

      assert response(conn, 422)
      document = document(conn, 422)

      assert has_selector?(document, "#registration-form")
      assert has_selector?(document, "#registration-form .text-error")
      assert length(Accounts.list_users()) == 1
    end

    test "handles missing params gracefully", %{conn: conn} do
      conn = post(conn, ~p"/users/register", %{})
      assert response(conn, 422)
      assert has_selector?(document(conn, 422), "#registration-form")
    end

    test "rate limits registration attempts per IP and recovers after reset", %{conn: conn} do
      set_now(1_000_000)

      for i <- 1..5 do
        conn =
          post(conn, ~p"/users/register", %{
            "user" => %{"username" => "new_user_#{i}", "password" => "short"}
          })

        assert response(conn, 422)
      end

      limited =
        post(conn, ~p"/users/register", %{
          "user" => %{
            "username" => "valid_new_user",
            "password" => @password,
            "password_confirmation" => @password
          }
        })

      assert response(limited, 429)

      assert Phoenix.Flash.get(limited.assigns.flash, :error) ==
               "Too many attempts. Please try again later."

      assert has_selector?(document(limited, 429), "#registration-form")
      assert Accounts.get_user_by_username("valid_new_user") == nil
      assert is_binary(get_resp_header(limited, "retry-after") |> List.first())

      assert :ok = RateLimiter.reset()

      ok =
        post(conn, ~p"/users/register", %{
          "user" => %{
            "username" => "valid_new_user",
            "password" => @password,
            "password_confirmation" => @password
          }
        })

      assert redirected_to(ok) == "/"
      assert Accounts.get_user_by_username("valid_new_user") != nil
    end

    test "rate limits repeated registration attempts for the same username", %{conn: conn} do
      set_now(1_500_000)

      for _ <- 1..3 do
        conn =
          post(conn, ~p"/users/register", %{
            "user" => %{"username" => "target_name", "password" => "short"}
          })

        assert response(conn, 422)
      end

      limited =
        post(conn, ~p"/users/register", %{
          "user" => %{
            "username" => "TARGET_NAME",
            "password" => @password,
            "password_confirmation" => @password
          }
        })

      assert response(limited, 429)

      assert Phoenix.Flash.get(limited.assigns.flash, :error) ==
               "Too many attempts. Please try again later."

      assert Accounts.get_user_by_username("target_name") == nil
    end
  end

  describe "GET /users/log-in" do
    test "renders the login form", %{conn: conn} do
      conn = get(conn, ~p"/users/log-in")
      document = document(conn, 200)

      assert has_selector?(document, "#login-form")
      assert has_selector?(document, "#login-form input[name='user[username]']")
      assert has_selector?(document, "#login-form input[name='user[password]']")
      assert has_selector?(document, "#login-form input[name='_csrf_token']")
      assert has_selector?(document, "#login-submit")
      assert has_selector?(document, "a[href='/users/register']")
    end
  end

  describe "POST /users/log-in" do
    setup do
      %{user: user_fixture(%{username: "reader_one", password: @password})}
    end

    test "logs in with valid credentials and redirects to /", %{conn: conn, user: user} do
      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"username" => "READER_ONE", "password" => @password}
        })

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Welcome back, reader_one!"

      token = get_session(conn, :user_token)
      assert is_binary(token)
      assert {resolved, _} = Accounts.get_user_by_session_token(token)
      assert resolved.id == user.id

      # The session cookie is persistent and lasts as long as the DB token.
      cookie = conn.resp_cookies["_language_app_key"]
      assert cookie.max_age == 14 * 24 * 60 * 60
    end

    test "rejects a wrong password without leaking details", %{conn: conn, user: _user} do
      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"username" => "reader_one", "password" => "wrong-password"}
        })

      assert response(conn, 422)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid username or password."
      refute get_session(conn, :user_token)
      assert has_selector?(document(conn, 422), "#login-form")
    end

    test "rejects an unknown username with the same message", %{conn: conn} do
      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"username" => "nobody_here", "password" => @password}
        })

      assert response(conn, 422)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid username or password."
      refute get_session(conn, :user_token)
    end

    test "redirects to the stored return-to path after login", %{conn: conn, user: _user} do
      conn = get(conn, ~p"/vocab")
      assert redirected_to(conn) == "/users/log-in"
      assert get_session(conn, :user_return_to) == "/vocab"

      conn =
        conn
        |> recycle()
        |> post(~p"/users/log-in", %{
          "user" => %{"username" => "reader_one", "password" => @password}
        })

      assert redirected_to(conn) == "/vocab"
      refute get_session(conn, :user_return_to)
    end

    test "rate limits repeated attempts for a username, then recovers after the window", %{
      conn: conn,
      user: _user
    } do
      set_now(2_000_000)

      for _ <- 1..5 do
        conn =
          post(conn, ~p"/users/log-in", %{
            "user" => %{"username" => "reader_one", "password" => "wrong-password"}
          })

        assert response(conn, 422)
        assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid username or password."
      end

      limited =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"username" => "reader_one", "password" => @password}
        })

      assert response(limited, 429)

      assert Phoenix.Flash.get(limited.assigns.flash, :error) ==
               "Too many attempts. Please try again later."

      refute get_session(limited, :user_token)
      assert has_selector?(document(limited, 429), "#login-form")
      assert is_binary(get_resp_header(limited, "retry-after") |> List.first())

      # After the 5 minute window, the correct password succeeds again.
      set_now(2_000_000 + 300_001)

      success =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"username" => "reader_one", "password" => @password}
        })

      assert redirected_to(success) == "/"
      assert Phoenix.Flash.get(success.assigns.flash, :info) == "Welcome back, reader_one!"
      assert is_binary(get_session(success, :user_token))
    end

    test "successful login works again after a rate limiter reset", %{conn: conn, user: _user} do
      set_now(3_000_000)

      for _ <- 1..5 do
        conn =
          post(conn, ~p"/users/log-in", %{
            "user" => %{"username" => "reader_one", "password" => "wrong-password"}
          })

        assert response(conn, 422)
      end

      limited =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"username" => "reader_one", "password" => @password}
        })

      assert response(limited, 429)

      assert :ok = RateLimiter.reset()

      success =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"username" => "reader_one", "password" => @password}
        })

      assert redirected_to(success) == "/"
      assert is_binary(get_session(success, :user_token))
    end

    test "rate limits login attempts per IP across different usernames", %{conn: conn} do
      set_now(4_000_000)

      for i <- 1..10 do
        conn =
          post(conn, ~p"/users/log-in", %{
            "user" => %{"username" => "unknown_#{i}", "password" => @password}
          })

        assert response(conn, 422)
      end

      limited =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"username" => "unknown_final", "password" => @password}
        })

      assert response(limited, 429)

      assert Phoenix.Flash.get(limited.assigns.flash, :error) ==
               "Too many attempts. Please try again later."

      refute get_session(limited, :user_token)
    end
  end

  describe "DELETE /users/log-out" do
    test "revokes the session token and redirects to /", %{conn: conn} do
      user = user_fixture(%{username: "log_me_out", password: @password})

      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"username" => "log_me_out", "password" => @password}
        })

      token = get_session(conn, :user_token)
      assert {resolved, _} = Accounts.get_user_by_session_token(token)
      assert resolved.id == user.id

      conn = delete(conn, ~p"/users/log-out")

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Logged out successfully."
      refute get_session(conn, :user_token)
      assert Accounts.get_user_by_session_token(token) == nil
    end

    test "without a session still redirects to /", %{conn: conn} do
      conn = delete(conn, ~p"/users/log-out")
      assert redirected_to(conn) == "/"
    end
  end

  describe "redirects for authenticated users" do
    setup :register_and_log_in_user

    test "auth pages redirect signed-in users to /", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/users/log-in")) == "/"
      assert redirected_to(get(conn, ~p"/users/register")) == "/"
    end
  end

  describe "protected routes when signed out" do
    test "redirect to /users/log-in and remember where the user was going", %{conn: _conn} do
      for path <- ["/vocab", "/settings", "/account"] do
        conn = get(build_conn(), path)

        assert redirected_to(conn) == "/users/log-in",
               "expected #{path} to redirect to login"

        assert get_session(conn, :user_return_to) == path

        assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
                 "You must log in to access this page."
      end
    end
  end

  describe "layout shell" do
    test "renders the bottom nav and flash container on public pages", %{conn: conn} do
      conn = get(conn, ~p"/")
      document = document(conn, 200)

      assert has_selector?(document, "#bottom-nav")
      assert has_selector?(document, "#nav-library[href='/']")
      assert has_selector?(document, "#nav-vocab[href='/vocab']")
      assert has_selector?(document, "#nav-settings[href='/settings']")
      assert has_selector?(document, "#nav-account[href='/users/log-in']")
      assert has_selector?(document, "#flash-group")
      assert has_selector?(document, "#library-page")
    end

    test "shows the account link when signed in", %{conn: conn} do
      conn = register_and_log_in_user(%{conn: conn}).conn
      conn = get(conn, ~p"/")
      document = document(conn, 200)
      assert has_selector?(document, "#nav-account[href='/account']")
    end

    test "auth pages hide the bottom nav", %{conn: conn} do
      conn = get(conn, ~p"/users/log-in")
      document = document(conn, 200)
      refute has_selector?(document, "#bottom-nav")
      assert has_selector?(document, "#flash-group")
    end
  end
end
