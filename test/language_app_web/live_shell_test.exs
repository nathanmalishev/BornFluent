defmodule LanguageAppWeb.LiveShellTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Settings, Vocabulary}

  setup do
    %{user: user_fixture()}
  end

  describe "LibraryLive (/)" do
    test "renders the public placeholder inside the app shell", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#library-page")
      assert has_element?(view, "#bottom-nav")
      assert has_element?(view, "#nav-library")
      assert has_element?(view, "#nav-vocab")
      assert has_element?(view, "#nav-settings")
      assert has_element?(view, "#nav-account[href='/users/log-in']")
      assert has_element?(view, "#flash-group")
    end

    test "signs in the current scope for nav and account link", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/")

      assert has_element?(view, "#nav-account[href='/account']")
    end
  end

  describe "protected LiveViews when signed out" do
    test "redirect to the login page", %{conn: conn} do
      for path <- ["/vocab", "/settings", "/account"] do
        conn = get(conn, path)
        assert redirected_to(conn) == "/users/log-in"
      end
    end
  end

  describe "VocabLive (/vocab)" do
    test "renders the due-word count for the signed-in user", %{conn: conn, user: user} do
      entry = dictionary_entry_fixture()
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#vocab-page")
      assert has_element?(view, "#vocab-due-summary")
      assert view |> element("#due-count") |> render() =~ "1"
    end
  end

  describe "SettingsLive (/settings)" do
    test "renders the settings form with current values", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      assert has_element?(view, "#settings-page")
      assert has_element?(view, "#settings-form")
      assert has_element?(view, "#settings-form select[name='user_settings[theme]']")
      assert has_element?(view, "#settings-form select[name='user_settings[font_size]']")
      assert has_element?(view, "#auto-scroll-input[checked]")
      assert has_element?(view, "#settings-save")
    end

    test "submitting valid settings persists them and shows a flash", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      view
      |> form("#settings-form",
        user_settings: %{
          "theme" => "warm",
          "font_size" => "large",
          "playback_speed" => "1.25",
          "show_english" => "true",
          "pinyin_mode" => "full",
          "tone_colors" => "false",
          "auto_scroll" => "false"
        }
      )
      |> render_submit()

      assert has_element?(view, "#flash-info")

      settings = Settings.get_user_settings(user.id)
      assert settings.theme == "warm"
      assert settings.font_size == "large"
      assert settings.playback_speed == 1.25
      assert settings.show_english == true
      assert settings.pinyin_mode == "full"
      assert settings.tone_colors == false
      assert settings.auto_scroll == false
    end

    test "invalid settings show validation errors and are not persisted", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      view
      |> form("#settings-form", user_settings: %{"playback_speed" => "99"})
      |> render_submit()

      assert has_element?(view, "#settings-form .text-error")
      refute has_element?(view, "#flash-info")
      assert Settings.get_user_settings(user.id).theme == "light"
      assert is_nil(Settings.get_user_settings(user.id).id)
    end
  end

  describe "AccountLive (/account)" do
    test "shows the signed-in username and a CSRF-protected logout form", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/account")

      assert has_element?(view, "#account-page")
      assert view |> element("#account-username") |> render() =~ user.username
      assert has_element?(view, "#logout-form[action='/users/log-out']")
      assert has_element?(view, "#logout-form input[name='_csrf_token']")
      assert has_element?(view, "#logout-form input[name='_method'][value='delete']")
      assert has_element?(view, "#logout-button")
      assert has_element?(view, "#nav-account[href='/account']")
    end
  end
end
