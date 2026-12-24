defmodule LanguageAppWeb.Mobile.AuthController do
  @moduledoc """
  Mobile API authentication: register, login, and logout using bearer tokens
  stored in `users_tokens` (`context: "mobile_api"`, 30-day validity).

  Registration is flat JSON (`username`, `password`, optional
  `password_confirmation`), bypasses Cloudflare Turnstile for the current
  mobile client, auto-accepts the current custom-story terms, and creates a
  `"mobile_api"` token. Rate limits mirror the web limits with mobile-prefixed
  keys so the budgets are isolated.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Accounts
  alias LanguageApp.RateLimiter
  alias LanguageAppWeb.MobileJSON

  @window_ms 5 * 60 * 1000
  @register_ip_limit 5
  @register_username_limit 3
  @login_ip_limit 10
  @login_username_limit 5
  @rate_limit_message "Too many attempts. Please try again later."

  @doc "POST /api/v1/auth/register"
  def register(conn, params) when is_map(params) do
    with :ok <- hit_ip(:mobile_register_ip, conn, @register_ip_limit),
         :ok <- hit_register_username(params["username"]) do
      do_register(conn, params)
    else
      {:limited, retry_after_ms} ->
        MobileJSON.rate_limited(conn, retry_after_ms, @rate_limit_message)
    end
  end

  def register(conn, _params),
    do: MobileJSON.error(conn, 400, "invalid_request", "Invalid request.")

  @doc "POST /api/v1/auth/login"
  def login(conn, params) when is_map(params) do
    with :ok <- hit_ip(:mobile_login_ip, conn, @login_ip_limit) do
      do_login(conn, params)
    else
      {:limited, retry_after_ms} ->
        MobileJSON.rate_limited(conn, retry_after_ms, @rate_limit_message)
    end
  end

  def login(conn, _params),
    do: MobileJSON.error(conn, 400, "invalid_request", "Invalid request.")

  @doc "DELETE /api/v1/auth/session"
  def logout(conn, _params) do
    _ = Accounts.delete_mobile_token(conn.assigns[:mobile_token])
    send_resp(conn, 204, "")
  end

  ## Register

  defp do_register(conn, params) do
    attrs = %{
      "username" => params["username"],
      "password" => params["password"]
    }

    attrs =
      case Map.get(params, "password_confirmation") do
        nil -> attrs
        confirmation -> Map.put(attrs, "password_confirmation", confirmation)
      end

    with {:ok, user} <- Accounts.register_user(attrs),
         {:ok, user} <- accept_current_terms(user) do
      _ = Accounts.record_login(user)
      {token, _token_struct} = Accounts.generate_mobile_token(user)

      conn
      |> put_status(:created)
      |> json(%{token: token, user: MobileJSON.user(user)})
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        MobileJSON.validation_error(conn, changeset)
    end
  end

  defp accept_current_terms(user) do
    case Accounts.accept_terms(user) do
      {:ok, updated} -> {:ok, updated}
      {:error, changeset} -> {:error, changeset}
    end
  end

  ## Login

  defp do_login(conn, %{"username" => username, "password" => password} = _params)
       when is_binary(username) and is_binary(password) do
    normalized = username |> String.trim() |> String.downcase()

    case hit_username(:mobile_login_username, normalized, @login_username_limit) do
      {:limited, retry_after_ms} ->
        MobileJSON.rate_limited(conn, retry_after_ms, @rate_limit_message)

      :ok ->
        case Accounts.authenticate_user(username, password) do
          {:ok, user} ->
            _ = Accounts.record_login(user)
            {token, _token_struct} = Accounts.generate_mobile_token(user)

            conn
            |> put_status(:ok)
            |> json(%{token: token, user: MobileJSON.user(user)})

          :error ->
            invalid_credentials(conn)
        end
    end
  end

  defp do_login(conn, _params) do
    # Missing credentials still count against the IP limit (above) but not the
    # username bucket, and always fail with the generic credential error.
    _ = Accounts.authenticate_user(nil, nil)
    invalid_credentials(conn)
  end

  defp invalid_credentials(conn) do
    MobileJSON.error(conn, 401, "invalid_credentials", "Invalid username or password")
  end

  ## Rate limiting

  defp hit_ip(kind, conn, limit) do
    case RateLimiter.hit({kind, client_ip(conn)}, limit, @window_ms) do
      :ok -> :ok
      {:limited, retry_after_ms} -> {:limited, retry_after_ms}
    end
  end

  defp hit_register_username(username) when is_binary(username) do
    normalized = username |> String.trim() |> String.downcase()

    if normalized == "" do
      :ok
    else
      hit_username(:mobile_register_username, normalized, @register_username_limit)
    end
  end

  defp hit_register_username(_username), do: :ok

  defp hit_username(kind, normalized, limit) do
    case RateLimiter.hit({kind, normalized}, limit, @window_ms) do
      :ok -> :ok
      {:limited, retry_after_ms} -> {:limited, retry_after_ms}
    end
  end

  defp client_ip(conn) do
    conn.remote_ip |> :inet.ntoa() |> to_string()
  rescue
    _ -> "unknown"
  end
end
