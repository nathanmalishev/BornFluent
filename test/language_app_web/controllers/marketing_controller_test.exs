defmodule LanguageAppWeb.MarketingControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  defp meta_content(html, selector) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("content")
    |> List.first()
  end

  defp link_href(html, selector) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(selector)
    |> LazyHTML.attribute("href")
    |> List.first()
  end

  defp json_ld(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query("script[type='application/ld+json']")
    |> LazyHTML.text()
    |> Jason.decode!()
  end

  @screenshots ~w(
    library
    reader
    vocabulary
    flashcards
    tone-guess
    listening-game
    number-listening
    spot-your-number
  )

  describe "marketing landing page at /" do
    test "first-time and cookieless visitors get the indexable marketing page" do
      fresh = build_conn_without_language()
      conn = get(fresh, ~p"/")
      html = html_response(conn, 200)
      document = LazyHTML.from_document(html)

      assert Enum.count(LazyHTML.query(document, "#marketing-page")) == 1
      assert Enum.count(LazyHTML.query(document, "#marketing-hero-title")) == 1
      assert Enum.count(LazyHTML.query(document, "#marketing-features li")) == 8
      assert Enum.count(LazyHTML.query(document, "#marketing-screenshots figure")) == 8
      assert Enum.count(LazyHTML.query(document, "#marketing-faq details")) == 6

      # Core product messaging and sections are present in server-rendered HTML.
      assert html =~ "Read your way to"
      assert html =~ "Mandarin Chinese"
      assert html =~ "Russian"
      assert html =~ "Spanish"
      assert html =~ "French"
      assert html =~ "HSK 1–9"
      assert html =~ "CEFR A1–C2"

      # Spanish is advertised across the visible page, not just in metadata.
      visible_text = LazyHTML.text(document)
      assert visible_text =~ "Mandarin · Russian · Spanish · French"
      assert visible_text =~ "Mandarin Chinese, Russian, Spanish, and French"
      assert visible_text =~ "Español"
      assert visible_text =~ "Français"
      assert visible_text =~ "CEFR A1–C2"
      assert visible_text =~ "Mandarin Chinese · Russian · Spanish · French · Graded reader"
      refute visible_text =~ "Mandarin + Russian"
      refute visible_text =~ "Mandarin or Russian"
      refute visible_text =~ "Mandarin Chinese and Russian"

      # The mobile-first hero shows a selector card for each language.
      language_cards = LazyHTML.query(document, "#marketing-hero-languages li")
      assert Enum.count(language_cards) == 4
      assert LazyHTML.text(language_cards) =~ "中文"
      assert LazyHTML.text(language_cards) =~ "Русский"
      assert LazyHTML.text(language_cards) =~ "Español"
      assert LazyHTML.text(language_cards) =~ "Français"

      # Indexing and social metadata.
      assert meta_content(html, "meta[name='description']") =~ "BornFluent"
      assert link_href(html, "link[rel='canonical']") == url(~p"/")
      assert meta_content(html, "meta[property='og:title']") =~ "BornFluent"
      assert meta_content(html, "meta[property='og:url']") == url(~p"/")

      data = json_ld(html)
      assert data["@context"] == "https://schema.org"
      types = Enum.map(data["@graph"], & &1["@type"])
      assert "WebSite" in types
      assert "Organization" in types
      assert "SoftwareApplication" in types
      assert "FAQPage" in types

      # Screenshots are lazy-loaded from the marketing asset directory.
      for shot <- @screenshots do
        path = "/images/marketing/#{shot}.webp"

        assert Enum.count(LazyHTML.query(document, "#marketing-screenshots img[src='#{path}']")) ==
                 1
      end

      # Download section: iOS and Android are coming soon, and the web portal is
      # linked. Current releases are not distributed via F-Droid or Google Play.
      assert Enum.count(LazyHTML.query(document, "#download-ios")) == 1
      assert Enum.count(LazyHTML.query(document, "#download-ios button[disabled]")) == 1
      assert LazyHTML.text(LazyHTML.query(document, "#download-ios")) =~ "Coming soon"

      assert Enum.count(LazyHTML.query(document, "#download-android")) == 1

      assert Enum.count(LazyHTML.query(document, "#download-android button[disabled]")) == 1

      assert Enum.count(LazyHTML.query(document, "#marketing-android-coming-soon[disabled]")) == 1

      assert LazyHTML.text(LazyHTML.query(document, "#download-android")) =~ "Coming soon"
      assert Enum.empty?(LazyHTML.query(document, "#download-android a"))
      refute html =~ "Google Play"
      refute html =~ "play.google.com"

      assert LazyHTML.query(document, "#marketing-web-link")
             |> LazyHTML.attribute("href")
             |> List.first() == "/welcome"

      # F-Droid distribution is dropped; no current-release claim or link remains.
      assert Enum.empty?(LazyHTML.query(document, "#download-fdroid"))
      assert Enum.empty?(LazyHTML.query(document, "#fdroid-shop"))
      refute html =~ "F-Droid"
      refute html =~ "f-droid.org"

      # Source-available callout links to both the API and Apps repositories.
      assert Enum.count(LazyHTML.query(document, "#marketing-open-source article")) == 2
      assert html =~ "BornFluent Source-Available License"
      assert html =~ "source-available"
      visible_text = LazyHTML.text(document)
      assert visible_text =~ "BornFluent Source-Available License"
      assert visible_text =~ "source-available"
      refute visible_text =~ ~r/open[- ]source/i
      refute html =~ "Apache-2.0"

      assert LazyHTML.query(document, "#open-source-api-link")
             |> LazyHTML.attribute("href")
             |> List.first() == "https://github.com/nathanmalishev/BornFluent"

      assert LazyHTML.query(document, "#open-source-apps-link")
             |> LazyHTML.attribute("href")
             |> List.first() == "https://github.com/nathanmalishev/BornFluentApp"

      organization = Enum.find(data["@graph"], &(&1["@type"] == "Organization"))
      assert "https://github.com/nathanmalishev/BornFluent" in organization["sameAs"]
      assert "https://github.com/nathanmalishev/BornFluentApp" in organization["sameAs"]
      refute Enum.any?(organization["sameAs"], &(&1 =~ "f-droid"))

      application = Enum.find(data["@graph"], &(&1["@type"] == "SoftwareApplication"))

      assert application["operatingSystem"] =~ "Android (coming soon)"
      assert application["operatingSystem"] =~ "iOS (coming soon)"
      refute Map.has_key?(application, "installUrl")
      refute Map.has_key?(application, "downloadUrl")
      refute Enum.any?(application["sameAs"], &(&1 =~ "f-droid"))

      # A generous set of "Open App Online" / "Try it now" calls to action.
      web_links =
        document
        |> LazyHTML.query("a[href='/welcome']")
        |> Enum.count()

      assert web_links >= 4
      assert html =~ "Open App Online"
      assert html =~ "Try it now"

      refute html =~ "open source"
      refute html =~ "Open source"
    end

    test "returning visitors with a chosen language still get the app library", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#library-page")
    end

    test "the same page is available directly at /marketing" do
      html = build_conn_without_language() |> get(~p"/marketing") |> html_response(200)
      assert html =~ "id=\"marketing-page\""
      assert link_href(html, "link[rel='canonical']") == url(~p"/")
    end

    test "marketing screenshots are served as static assets" do
      conn = build_conn_without_language()

      for shot <- @screenshots do
        assert get(conn, "/images/marketing/#{shot}.webp").status == 200
      end
    end
  end

  describe "agent and crawler endpoints" do
    test "llms.txt summarises the product, links, and download options" do
      conn =
        build_conn_without_language()
        |> put_req_header("accept", "text/plain")
        |> get(~p"/llms.txt")

      body = text_response(conn, 200)
      assert get_resp_header(conn, "content-type") == ["text/plain; charset=utf-8"]

      assert body =~ "# BornFluent"
      assert body =~ "Mandarin Chinese"
      assert body =~ "Russian"
      assert body =~ "Spanish"
      assert body =~ "French"
      assert body =~ "/welcome"
      assert body =~ "Android: coming soon"
      assert body =~ "iOS: coming soon"
      refute body =~ "play.google.com"
      refute body =~ "dev.bornfluent.app"
      assert body =~ "https://github.com/nathanmalishev/BornFluent"
      assert body =~ "https://github.com/nathanmalishev/BornFluentApp"
      refute body =~ "F-Droid"
      refute body =~ "f-droid.org"
      assert body =~ "BornFluent Source-Available License 1.1"
      refute body =~ "Apache-2.0"
    end
  end
end
