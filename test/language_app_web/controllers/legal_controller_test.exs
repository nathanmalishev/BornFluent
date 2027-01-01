defmodule LanguageAppWeb.LegalControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  describe "GET /support" do
    test "is public for guests without a language session and includes support details" do
      conn = get(build_conn_without_language(), ~p"/support")

      assert conn.status == 200
      html = html_response(conn, 200)
      assert html =~ "Support"
      assert html =~ "support@bornfluent.app"
      assert html =~ ~s(href="mailto:support@bornfluent.app")
      assert html =~ "Report community content"
      assert html =~ "block an author"
      assert html =~ "Account → Delete account"
      assert html =~ ~s(href="/privacy")
      assert html =~ ~s(href="/terms")
      assert html =~ ~s(href="/data-deletion")
      assert html =~ ~s(href="/attribution")
      refute html =~ "/welcome"
    end
  end

  describe "GET /data-deletion" do
    test "is public for guests without a language session and explains deletion steps" do
      conn = get(build_conn_without_language(), ~p"/data-deletion")

      assert conn.status == 200
      html = html_response(conn, 200)
      assert html =~ "Delete your account and data"
      assert html =~ "Account"
      assert html =~ "Danger zone → Delete account"
      assert html =~ "Type DELETE"
      assert html =~ "support@bornfluent.app"
      assert html =~ "sessions and tokens"
      assert html =~ "practice attempts"
      assert html =~ "generated stories you authored"
      assert html =~ "invalidates login"
      assert html =~ "30 days"
      assert html =~ "verify account ownership"
      assert html =~ "Moderation records may be kept only where required"
      assert html =~ ~s(href="/privacy")
      assert html =~ ~s(href="/terms")
      assert html =~ ~s(href="/support")
      refute html =~ "/welcome"
    end
  end

  describe "GET /privacy" do
    test "includes deletion, moderation, provider, retention, and contact details" do
      html = get(build_conn_without_language(), ~p"/privacy") |> html_response(200)

      assert html =~ "support@bornfluent.app"
      assert html =~ "Account → Delete account"
      assert html =~ "type DELETE to confirm"
      assert html =~ "within 30 days"
      assert html =~ "Community and custom-story data"
      assert html =~ "Safety and moderation data"
      assert html =~ "Community content and moderation"
      assert html =~ "report a story"
      assert html =~ "block an author"
      assert html =~ "TonePerfect"
      assert html =~ "DeepSeek"
      assert html =~ "Azure AI Speech"
      assert html =~ "Fly.io"
      assert html =~ "Cloudflare R2"
      assert html =~ "do not store your practice recordings"
      assert html =~ "Local-only progress analytics and reminders"
      assert html =~ "not uploaded"
      assert html =~ "/data-deletion"
    end
  end

  describe "GET /terms" do
    test "includes UGC guidelines, moderation, reporting/blocking, and deletion references" do
      html = get(build_conn_without_language(), ~p"/terms") |> html_response(200)

      assert html =~ "Community guidelines and moderation"
      assert html =~ "unlawful, hateful, harassing, sexually explicit, harmful, spam"
      assert html =~ "block an author"
      assert html =~ "Account termination and deletion"
      assert html =~ "Account → Delete account"
      assert html =~ "within 30 days"
      assert html =~ ~s(href="/data-deletion")
      assert html =~ "support@bornfluent.app"
      assert html =~ ~s(href="/support")
      assert html =~ ~s(href="/privacy")
    end
  end

  describe "sitemap and robots" do
    test "sitemap lists support and data-deletion and robots allows them" do
      sitemap = get(build_conn(), ~p"/sitemap.xml") |> response(200)
      assert sitemap =~ "<loc>#{url(~p"/support")}</loc>"
      assert sitemap =~ "<loc>#{url(~p"/data-deletion")}</loc>"

      assert sitemap =~
               ~r{<loc>#{Regex.escape(url(~p"/support"))}</loc>\s*<lastmod>[^<]+</lastmod>\s*<changefreq>yearly</changefreq>\s*<priority>0\.3</priority>}

      assert sitemap =~
               ~r{<loc>#{Regex.escape(url(~p"/data-deletion"))}</loc>\s*<lastmod>[^<]+</lastmod>\s*<changefreq>yearly</changefreq>\s*<priority>0\.3</priority>}

      robots = get(build_conn(), ~p"/robots.txt") |> text_response(200)
      assert robots =~ "Allow: /"
      assert robots =~ "Allow: /support"
      assert robots =~ "Allow: /data-deletion"
      refute robots =~ "Disallow: /support"
      refute robots =~ "Disallow: /data-deletion"
    end
  end
end
