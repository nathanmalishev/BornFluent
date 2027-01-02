defmodule LanguageApp.SettingsTest do
  use LanguageApp.DataCase

  alias LanguageApp.Settings
  alias LanguageApp.Settings.UserSettings

  describe "defaults/0 and get_user_settings/1" do
    test "defaults/0 returns the documented default map" do
      assert Settings.defaults() == %{
               default_language: "zh",
               pinyin_mode: "smart",
               show_english: false,
               tone_colors: true,
               theme: "light",
               font_size: "medium",
               playback_speed: 1.0,
               auto_scroll: true,
               continuous_reading: true,
               flashcard_mode: "read",
               shadow_reading: false,
               shadow_pause_seconds: 3.0,
               repeat_sentence: false,
               repeat_pause_seconds: 3.0
             }
    end

    test "get_user_settings/1 returns defaults without writing a row" do
      user = user_fixture()

      settings = Settings.get_user_settings(user.id)

      assert settings.user_id == user.id
      assert settings.default_language == "zh"
      assert settings.pinyin_mode == "smart"
      assert settings.show_english == false
      assert settings.tone_colors == true
      assert settings.theme == "light"
      assert settings.font_size == "medium"
      assert settings.playback_speed == 1.0
      assert settings.auto_scroll == true
      assert settings.continuous_reading == true
      assert settings.flashcard_mode == "read"
      assert settings.shadow_reading == false
      assert settings.shadow_pause_seconds == 3.0
      assert settings.repeat_sentence == false
      assert settings.repeat_pause_seconds == 3.0
      assert is_nil(settings.id)
      assert Repo.aggregate(UserSettings, :count, :id) == 0
    end

    test "get_user_settings/1 returns the persisted row after update" do
      user = user_fixture()
      {:ok, updated} = Settings.update_user_settings(user.id, %{theme: "warm"})

      loaded = Settings.get_user_settings(user.id)
      assert loaded.id == updated.id
      assert loaded.theme == "warm"
    end
  end

  describe "default continuous reading migration" do
    test "preserves an explicit persisted false opt-out" do
      user = user_fixture()
      {:ok, settings} = Settings.update_user_settings(user.id, %{continuous_reading: false})
      assert settings.continuous_reading == false

      migration =
        Path.expand("priv/repo/migrations/20261220000410_default_continuous_reading_true.exs")

      Code.require_file(migration)

      module =
        Module.concat([
          LanguageApp.Repo.Migrations,
          DefaultContinuousReadingTrue
        ])

      assert :ok = apply(module, :up, [])
      assert Settings.get_user_settings(user.id).continuous_reading == false
    end
  end

  describe "update_user_settings/2" do
    setup do
      %{user: user_fixture()}
    end

    test "creates a settings row with defaults and applies overrides", %{user: user} do
      assert {:ok, %UserSettings{} = settings} =
               Settings.update_user_settings(user.id, %{
                 pinyin_mode: "full",
                 show_english: true,
                 tone_colors: false,
                 theme: "light",
                 font_size: "xlarge",
                 playback_speed: 1.25,
                 auto_scroll: false,
                 continuous_reading: true,
                 flashcard_mode: "both",
                 shadow_reading: true,
                 shadow_pause_seconds: 5.5,
                 repeat_sentence: true,
                 repeat_pause_seconds: 6.5
               })

      assert settings.user_id == user.id
      assert settings.pinyin_mode == "full"
      assert settings.show_english == true
      assert settings.tone_colors == false
      assert settings.theme == "light"
      assert settings.font_size == "xlarge"
      assert settings.playback_speed == 1.25
      assert settings.auto_scroll == false
      assert settings.continuous_reading == true
      assert settings.flashcard_mode == "both"
      assert settings.shadow_reading == true
      assert settings.shadow_pause_seconds == 5.5
      assert settings.repeat_sentence == true
      assert settings.repeat_pause_seconds == 6.5
    end

    test "updates the existing row without duplicating", %{user: user} do
      {:ok, first} = Settings.update_user_settings(user.id, %{theme: "light"})
      {:ok, second} = Settings.update_user_settings(user.id, %{theme: "warm", font_size: "large"})

      assert first.id == second.id
      assert second.theme == "warm"
      assert second.font_size == "large"
      assert Repo.aggregate(UserSettings, :count, :id) == 1
    end

    test "keeps existing values for fields not supplied", %{user: user} do
      {:ok, _} = Settings.update_user_settings(user.id, %{theme: "warm", font_size: "large"})
      {:ok, updated} = Settings.update_user_settings(user.id, %{show_english: true})

      assert updated.theme == "warm"
      assert updated.font_size == "large"
      assert updated.show_english == true
    end

    test "validates enum fields", %{user: user} do
      assert {:error, changeset} = Settings.update_user_settings(user.id, %{theme: "neon"})
      assert "is invalid" in errors_on(changeset).theme

      assert {:error, changeset} =
               Settings.update_user_settings(user.id, %{pinyin_mode: "sometimes"})

      assert "is invalid" in errors_on(changeset).pinyin_mode

      assert {:error, changeset} = Settings.update_user_settings(user.id, %{font_size: "giant"})
      assert "is invalid" in errors_on(changeset).font_size

      assert {:error, changeset} =
               Settings.update_user_settings(user.id, %{flashcard_mode: "silent"})

      assert "is invalid" in errors_on(changeset).flashcard_mode
    end

    test "validates playback_speed bounds", %{user: user} do
      assert {:error, changeset} = Settings.update_user_settings(user.id, %{playback_speed: 0.1})
      assert Map.has_key?(errors_on(changeset), :playback_speed)

      assert {:error, changeset} = Settings.update_user_settings(user.id, %{playback_speed: 3.5})
      assert Map.has_key?(errors_on(changeset), :playback_speed)

      assert {:ok, settings} = Settings.update_user_settings(user.id, %{playback_speed: 2.0})
      assert settings.playback_speed == 2.0
    end

    test "validates shadow_pause_seconds bounds", %{user: user} do
      assert {:error, changeset} =
               Settings.update_user_settings(user.id, %{shadow_pause_seconds: 0.5})

      assert Map.has_key?(errors_on(changeset), :shadow_pause_seconds)

      assert {:error, changeset} =
               Settings.update_user_settings(user.id, %{shadow_pause_seconds: 31.0})

      assert Map.has_key?(errors_on(changeset), :shadow_pause_seconds)

      assert {:ok, settings} =
               Settings.update_user_settings(user.id, %{shadow_pause_seconds: 7.5})

      assert settings.shadow_pause_seconds == 7.5
    end

    test "validates repeat_pause_seconds bounds", %{user: user} do
      assert {:error, changeset} =
               Settings.update_user_settings(user.id, %{repeat_pause_seconds: 0.5})

      assert Map.has_key?(errors_on(changeset), :repeat_pause_seconds)

      assert {:error, changeset} =
               Settings.update_user_settings(user.id, %{repeat_pause_seconds: 31.0})

      assert Map.has_key?(errors_on(changeset), :repeat_pause_seconds)

      assert {:ok, settings} =
               Settings.update_user_settings(user.id, %{repeat_pause_seconds: 7.5})

      assert settings.repeat_pause_seconds == 7.5
    end

    test "returns a changeset error for an unknown user" do
      assert {:error, changeset} = Settings.update_user_settings(-1, %{theme: "light"})
      assert "does not exist" in errors_on(changeset).user_id
    end
  end

  describe "ensure_user_settings/1, change_user_settings/2" do
    test "ensure_user_settings/1 inserts defaults once and returns the same row afterwards" do
      user = user_fixture()

      assert {:ok, created} = Settings.ensure_user_settings(user.id)
      assert created.id
      assert created.theme == "light"
      assert created.playback_speed == 1.0

      assert {:ok, again} = Settings.ensure_user_settings(user.id)
      assert again.id == created.id
      assert Repo.aggregate(UserSettings, :count, :id) == 1
    end

    test "ensure_user_settings/1 returns an error for an unknown user" do
      assert {:error, changeset} = Settings.ensure_user_settings(-1)
      assert "does not exist" in errors_on(changeset).user_id
    end

    test "change_user_settings/2 returns a changeset without persisting" do
      user = user_fixture()
      changeset = Settings.change_user_settings(user.id, %{theme: "warm"})
      assert changeset.valid?
      assert Ecto.Changeset.get_change(changeset, :theme) == "warm"
      assert Repo.aggregate(UserSettings, :count, :id) == 0

      settings = Settings.get_user_settings(user.id)
      changeset = Settings.change_user_settings(settings, %{theme: "bogus"})
      refute changeset.valid?
    end

    test "deleting a user cascades their settings" do
      user = user_fixture()
      {:ok, settings} = Settings.ensure_user_settings(user.id)
      Repo.delete!(user)
      assert Repo.get(UserSettings, settings.id) == nil
    end
  end

  describe "default_language" do
    test "persists zh/ru/es/fr and rejects unsupported languages" do
      user = user_fixture()
      assert Settings.get_user_settings(user.id).default_language == "zh"

      assert {:ok, %UserSettings{default_language: "ru"}} =
               Settings.update_user_settings(user.id, %{default_language: "ru"})

      assert Settings.get_user_settings(user.id).default_language == "ru"

      assert {:ok, %UserSettings{default_language: "es"}} =
               Settings.update_user_settings(user.id, %{default_language: "es"})

      assert Settings.get_user_settings(user.id).default_language == "es"

      assert {:ok, %UserSettings{default_language: "fr"}} =
               Settings.update_user_settings(user.id, %{default_language: "fr"})

      assert Settings.get_user_settings(user.id).default_language == "fr"

      assert {:error, changeset} =
               Settings.update_user_settings(user.id, %{default_language: "de"})

      assert "is invalid" in errors_on(changeset).default_language
    end
  end
end
