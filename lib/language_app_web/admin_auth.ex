defmodule LanguageAppWeb.AdminAuth do
  @moduledoc """
  LiveView mount helpers for the admin portal.

  Admin access is gated solely by HTTP Basic Auth (`ADMIN_USERNAME` /
  `ADMIN_PASSWORD`) and the configured `ADMIN_PREFIX`. No learner account login
  or username allowlist is involved.
  """

  use LanguageAppWeb, :verified_routes

  alias LanguageAppWeb.{AdminBasicAuth, AdminRoutes}

  @doc """
  LiveView `on_mount` hook that checks the dynamic `:admin_prefix` path param
  and the admin Basic Auth session marker before mounting admin pages.
  """
  def on_mount(:ensure_admin_prefix, %{"admin_prefix" => prefix}, session, socket) do
    if prefix == AdminRoutes.prefix() and AdminBasicAuth.authenticated_session?(session) do
      {:cont,
       socket
       |> Phoenix.Component.assign(:current_user, nil)
       |> Phoenix.Component.assign(:current_scope, nil)}
    else
      {:halt, not_found(socket)}
    end
  end

  def on_mount(:ensure_admin_prefix, _params, _session, socket) do
    {:halt, not_found(socket)}
  end

  defp not_found(socket) do
    socket
    |> Phoenix.LiveView.put_flash(:error, "Page not found.")
    |> Phoenix.LiveView.redirect(to: ~p"/")
  end
end
