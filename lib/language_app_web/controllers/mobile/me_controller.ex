defmodule LanguageAppWeb.Mobile.MeController do
  @moduledoc """
  `GET /api/v1/me` - returns the authenticated user and camelCase settings
  (defaults when no settings row exists, without writing one).
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Settings
  alias LanguageAppWeb.MobileJSON

  def show(conn, _params) do
    user = conn.assigns.current_user
    settings = Settings.get_user_settings(user.id)

    conn
    |> put_status(:ok)
    |> json(%{
      user: MobileJSON.user(user),
      settings: MobileJSON.settings(settings)
    })
  end
end
