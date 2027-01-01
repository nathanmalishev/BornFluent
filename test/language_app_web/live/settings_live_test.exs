defmodule LanguageAppWeb.SettingsLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Settings

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/settings")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture()}
    end

    test "renders all preference controls with the user's current values", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      assert has_element?(view, "#settings-page")
      assert has_element?(view, "#settings-form")
      assert has_element?(view, "#settings-save")
      assert has_element?(view, "#save-settings-button")
      assert has_element?(view, "#traditional-note")

      for id <- ~w(
           pinyin-mode-off
           pinyin-mode-smart
           pinyin-mode-full
           tone-colors-input
           show-english-input
           auto-scroll-input
           continuous-reading-input
           shadow-reading-input
           repeat-sentence-input
           shadow-pause-preset-2-0
           shadow-pause-preset-3-0
           shadow-pause-preset-5-0
           shadow-pause-preset-8-0
           shadow-pause-preset-custom
           repeat-pause-preset-2-0
           repeat-pause-preset-3-0
           repeat-pause-preset-5-0
           repeat-pause-preset-8-0
           repeat-pause-preset-custom
           theme-dark
           theme-warm
           theme-light
           font-size-small
           font-size-medium
           font-size-large
           font-size-xlarge
           playback-speed
         ) do
        assert has_element?(view, "##{id}"), "expected ##{id} to be rendered"
      end

      # Compatibility selects keep the form's named fields available.
      assert has_element?(view, "#settings-form select[name='user_settings[theme]']")
      assert has_element?(view, "#settings-form select[name='user_settings[font_size]']")
      assert has_element?(view, "#settings-form select[name='user_settings[pinyin_mode]']")

      assert has_element?(view, "#pinyin-mode-smart[aria-pressed='true']")
      assert has_element?(view, "#theme-light[aria-pressed='true']")
      assert view |> element("#theme-light") |> render() =~ "White"
      assert view |> element("#theme-warm") |> render() =~ "Warm"
      assert view |> element("#theme-dark") |> render() =~ "Dark"
      assert has_element?(view, "#font-size-medium[aria-pressed='true']")
      assert has_element?(view, "#tone-colors-input[checked]")
      assert has_element?(view, "#auto-scroll-input[checked]")
      refute has_element?(view, "#show-english-input[checked]")
      assert has_element?(view, "#continuous-reading-input[checked]")
      refute has_element?(view, "#shadow-reading-input[checked]")
      refute has_element?(view, "#repeat-sentence-input[checked]")
      assert has_element?(view, "#shadow-pause-preset-3-0[aria-pressed='true']")
      refute has_element?(view, "#shadow-pause-preset-custom[aria-pressed='true']")
      refute has_element?(view, "#shadow-pause-seconds")
      assert has_element?(view, "#repeat-pause-preset-3-0[aria-pressed='true']")
      refute has_element?(view, "#repeat-pause-preset-custom[aria-pressed='true']")
      refute has_element?(view, "#repeat-pause-seconds")

      # Avoid `phx-value-value`: LiveView's JS extractMeta overwrites it with
      # the button's native (empty) `value` property before pushing the event.
      assert has_element?(view, "#theme-warm[phx-value-setting='warm']")
      refute has_element?(view, "[phx-value-value]")
    end

    test "selecting options updates the form, previews theme, and saves on submit", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      view |> element("#theme-warm") |> render_click()
      assert_push_event(view, "set-theme", %{theme: "warm"})
      assert has_element?(view, "#theme-warm[aria-pressed='true']")
      refute has_element?(view, "#theme-dark[aria-pressed='true']")
      # Preview only until the user saves.
      assert is_nil(Settings.get_user_settings(user.id).id)

      view |> element("#font-size-large") |> render_click()
      assert has_element?(view, "#font-size-large[aria-pressed='true']")

      view |> element("#pinyin-mode-full") |> render_click()
      assert has_element?(view, "#pinyin-mode-full[aria-pressed='true']")

      view |> element("#playback-speed-preset-1-5") |> render_click()
      assert has_element?(view, "#playback-speed[value='1.5']")

      view |> element("#shadow-pause-preset-5-0") |> render_click()
      assert has_element?(view, "#shadow-pause-preset-5-0[aria-pressed='true']")
      refute has_element?(view, "#shadow-pause-seconds")

      view |> element("#repeat-pause-preset-5-0") |> render_click()
      assert has_element?(view, "#repeat-pause-preset-5-0[aria-pressed='true']")
      refute has_element?(view, "#repeat-pause-seconds")

      view |> form("#settings-form") |> render_submit()

      assert has_element?(view, "#flash-info")
      assert_push_event(view, "set-theme", %{theme: "warm"})

      settings = Settings.get_user_settings(user.id)
      assert settings.theme == "warm"
      assert settings.font_size == "large"
      assert settings.pinyin_mode == "full"
      assert settings.playback_speed == 1.5
      assert settings.shadow_pause_seconds == 5.0
      assert settings.repeat_pause_seconds == 5.0
    end

    test "saving toggles and playback speed persists them", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      view |> element("#shadow-pause-preset-custom") |> render_click()

      view
      |> form("#settings-form",
        user_settings: %{
          "tone_colors" => "false",
          "show_english" => "true",
          "playback_speed" => "1.25",
          "pinyin_mode" => "off",
          "theme" => "light",
          "font_size" => "xlarge",
          "auto_scroll" => "false",
          "continuous_reading" => "true",
          "shadow_reading" => "true",
          "shadow_pause_seconds" => "7.5",
          "repeat_sentence" => "true"
        }
      )
      |> render_submit()

      assert has_element?(view, "#flash-info")
      assert_push_event(view, "set-theme", %{theme: "light"})

      settings = Settings.get_user_settings(user.id)
      assert settings.tone_colors == false
      assert settings.show_english == true
      assert settings.playback_speed == 1.25
      assert settings.pinyin_mode == "off"
      assert settings.theme == "light"
      assert settings.font_size == "xlarge"
      assert settings.auto_scroll == false
      assert settings.continuous_reading == true
      assert settings.shadow_reading == true
      assert settings.shadow_pause_seconds == 7.5
      assert settings.repeat_sentence == true

      # Reloading the page renders the persisted values as active.
      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(~p"/settings")
      assert has_element?(reloaded, "#theme-light[aria-pressed='true']")
      assert has_element?(reloaded, "#font-size-xlarge[aria-pressed='true']")
      assert has_element?(reloaded, "#pinyin-mode-off[aria-pressed='true']")
      assert has_element?(reloaded, "#playback-speed[value='1.25']")
      assert has_element?(reloaded, "#continuous-reading-input[checked]")
      assert has_element?(reloaded, "#shadow-reading-input[checked]")
      assert has_element?(reloaded, "#repeat-sentence-input[checked]")
      assert has_element?(reloaded, "#shadow-pause-preset-custom[aria-pressed='true']")
      assert has_element?(reloaded, "#shadow-pause-seconds[value='7.5']")
    end

    test "custom shadow pause reveals the input and saves an arbitrary value", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      refute has_element?(view, "#shadow-pause-seconds")

      view |> element("#shadow-pause-preset-custom") |> render_click()
      assert has_element?(view, "#shadow-pause-preset-custom[aria-pressed='true']")
      refute has_element?(view, "#shadow-pause-preset-3-0[aria-pressed='true']")
      assert has_element?(view, "#shadow-pause-seconds[value='3.0']")

      view
      |> form("#settings-form", user_settings: %{"shadow_pause_seconds" => "12.5"})
      |> render_change()

      assert has_element?(view, "#shadow-pause-preset-custom[aria-pressed='true']")
      assert has_element?(view, "#shadow-pause-seconds[value='12.5']")

      view |> form("#settings-form") |> render_submit()
      assert has_element?(view, "#flash-info")
      assert Settings.get_user_settings(user.id).shadow_pause_seconds == 12.5

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(~p"/settings")
      assert has_element?(reloaded, "#shadow-pause-preset-custom[aria-pressed='true']")
      assert has_element?(reloaded, "#shadow-pause-seconds[value='12.5']")

      reloaded |> element("#shadow-pause-preset-5-0") |> render_click()
      assert has_element?(reloaded, "#shadow-pause-preset-5-0[aria-pressed='true']")
      refute has_element?(reloaded, "#shadow-pause-seconds")
    end

    test "repeat pause presets and custom values persist", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      refute has_element?(view, "#repeat-pause-seconds")
      view |> element("#repeat-pause-preset-custom") |> render_click()
      assert has_element?(view, "#repeat-pause-preset-custom[aria-pressed='true']")
      assert has_element?(view, "#repeat-pause-seconds[value='3.0']")

      view
      |> form("#settings-form", user_settings: %{"repeat_pause_seconds" => "6.5"})
      |> render_change()

      assert has_element?(view, "#repeat-pause-seconds[value='6.5']")
      view |> form("#settings-form") |> render_submit()
      assert has_element?(view, "#flash-info")
      assert Settings.get_user_settings(user.id).repeat_pause_seconds == 6.5

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(~p"/settings")
      assert has_element?(reloaded, "#repeat-pause-preset-custom[aria-pressed='true']")
      assert has_element?(reloaded, "#repeat-pause-seconds[value='6.5']")

      reloaded |> element("#repeat-pause-preset-5-0") |> render_click()
      assert has_element?(reloaded, "#repeat-pause-preset-5-0[aria-pressed='true']")
      refute has_element?(reloaded, "#repeat-pause-seconds")
    end

    test "toggling checkboxes updates the form state before saving", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      view
      |> form("#settings-form",
        user_settings: %{"tone_colors" => "false", "show_english" => "true"}
      )
      |> render_change()

      refute has_element?(view, "#tone-colors-input[checked]")
      assert has_element?(view, "#show-english-input[checked]")
      assert is_nil(Settings.get_user_settings(user.id).id)

      view |> form("#settings-form") |> render_submit()

      assert has_element?(view, "#flash-info")
      settings = Settings.get_user_settings(user.id)
      assert settings.tone_colors == false
      assert settings.show_english == true
    end

    test "auto-scroll checkbox can be turned off before saving", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      view
      |> form("#settings-form", user_settings: %{"auto_scroll" => "false"})
      |> render_change()

      refute has_element?(view, "#auto-scroll-input[checked]")
      assert is_nil(Settings.get_user_settings(user.id).id)

      view |> form("#settings-form") |> render_submit()

      assert has_element?(view, "#flash-info")
      assert Settings.get_user_settings(user.id).auto_scroll == false
    end

    test "continuous reading checkbox can be toggled before saving", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      assert has_element?(view, "#continuous-reading-input[checked]")

      view
      |> form("#settings-form", user_settings: %{"continuous_reading" => "false"})
      |> render_change()

      refute has_element?(view, "#continuous-reading-input[checked]")
      assert is_nil(Settings.get_user_settings(user.id).id)

      view |> form("#settings-form") |> render_submit()

      assert has_element?(view, "#flash-info")
      assert Settings.get_user_settings(user.id).continuous_reading == false
    end

    test "hides the Traditional Chinese Phase 2 note for Russian, Spanish, and French settings",
         %{
           conn: conn,
           user: user
         } do
      {:ok, _} = Settings.update_user_settings(user.id, %{default_language: "ru"})
      conn = log_in_user(conn, user)

      {:ok, ru_view, _html} = live(conn, "/ru/settings")
      assert has_element?(ru_view, "#settings-page")
      refute has_element?(ru_view, "#traditional-note")

      {:ok, _} = Settings.update_user_settings(user.id, %{default_language: "es"})
      conn = log_in_user(conn, user)

      {:ok, es_view, _html} = live(conn, "/es/settings")
      assert has_element?(es_view, "#settings-page")
      refute has_element?(es_view, "#traditional-note")

      {:ok, _} = Settings.update_user_settings(user.id, %{default_language: "fr"})
      conn = log_in_user(conn, user)

      {:ok, fr_view, _html} = live(conn, "/fr/settings")
      assert has_element?(fr_view, "#settings-page")
      refute has_element?(fr_view, "#traditional-note")

      {:ok, zh_view, _html} = live(conn, "/zh/settings")
      assert has_element?(zh_view, "#traditional-note")
    end

    test "switching to French hides reading-aid and tone controls while Spanish and Russian keep them",
         %{conn: conn, user: user} do
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, "/settings")
      assert has_element?(view, "#settings-language-fr[aria-pressed='false']")

      view |> element("#settings-language-fr") |> render_click()
      assert_redirect(view, "/fr/settings")
      assert Settings.get_user_settings(user.id).default_language == "fr"

      {:ok, fr_view, _html} = live(conn, "/fr/settings")
      assert has_element?(fr_view, "#settings-page")
      assert has_element?(fr_view, "#settings-language-fr[aria-pressed='true']")
      assert has_element?(fr_view, "#settings-language-fr", "Français")
      assert has_element?(fr_view, "#settings-language-es[aria-pressed='false']")
      refute has_element?(fr_view, "#tone-colors-input")
      refute has_element?(fr_view, "#pinyin-mode-label")
      refute has_element?(fr_view, "#pinyin-mode-off")
      refute has_element?(fr_view, "#pinyin-mode-smart")
      refute has_element?(fr_view, "#pinyin-mode-full")
      refute has_element?(fr_view, "#pinyin-mode-select")
      refute has_element?(fr_view, "#settings-form select[name='user_settings[pinyin_mode]']")
      assert has_element?(fr_view, "#show-english-input")
      assert has_element?(fr_view, "#theme-light")

      # Spanish and Russian still expose their reading-aid (stress mark) controls.
      for {code, path} <- [{"es", "/es/settings"}, {"ru", "/ru/settings"}] do
        {:ok, _} = Settings.update_user_settings(user.id, %{default_language: code})
        lang_conn = log_in_user(conn, user)
        {:ok, lang_view, _html} = live(lang_conn, path)

        assert has_element?(lang_view, "#pinyin-mode-label")
        assert has_element?(lang_view, "#pinyin-mode-off")
        assert has_element?(lang_view, "#settings-form select[name='user_settings[pinyin_mode]']")
        refute has_element?(lang_view, "#tone-colors-input")
      end
    end

    test "selecting the current language preserves pending preferences and theme preview", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      view |> element("#theme-warm") |> render_click()
      assert_push_event(view, "set-theme", %{theme: "warm"})
      view |> element("#font-size-large") |> render_click()
      view |> element("#settings-language-zh") |> render_click()

      assert has_element?(view, "#theme-warm[aria-pressed='true']")
      assert has_element?(view, "#font-size-large[aria-pressed='true']")
      assert has_element?(view, "#flash-info")

      view |> form("#settings-form") |> render_submit()
      settings = Settings.get_user_settings(user.id)
      assert settings.theme == "warm"
      assert settings.font_size == "large"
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
      assert is_nil(Settings.get_user_settings(user.id).id)
    end

    test "invalid shadow pause shows a validation error and is not persisted", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/settings")

      view |> element("#shadow-pause-preset-custom") |> render_click()

      view
      |> form("#settings-form", user_settings: %{"shadow_pause_seconds" => "99"})
      |> render_submit()

      assert has_element?(view, "#settings-form .text-error")
      refute has_element?(view, "#flash-info")
      assert is_nil(Settings.get_user_settings(user.id).id)
    end
  end
end
