defmodule LanguageAppWeb.HealthController do
  @moduledoc """
  Lightweight health check (`GET /health`) for load balancers / Fly.io checks.

  Verifies the application can query the SQLite database. Excluded from
  `force_ssl` so internal HTTP checks work.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Repo

  def show(conn, _params) do
    case check_database() do
      :ok ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(200, "ok")

      :error ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(503, "unavailable")
    end
  end

  defp check_database do
    case Repo.query("SELECT 1") do
      {:ok, _result} -> :ok
      _ -> :error
    end
  rescue
    e ->
      require Logger
      Logger.warning("Health check database query failed: #{Exception.message(e)}")
      :error
  end
end
