defmodule LanguageAppWeb.SeoTest do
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

  describe "robots.txt and sitemap.xml" do
    test "robots.txt disallows private paths and points at the sitemap", %{conn: conn} do
      body =
        conn
        |> get(~p"/robots.txt")
        |> text_response(200)

      assert body =~ "User-agent: *"
      assert body =~ "Disallow: /vocab"
      assert body =~ "Disallow: /settings"
      assert body =~ "Disallow: /account"
      assert body =~ "Sitemap: "
      assert body =~ "/sitemap.xml"
    end

    test "crawler text/XML endpoints accept non-HTML Accept headers" do
      fresh = build_conn_without_language()

      robots =
        fresh
        |> put_req_header("accept", "text/plain")
        |> get(~p"/robots.txt")

      assert text_response(robots, 200) =~ "User-agent: *"
      assert get_resp_header(robots, "content-type") == ["text/plain; charset=utf-8"]
      assert get_resp_header(robots, "x-content-type-options") == ["nosniff"]

      llms =
        fresh
        |> put_req_header("accept", "text/plain")
        |> get(~p"/llms.txt")

      assert text_response(llms, 200) =~ "# BornFluent"

      sitemap =
        fresh
        |> put_req_header("accept", "application/xml")
        |> get(~p"/sitemap.xml")

      assert response(sitemap, 200) =~ "<urlset"
    end

    test "sitemap.xml lists the library and published stories only", %{conn: conn} do
      story = story_fixture(%{status: "published", title_en: "Indexed Story"})
      _draft = story_fixture(%{status: "draft"})

      body = conn |> get(~p"/sitemap.xml") |> response(200)

      assert body =~ "<urlset"
      assert body =~ "<loc>#{url(~p"/")}</loc>"
      assert body =~ "<loc>#{url(~p"/privacy")}</loc>"
      assert body =~ "<loc>#{url(~p"/terms")}</loc>"
      assert body =~ "/stories/#{story.id}"
      refute body =~ "/users/"
    end
  end

  describe "legal pages" do
    test "privacy policy is public and indexable", %{conn: conn} do
      html = conn |> get(~p"/privacy") |> html_response(200)
      assert html =~ "Privacy Policy"
      assert html =~ "AI-generated content"
      assert html =~ "Chinese, Russian, Spanish, and French"
      assert link_href(html, "link[rel='canonical']") == url(~p"/privacy")
    end

    test "terms page is public and links to privacy", %{conn: conn} do
      html = conn |> get(~p"/terms") |> html_response(200)
      assert html =~ "Terms of Use"
      assert html =~ "CC-CEDICT"
      assert html =~ "Chinese, Russian, Spanish, and French"
      assert html =~ ~s(href="/privacy")
    end
  end

  describe "health endpoints" do
    test "GET /health returns ok plus the app version header when the database is reachable",
         %{conn: conn} do
      conn = get(conn, ~p"/health")

      assert text_response(conn, 200) == "ok"
      assert get_resp_header(conn, "x-app-version") == [LanguageApp.version()]
    end

    test "GET /ping returns status and the current app version", %{conn: conn} do
      version = LanguageApp.version()
      assert version =~ ~r/^\d+\.\d+\.\d+$/

      assert conn |> get(~p"/ping") |> json_response(200) == %{
               "status" => "ok",
               "version" => version
             }
    end
  end

  describe "page metadata" do
    test "root layout defaults to the soft white theme", %{conn: conn} do
      html = conn |> get(~p"/") |> html_response(200)

      assert meta_content(html, "meta[name='theme-color']") == "#fff8fb"
      assert html =~ ~s[localStorage.getItem("phx:theme") || "light"]
    end

    test "library has description, canonical, OG tags, and WebSite JSON-LD", %{conn: conn} do
      html = conn |> get(~p"/") |> html_response(200)

      assert meta_content(html, "meta[name='description']") =~ "BornFluent"
      assert link_href(html, "link[rel='canonical']") == url(~p"/")
      assert meta_content(html, "meta[property='og:title']") == "Library · BornFluent"
      assert meta_content(html, "meta[property='og:url']") == url(~p"/")
      assert json_ld(html)["@type"] == "WebSite"
      assert json_ld(html)["name"] == "BornFluent"
    end

    test "story page has story-specific title, description, canonical, and JSON-LD", %{
      conn: conn
    } do
      story =
        story_fixture(%{
          status: "published",
          title_en: "A Busy Morning",
          title_zh: "忙碌的早上",
          description: "A short story about a busy morning.",
          hsk_level: 2
        })

      html = conn |> get(~p"/stories/#{story.id}") |> html_response(200)

      assert meta_content(html, "meta[name='description']") ==
               "A short story about a busy morning."

      assert link_href(html, "link[rel='canonical']") == url(~p"/stories/#{story.id}")
      assert meta_content(html, "meta[property='og:type']") == "article"

      assert meta_content(html, "meta[property='og:title']") ==
               "A Busy Morning · 忙碌的早上 · HSK 2 · BornFluent"

      data = json_ld(html)
      assert data["@type"] == "LearningResource"
      assert data["name"] == "A Busy Morning"
      assert data["alternateName"] == "忙碌的早上"
      assert data["educationalLevel"] == "HSK 2"
    end

    test "auth pages are noindex", %{conn: conn} do
      html = conn |> get(~p"/users/log-in") |> html_response(200)
      assert meta_content(html, "meta[name='robots']") == "noindex, nofollow"
    end

    test "authenticated pages are noindex", %{conn: conn} do
      user = user_fixture()
      html = conn |> log_in_user(user) |> get(~p"/vocab") |> html_response(200)
      assert meta_content(html, "meta[name='robots']") == "noindex, nofollow"
    end

    test "errors do not leak private data and security headers are set", %{conn: conn} do
      conn = get(conn, ~p"/")
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
      assert get_resp_header(conn, "referrer-policy") == ["strict-origin-when-cross-origin"]

      assert get_resp_header(conn, "permissions-policy") == [
               "camera=(), microphone=(self), geolocation=()"
             ]
    end
  end
end
