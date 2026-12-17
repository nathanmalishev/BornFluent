defmodule LanguageAppWeb.HealthController do
  @moduledoc """
  Lightweight health checks for load balancers / Fly.io checks.

    * `GET /health` returns plain `"ok"` / `"unavailable"` and verifies SQLite.
    * `GET /ping` returns JSON `{"status": "ok", "version": "x.y.z"}` and also
      verifies SQLite so it can be used as a versioned health check.

  Both endpoints include the `X-App-Version` response header and are excluded
  from `force_ssl` so internal HTTP checks work.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Repo

  def show(conn, _params) do
    version = LanguageApp.version()

    case check_database() do
      :ok ->
        conn
        |> put_resp_header("x-app-version", version)
        |> put_resp_content_type("text/plain")
        |> send_resp(200, "ok")

      :error ->
        conn
        |> put_resp_header("x-app-version", version)
        |> put_resp_content_type("text/plain")
        |> send_resp(503, "unavailable")
    end
  end

  def ping(conn, _params) do
    version = LanguageApp.version()

    case check_database() do
      :ok ->
        json(conn, %{status: "ok", version: version})

      :error ->
        conn
        |> put_status(503)
        |> json(%{status: "unavailable", version: version})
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
