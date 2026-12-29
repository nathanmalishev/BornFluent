defmodule LanguageAppWeb.Mobile.CatalogController do
  @moduledoc """
  Public mobile catalog and dictionary endpoints with ETag/304 caching.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.MobileAPI.{CatalogCache, ContentIds, MediaManifest, SeedReadiness}
  alias LanguageAppWeb.MobileJSON

  @cache_control "public, max-age=300"

  def index(conn, params) do
    put_language(params)
    base_url = MobileJSON.base_url(conn)
    payload = CatalogCache.catalog(base_url)
    send_cached_json(conn, payload.version, payload.body)
  end

  def dictionary(conn, params) do
    put_language(params)
    payload = CatalogCache.dictionary()
    send_cached_json(conn, payload.version, payload.body)
  end

  def media_manifest(conn, params) do
    put_language(params)

    if SeedReadiness.ready?() do
      payload = MediaManifest.manifest(ContentIds.current_language())
      send_cached_json(conn, payload.version, payload.body)
    else
      MobileJSON.error(
        conn,
        503,
        "media_unavailable",
        "Media is still being prepared. Please try again shortly.",
        nil,
        [{"retry-after", "30"}]
      )
    end
  end

  defp put_language(params) do
    ContentIds.put_language(params["language"] || "zh")
  end

  defp send_cached_json(conn, version, body) do
    etag = ~s("#{version}")

    conn =
      conn
      |> put_resp_header("cache-control", @cache_control)
      |> put_resp_header("etag", etag)

    if not_modified?(conn, etag) do
      conn
      |> send_resp(304, "")
      |> halt()
    else
      conn
      |> put_resp_header("content-type", "application/json; charset=utf-8")
      |> send_resp(200, body)
    end
  end

  defp not_modified?(conn, etag) do
    conn
    |> get_req_header("if-none-match")
    |> Enum.flat_map(&String.split(&1, ","))
    |> Enum.map(&String.trim/1)
    |> Enum.any?(fn candidate ->
      candidate == "*" or strip_weak(candidate) == strip_weak(etag)
    end)
  end

  defp strip_weak("W/" <> rest), do: rest
  defp strip_weak(value), do: value
end
