defmodule LanguageAppWeb.SitemapController do
  @moduledoc """
  Serves dynamic `robots.txt` and `sitemap.xml`.

  The sitemap lists the public library home and every published story, using
  absolute URLs derived from the endpoint configuration (`PHX_HOST` in prod).
  Private pages (`/vocab`, `/settings`, `/account`, `/users/*`) are disallowed
  in `robots.txt` and also carry a `noindex` meta tag.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Library

  def robots(conn, _params) do
    sitemap_url = url(~p"/sitemap.xml")

    body = """
    User-agent: *
    Allow: /
    Disallow: /users/
    Disallow: /vocab
    Disallow: /settings
    Disallow: /account
    Disallow: /uploads/

    Sitemap: #{sitemap_url}
    """

    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(200, body)
  end

  def sitemap(conn, _params) do
    stories = Library.list_published_stories_for_sitemap()
    today = Date.utc_today() |> Date.to_iso8601()

    urls = [
      %{loc: url(~p"/"), lastmod: today, changefreq: "daily", priority: "1.0"},
      %{loc: url(~p"/privacy"), lastmod: today, changefreq: "yearly", priority: "0.3"},
      %{loc: url(~p"/terms"), lastmod: today, changefreq: "yearly", priority: "0.3"}
      | Enum.map(stories, fn story ->
          %{
            loc: url(~p"/stories/#{story.id}"),
            lastmod: format_lastmod(story.updated_at || story.published_at),
            changefreq: "weekly",
            priority: "0.8"
          }
        end)
    ]

    body = """
    <?xml version="1.0" encoding="UTF-8"?>
    <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
    #{Enum.map_join(urls, "\n", &url_entry/1)}
    </urlset>
    """

    conn
    |> put_resp_content_type("application/xml")
    |> send_resp(200, body)
  end

  defp format_lastmod(%DateTime{} = dt), do: DateTime.to_date(dt) |> Date.to_iso8601()
  defp format_lastmod(%NaiveDateTime{} = dt), do: NaiveDateTime.to_date(dt) |> Date.to_iso8601()
  defp format_lastmod(_), do: Date.utc_today() |> Date.to_iso8601()

  defp url_entry(url) do
    """
      <url>
        <loc>#{escape_xml(url.loc)}</loc>
        <lastmod>#{escape_xml(url.lastmod)}</lastmod>
        <changefreq>#{url.changefreq}</changefreq>
        <priority>#{url.priority}</priority>
      </url>\
    """
  end

  defp escape_xml(value) do
    value
    |> to_string()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end
end
