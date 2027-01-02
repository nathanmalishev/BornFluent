defmodule LanguageAppWeb.LanguageOnboardingTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Accounts, Settings}

  describe "first-run language chooser" do
    test "visitors without a chosen language see the marketing page at / and onboarding elsewhere" do
      fresh = build_conn_without_language()

      html = fresh |> get(~p"/") |> html_response(200)
      document = LazyHTML.from_document(html)
      assert Enum.count(LazyHTML.query(document, "#marketing-page")) == 1
      assert Enum.count(LazyHTML.query(document, "a[href='/welcome']")) >= 4

      # Other app routes still send first-time visitors to the chooser.
      assert {:error, {:redirect, %{to: "/welcome"}}} = live(fresh, ~p"/community")

      # Published story URLs are exempt from onboarding so crawlers/social
      # previews can fetch them.
      story = story_fixture(%{status: "published", title_zh: "公开故事", title_en: "Public Story"})
      chapter = chapter_fixture(story)
      sentence_fixture(chapter, %{zh_text: "你好。", pinyin: "Nǐ hǎo.", en_text: "Hello."})

      {:ok, story_view, _html} = live(fresh, ~p"/stories/#{story.id}")
      assert has_element?(story_view, "#reader-page")

      assert {:error, {:redirect, %{to: "/"}}} = live(fresh, ~p"/stories/999999")
    end

    test "welcome renders the language choices without the app navigation", %{conn: conn} do
      fresh = build_conn_without_language()
      response = get(fresh, ~p"/welcome") |> html_response(200)
      document = LazyHTML.from_fragment(response)

      assert Enum.count(LazyHTML.query(document, "#welcome-page")) == 1
      assert Enum.count(LazyHTML.query(document, "#welcome-language-form")) == 1

      assert Enum.count(
               LazyHTML.query(document, "#welcome-language-zh[name='language'][value='zh']")
             ) == 1

      assert Enum.count(
               LazyHTML.query(document, "#welcome-language-ru[name='language'][value='ru']")
             ) == 1

      assert Enum.count(
               LazyHTML.query(document, "#welcome-language-es[name='language'][value='es']")
             ) == 1

      assert Enum.count(
               LazyHTML.query(document, "#welcome-language-fr[name='language'][value='fr']")
             ) == 1

      assert Enum.count(LazyHTML.query(document, "#bottom-nav")) == 0
      assert response =~ "after signing in"

      # The default seeded test conn already has a language selected, so
      # /welcome sends it home.
      assert redirected_to(get(conn, ~p"/welcome")) == "/"
    end

    test "choosing Russian stores the session language and survives reload" do
      fresh = build_conn_without_language()

      conn = post(fresh, ~p"/welcome", %{"language" => "ru"})
      assert redirected_to(conn) == "/ru"
      assert get_session(conn, "language_code") == "ru"

      conn = recycle(conn)
      {:ok, view, _html} = live(conn, "/ru")
      assert has_element?(view, "#library-page")
      assert has_element?(view, "#library-greeting", "Привет")

      # A hard reload / reconnect keeps the chosen language.
      {:ok, reloaded, _html} = live(conn, "/ru")
      assert has_element?(reloaded, "#library-page")

      # Visiting /welcome again with a chosen language goes straight home.
      assert redirected_to(get(conn, ~p"/welcome")) == "/ru"

      # The unprefixed home redirects to the chosen language home.
      assert {:error, {:live_redirect, %{to: "/ru"}}} = live(conn, ~p"/")
    end

    test "choosing Spanish stores the session language and survives reload" do
      fresh = build_conn_without_language()

      conn = post(fresh, ~p"/welcome", %{"language" => "es"})
      assert redirected_to(conn) == "/es"
      assert get_session(conn, "language_code") == "es"

      conn = recycle(conn)
      {:ok, view, _html} = live(conn, "/es")
      assert has_element?(view, "#library-page")
      assert has_element?(view, "#library-greeting", "Hola")

      {:ok, reloaded, _html} = live(conn, "/es")
      assert has_element?(reloaded, "#library-page")
      assert redirected_to(get(conn, ~p"/welcome")) == "/es"
      assert {:error, {:live_redirect, %{to: "/es"}}} = live(conn, ~p"/")
    end

    test "choosing French stores the session language and survives reload" do
      fresh = build_conn_without_language()

      conn = post(fresh, ~p"/welcome", %{"language" => "fr"})
      assert redirected_to(conn) == "/fr"
      assert get_session(conn, "language_code") == "fr"

      conn = recycle(conn)
      {:ok, view, _html} = live(conn, "/fr")
      assert has_element?(view, "#library-page")
      assert has_element?(view, "#library-greeting", "Bonjour")

      # A hard reload / reconnect keeps the chosen language.
      {:ok, reloaded, _html} = live(conn, "/fr")
      assert has_element?(reloaded, "#library-page")

      # Visiting /welcome again with a chosen language goes straight home.
      assert redirected_to(get(conn, ~p"/welcome")) == "/fr"

      # The unprefixed home redirects to the chosen language home.
      assert {:error, {:live_redirect, %{to: "/fr"}}} = live(conn, ~p"/")
    end

    test "choosing Chinese stores the session language and is remembered" do
      fresh = build_conn_without_language()

      conn = post(fresh, ~p"/welcome", %{"language" => "zh"})
      assert redirected_to(conn) == "/"
      assert get_session(conn, "language_code") == "zh"

      conn = recycle(conn)
      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#library-page")

      assert redirected_to(get(conn, ~p"/welcome")) == "/"
    end

    test "invalid or missing language choice re-renders the chooser with an error" do
      fresh = build_conn_without_language()

      response = post(fresh, ~p"/welcome", %{"language" => "xx"})
      assert response.status == 422
      assert Phoenix.Flash.get(response.assigns.flash, :error) =~ "supported language"
      refute get_session(response, "language_code")

      missing = post(build_conn_without_language(), ~p"/welcome", %{})
      assert missing.status == 422
      refute get_session(missing, "language_code")
    end

    test "a signed-in visitor's Spanish choice persists to their account settings" do
      user = user_fixture()
      {token, _token_struct} = Accounts.generate_user_session_token(user)

      conn =
        build_conn_without_language()
        |> init_test_session(%{})
        |> put_session(:user_token, token)

      conn = post(conn, ~p"/welcome", %{"language" => "es"})
      assert redirected_to(conn) == "/es"
      assert get_session(conn, "language_code") == "es"
      assert Settings.get_user_settings(user.id).default_language == "es"
    end

    test "a signed-in visitor's French choice persists to their account settings" do
      user = user_fixture()
      {token, _token_struct} = Accounts.generate_user_session_token(user)

      conn =
        build_conn_without_language()
        |> init_test_session(%{})
        |> put_session(:user_token, token)

      conn = post(conn, ~p"/welcome", %{"language" => "fr"})
      assert redirected_to(conn) == "/fr"
      assert get_session(conn, "language_code") == "fr"
      assert Settings.get_user_settings(user.id).default_language == "fr"
    end

    test "a signed-in visitor's choice persists to their account settings" do
      user = user_fixture()
      {token, _token_struct} = Accounts.generate_user_session_token(user)

      conn =
        build_conn_without_language()
        |> init_test_session(%{})
        |> put_session(:user_token, token)

      conn = post(conn, ~p"/welcome", %{"language" => "ru"})
      assert redirected_to(conn) == "/ru"
      assert get_session(conn, "language_code") == "ru"
      assert Settings.get_user_settings(user.id).default_language == "ru"
    end

    test "logging in restores the account language into the session" do
      user = user_fixture()
      {:ok, _} = Settings.update_user_settings(user.id, %{default_language: "ru"})

      conn =
        build_conn_without_language()
        |> init_test_session(%{})
        |> post(~p"/users/log-in", %{
          "user" => %{"username" => user.username, "password" => "password1234"}
        })

      assert redirected_to(conn) == "/"
      assert get_session(conn, "language_code") == "ru"
    end

    test "logout keeps the chosen device language" do
      user = user_fixture()
      {:ok, _} = Settings.update_user_settings(user.id, %{default_language: "ru"})
      conn = log_in_user(build_conn_without_language(), user)

      conn = delete(conn, ~p"/users/log-out")
      assert redirected_to(conn) == "/"
      assert get_session(conn, "language_code") == "ru"

      response = get(recycle(conn), ~p"/ru")
      assert html_response(response, 200) =~ "library-page"
    end
  end
end
