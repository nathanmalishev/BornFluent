defmodule LanguageAppWeb.AdminAuth do
  @moduledoc """
  Authorization helpers for the admin portal.

  Access requires a signed-in user. When `config :language_app, :admin_usernames`
  is non-empty (populated from the `ADMIN_USERNAMES` env var), the user's
  username must be in that allowlist. When it is empty, access is denied unless
  `config :language_app, :admin_allow_unlisted` is explicitly true (local
  development/test only; production fails closed and requires `ADMIN_USERNAMES`).
  """

  use LanguageAppWeb, :verified_routes

  alias LanguageApp.Accounts.User
  alias LanguageAppWeb.AdminRoutes

  @doc "Returns true when the given user may access the admin portal."
  @spec admin?(User.t() | term()) :: boolean()
  def admin?(%User{username: username}) when is_binary(username) do
    case allowed_usernames() do
      [] -> allow_unlisted?()
      allowed -> String.downcase(username) in allowed
    end
  end

  def admin?(_), do: false

  defp allow_unlisted? do
    Application.get_env(:language_app, :admin_allow_unlisted, false) == true
  end

  @doc "Returns the normalized configured admin username allowlist."
  @spec allowed_usernames() :: [String.t()]
  def allowed_usernames do
    Application.get_env(:language_app, :admin_usernames, [])
    |> List.wrap()
    |> Enum.map(&(&1 |> to_string() |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
  end

  @doc """
  LiveView `on_mount` hook that rejects mounts whose dynamic
  `:admin_prefix` path param does not match the configured prefix.
  """
  def on_mount(:ensure_admin_prefix, %{"admin_prefix" => prefix}, _session, socket) do
    if prefix == AdminRoutes.prefix() do
      {:cont, socket}
    else
      {:halt, not_found(socket)}
    end
  end

  def on_mount(:ensure_admin_prefix, _params, _session, socket) do
    {:halt, not_found(socket)}
  end

  # Assumes `LanguageAppWeb.UserAuth`'s `:ensure_authenticated` hook has already
  # run. Redirects non-admin users to `/` with a generic flash message.
  def on_mount(:ensure_admin, _params, _session, socket) do
    if admin?(socket.assigns[:current_user]) do
      {:cont, socket}
    else
      {:halt, not_found(socket)}
    end
  end

  defp not_found(socket) do
    socket
    |> Phoenix.LiveView.put_flash(:error, "Page not found.")
    |> Phoenix.LiveView.redirect(to: ~p"/")
  end
end
