defmodule LanguageAppWeb.UserSessionController do
  @moduledoc """
  Handles login (`/users/log-in`) and logout (`/users/log-out`).
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.{Accounts, RateLimiter}
  alias LanguageAppWeb.UserAuth

  @login_window_ms 5 * 60 * 1000
  @login_ip_limit 10
  @login_username_limit 5
  @rate_limit_message "Too many attempts. Please try again later."

  plug :put_noindex

  defp put_noindex(conn, _opts), do: assign(conn, :noindex, true)

  def new(conn, _params) do
    form = Phoenix.Component.to_form(%{"username" => ""}, as: :user)
    render(conn, :new, form: form, page_title: "Log in")
  end

  def create(conn, %{"user" => %{"username" => username, "password" => password}})
      when is_binary(username) and is_binary(password) do
    case check_login_rate_limit(conn, username) do
      :ok ->
        authenticate_and_log_in(conn, username, password)

      {:limited, retry_after_ms} ->
        rate_limited(conn, username, retry_after_ms)
    end
  end

  def create(conn, _params) do
    case check_login_ip_rate_limit(conn) do
      :ok ->
        form = Phoenix.Component.to_form(%{"username" => ""}, as: :user)

        conn
        |> put_flash(:error, "Invalid username or password.")
        |> put_status(:unprocessable_entity)
        |> render(:new, form: form, page_title: "Log in")

      {:limited, retry_after_ms} ->
        rate_limited(conn, "", retry_after_ms)
    end
  end

  defp authenticate_and_log_in(conn, username, password) do
    case Accounts.authenticate_user(username, password) do
      {:ok, user} ->
        conn
        |> put_flash(:info, "Welcome back, #{user.username}!")
        |> UserAuth.log_in_user(user)

      :error ->
        form =
          Phoenix.Component.to_form(%{"username" => String.slice(username, 0, 160)}, as: :user)

        conn
        |> put_flash(:error, "Invalid username or password.")
        |> put_status(:unprocessable_entity)
        |> render(:new, form: form, page_title: "Log in")
    end
  end

  defp check_login_rate_limit(conn, username) do
    normalized_username = username |> String.trim() |> String.downcase()

    with :ok <- check_login_ip_rate_limit(conn),
         :ok <-
           RateLimiter.hit(
             {:login_username, normalized_username},
             @login_username_limit,
             @login_window_ms
           ) do
      :ok
    else
      {:limited, retry_after_ms} -> {:limited, retry_after_ms}
    end
  end

  defp check_login_ip_rate_limit(conn) do
    RateLimiter.hit({:login_ip, client_ip(conn)}, @login_ip_limit, @login_window_ms)
  end

  defp rate_limited(conn, username, retry_after_ms) do
    form = Phoenix.Component.to_form(%{"username" => String.slice(username, 0, 160)}, as: :user)
    retry_after_seconds = max(div(retry_after_ms + 999, 1000), 1)

    conn
    |> put_resp_header("retry-after", Integer.to_string(retry_after_seconds))
    |> put_flash(:error, @rate_limit_message)
    |> put_status(:too_many_requests)
    |> render(:new, form: form, page_title: "Log in")
  end

  defp client_ip(conn) do
    conn.remote_ip |> :inet.ntoa() |> to_string()
  rescue
    _ -> "unknown"
  end

  # Logout is idempotent and requires a CSRF-protected session; it does not
  # verify credentials, so it is intentionally not rate-limited.
  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Logged out successfully.")
    |> UserAuth.log_out_user()
  end
end
