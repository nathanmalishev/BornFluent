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
    Allow: /support
    Allow: /data-deletion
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
      %{loc: url(~p"/terms"), lastmod: today, changefreq: "yearly", priority: "0.3"},
      %{loc: url(~p"/support"), lastmod: today, changefreq: "yearly", priority: "0.3"},
      %{loc: url(~p"/data-deletion"), lastmod: today, changefreq: "yearly", priority: "0.3"}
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

  @doc """
  Serves a concise `llms.txt` product summary for AI agents and crawlers.
  """
  def llms(conn, _params) do
    base = LanguageAppWeb.Endpoint.url() |> String.trim_trailing("/")

    body = """
    # BornFluent

    > BornFluent is a free graded reader for Mandarin Chinese (HSK 1–9), Russian, Spanish, and French (CEFR A1–C2) with synchronized audio, tap-to-look-up words, spaced-repetition vocabulary review, listening/number games, and speaking practice. Native Android and iOS apps with offline downloads, Car Mode, and background audio are coming soon.
    ## Key pages

    - Home: #{base}/
    - Web portal (open the app online): #{base}/welcome
    - Features: #{base}/#features
    - Screenshots: #{base}/#screenshots
    - Download: #{base}/#download
    - FAQ: #{base}/#faq
    - Privacy: #{base}/privacy
    - Terms: #{base}/terms
    - Attribution: #{base}/attribution
    - Sitemap: #{base}/sitemap.xml

    ## Download

    - Android: coming soon
    - iOS: coming soon
    - Web portal: #{base}/welcome

    ## Source-available

    - License: BornFluent Source-Available License 1.1 (source-available, not OSI-approved open source; earlier published versions keep their original licenses)
    - API + web portal (Elixir/Phoenix): https://github.com/nathanmalishev/BornFluent
    - Mobile apps (React/Capacitor): https://github.com/nathanmalishev/BornFluentApp

    ## Languages

    - Mandarin Chinese: HSK 1–9 graded stories, pinyin, tones, tone guesser, number listening, 11,008 HSK word audio clips
    - Russian: CEFR A1–C2 graded stories, stress marks, Russian audio
    - Spanish: CEFR A1–C2 graded stories, stress marks, Spanish audio, listening game, number listening, Spot Your Number
    - French: CEFR A1–C2 graded stories, French audio, listening game, number listening, Spot Your Number

    ## Features

    - Graded reader with synchronized sentence-by-sentence audio and background playback
    - Tap-to-look-up dictionary with one-tap vocabulary saving
    - Spaced-repetition flashcards and review scheduling
    - Tone guesser, listening game, number listening, and Spot Your Number
    - Pronunciation practice with per-syllable feedback
    - Offline story and vocabulary downloads (planned for the native apps)
    - Car Mode for hands-free listening (planned for the native apps)
    - Community stories and custom AI-generated stories from a word list
    - Optional account sync across devices
    - Soft white, dark, and warm paper themes; no ads or third-party trackers

    ## Notes for agents

    - The app is free to use; an account is optional to start.
    - The web app runs at #{base}/welcome; choosing a language enters the library.
    - The home page is fully server-rendered HTML and does not require JavaScript.
    """

    conn
    |> put_resp_content_type("text/plain")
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
