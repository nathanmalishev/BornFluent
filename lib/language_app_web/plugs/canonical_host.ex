defmodule LanguageAppWeb.Plugs.CanonicalHost do
  @moduledoc """
  Permanently redirects `www.bornfluent.app` requests to the canonical apex
  host `bornfluent.app`, preserving the path and query string.

  Canonical URLs, sitemap entries, and Open Graph URLs all use
  `https://bornfluent.app` (configured via `PHX_HOST`), so `www` should point
  there rather than serve duplicate content.
  """
  import Plug.Conn

  @canonical_host "bornfluent.app"

  def init(opts), do: opts

  def call(conn, _opts) do
    if www_host?(conn.host) do
      location =
        "https://#{@canonical_host}#{conn.request_path}" <> query_suffix(conn.query_string)

      conn
      |> put_resp_header("location", location)
      |> send_resp(301, "")
      |> halt()
    else
      conn
    end
  end

  defp www_host?("www." <> host), do: host == @canonical_host
  defp www_host?(_), do: false

  defp query_suffix(nil), do: ""
  defp query_suffix(""), do: ""
  defp query_suffix(query), do: "?" <> query
end
