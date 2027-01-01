defmodule LanguageAppWeb.Mobile.MeController do
  @moduledoc """
  `GET /api/v1/me` - returns the authenticated user and camelCase settings
  (defaults when no settings row exists, without writing one).

  `DELETE /api/v1/me` - permanently deletes the authenticated account after
  the client confirms with `{"confirm": "DELETE"}`.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Accounts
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

  def delete(conn, _params) do
    user = conn.assigns.current_user

    if Map.get(body_params(conn), "confirm") == "DELETE" do
      case Accounts.delete_account(user) do
        :ok ->
          send_resp(conn, :no_content, "")

        {:error, _reason} ->
          MobileJSON.error(
            conn,
            500,
            "internal_server_error",
            "Could not delete your account. Please try again."
          )
      end
    else
      MobileJSON.error(
        conn,
        422,
        "validation_error",
        "Validation failed.",
        %{confirm: ["type DELETE to confirm account deletion"]}
      )
    end
  end

  defp body_params(conn) do
    case conn.body_params do
      %Plug.Conn.Unfetched{} -> %{}
      params when is_map(params) -> params
      _ -> %{}
    end
  end
end
