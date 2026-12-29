defmodule LanguageAppWeb.UserRegistrationController do
  @moduledoc """
  Handles username/password registration (`/users/register`).

  On success the new user is logged in immediately and redirected to `/` (or
  the stored `:user_return_to`). On validation failure the form is re-rendered
  with changeset errors.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.{Accounts, Languages, RateLimiter, Settings, Turnstile}
  alias LanguageApp.Accounts.User
  alias LanguageAppWeb.UserAuth

  @register_window_ms 5 * 60 * 1000
  @register_ip_limit 5
  @register_username_limit 3
  @rate_limit_message "Too many attempts. Please try again later."

  plug :put_noindex

  defp put_noindex(conn, _opts), do: assign(conn, :noindex, true)

  def new(conn, _params) do
    changeset = Accounts.change_user_registration(%User{})
    render_new(conn, changeset, 200)
  end

  def create(conn, params) do
    case check_register_rate_limit(conn) do
      :ok -> verify_and_create(conn, params)
      {:limited, retry_after_ms} -> rate_limited(conn, retry_after_ms)
    end
  end

  defp verify_and_create(conn, params) do
    token = params["cf-turnstile-response"]

    case Turnstile.verify(token, client_ip(conn)) do
      :ok -> create_within_limit(conn, params)
      {:error, _reason} -> turnstile_failed(conn)
    end
  end

  defp create_within_limit(conn, %{"user" => %{"username" => username} = user_params})
       when is_binary(username) do
    normalized_username = username |> String.trim() |> String.downcase()

    case RateLimiter.hit(
           {:register_username, normalized_username},
           @register_username_limit,
           @register_window_ms
         ) do
      :ok -> do_register(conn, user_params)
      {:limited, retry_after_ms} -> rate_limited(conn, retry_after_ms)
    end
  end

  defp create_within_limit(conn, %{"user" => user_params}) do
    do_register(conn, user_params)
  end

  defp create_within_limit(conn, _params) do
    changeset = Accounts.change_user_registration(%User{})

    conn
    |> put_flash(:error, "Please enter a username and password.")
    |> render_new(changeset, 422)
  end

  defp turnstile_failed(conn) do
    changeset = Accounts.change_user_registration(%User{})

    conn
    |> put_flash(
      :error,
      "Security check failed. Please complete the verification and try again."
    )
    |> render_new(changeset, 422)
  end

  defp do_register(conn, user_params) do
    case Accounts.register_user(user_params) do
      {:ok, user} ->
        persist_onboarding_language(conn, user)

        conn
        |> put_flash(:info, "Welcome, #{user.username}! Your account is ready.")
        |> UserAuth.log_in_user(user)

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_flash(:error, "Please fix the errors below.")
        |> render_new(changeset, 422)
    end
  end

  # Carry the visitor's onboarding language choice onto the new account so
  # signing up does not reset them to the default language.
  defp persist_onboarding_language(conn, user) do
    case conn |> get_session("language_code") |> Languages.normalize() do
      nil -> :ok
      code -> Settings.update_user_settings(user.id, %{default_language: code})
    end
  end

  defp render_new(conn, changeset, status) do
    conn
    |> put_status(status)
    |> render(:new,
      form: Phoenix.Component.to_form(changeset),
      page_title: "Create account",
      turnstile_site_key: Turnstile.site_key()
    )
  end

  defp check_register_rate_limit(conn) do
    RateLimiter.hit({:register_ip, client_ip(conn)}, @register_ip_limit, @register_window_ms)
  end

  defp rate_limited(conn, retry_after_ms) do
    changeset = Accounts.change_user_registration(%User{})
    retry_after_seconds = max(div(retry_after_ms + 999, 1000), 1)

    conn
    |> put_resp_header("retry-after", Integer.to_string(retry_after_seconds))
    |> put_flash(:error, @rate_limit_message)
    |> render_new(changeset, 429)
  end

  defp client_ip(conn) do
    conn.remote_ip |> :inet.ntoa() |> to_string()
  rescue
    _ -> "unknown"
  end
end
