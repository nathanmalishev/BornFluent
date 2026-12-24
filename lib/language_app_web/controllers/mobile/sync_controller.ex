defmodule LanguageAppWeb.Mobile.SyncController do
  @moduledoc """
  Bearer-authenticated sync backup/restore endpoints (`GET/POST /api/v1/sync`).

  `GET` returns the user's full sync state (camelCase wrapper, mobile content
  IDs). `POST` applies a transactional last-write-wins snapshot and returns
  `{revision, applied, serverState}`.
  """
  use LanguageAppWeb, :controller

  alias LanguageAppWeb.MobileJSON

  def show(conn, _params) do
    user = conn.assigns.current_user

    conn
    |> put_status(:ok)
    |> json(MobileJSON.sync_state(user.id))
  end

  def update(conn, params) do
    user = conn.assigns.current_user

    case LanguageApp.MobileAPI.Sync.apply(user.id, params) do
      {:ok, result} ->
        conn
        |> put_status(:ok)
        |> json(result)

      {:error, {:invalid_payload, fields}} ->
        MobileJSON.validation_error(conn, fields)

      {:error, _reason} ->
        MobileJSON.error(conn, 500, "internal_server_error", "Sync failed. Please try again.")
    end
  end
end
