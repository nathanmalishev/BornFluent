defmodule LanguageApp.Content.NumberAudioTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{NumberAudio, Speech}
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake
  alias LanguageApp.Storage

  setup do
    start_supervised!(SpeechFake)
    SpeechFake.reset()

    old_speech = Application.get_env(:language_app, Speech)
    old_storage = Application.get_env(:language_app, LanguageApp.Storage)

    tmp_root =
      Path.join(System.tmp_dir!(), "language_app_numbers_#{System.unique_integer([:positive])}")

    Application.put_env(:language_app, Speech, adapter: SpeechFake)

    Application.put_env(:language_app, LanguageApp.Storage,
      adapter: LanguageApp.Storage.Local,
      local: [root: tmp_root]
    )

    on_exit(fn ->
      File.rm_rf(tmp_root)

      if is_nil(old_speech) do
        Application.delete_env(:language_app, Speech)
      else
        Application.put_env(:language_app, Speech, old_speech)
      end

      if old_storage do
        Application.put_env(:language_app, LanguageApp.Storage, old_storage)
      else
        Application.delete_env(:language_app, LanguageApp.Storage)
      end
    end)

    :ok
  end

  test "ensure_url only returns pre-generated clips and never synthesizes" do
    assert {:error, :missing_number_audio} = NumberAudio.ensure_url("一百零五")
    assert SpeechFake.calls() == []

    assert {:ok, generated} = NumberAudio.generate_clip("一百零五")
    assert generated.synthesized == true
    assert generated.key == NumberAudio.key("一百零五")
    assert String.starts_with?(generated.key, "seed/audio/numbers/")

    assert Storage.exists?(generated.key) ||
             File.exists?(Path.join(Storage.Local.root(), generated.key))

    assert [%{text: "一百零五", opts: opts}] = SpeechFake.calls()
    assert opts[:voice] == Speech.default_voice()

    assert {:ok, url_info} = NumberAudio.ensure_url("一百零五")
    assert url_info.cached? == true
    assert url_info.key == generated.key
    assert url_info.url =~ generated.key
    assert length(SpeechFake.calls()) == 1
  end

  test "generate_clip skips existing clips unless forced" do
    assert {:ok, %{synthesized: true}} = NumberAudio.generate_clip("七")
    assert {:ok, %{synthesized: false}} = NumberAudio.generate_clip("七")
    assert length(SpeechFake.calls()) == 1

    assert {:ok, %{synthesized: true}} = NumberAudio.generate_clip("七", force: true)
    assert length(SpeechFake.calls()) == 2
  end

  test "checks remote existence for cache population but allows gameplay HEAD skip" do
    old_storage = Application.get_env(:language_app, LanguageApp.Storage)
    key = NumberAudio.key("四十二")
    Application.put_env(:language_app, LanguageApp.Storage, adapter: LanguageApp.StorageStub)
    Application.put_env(:language_app, :storage_stub_missing, [key])

    on_exit(fn ->
      Application.delete_env(:language_app, :storage_stub_missing)
      if old_storage, do: Application.put_env(:language_app, LanguageApp.Storage, old_storage)
    end)

    assert {:error, :missing_number_audio} = NumberAudio.ensure_url("四十二")
    assert {:ok, %{cached?: true}} = NumberAudio.ensure_url("四十二", assume_remote_exists: true)

    assert {:ok, %{synthesized: true}} =
             NumberAudio.generate_clip("四十二", assume_remote_exists: true)

    assert Enum.any?(SpeechFake.calls(), &(&1.text == "四十二"))
  end

  test "rejects blank text" do
    assert {:error, :invalid_text} = NumberAudio.ensure_url("  ")
    assert {:error, :invalid_text} = NumberAudio.generate_clip("  ")
  end

  test "generator helper generates requested texts with fake adapter" do
    summary =
      Mix.Tasks.Content.GenerateNumberAudio.generate(["七", "四十二"],
        speech_opts: [adapter: SpeechFake],
        concurrency: 1
      )

    assert summary.generated == 2
    assert summary.skipped == 0
    assert summary.failed == []
    assert Enum.map(SpeechFake.calls(), & &1.text) |> Enum.sort() == ["七", "四十二"]

    second =
      Mix.Tasks.Content.GenerateNumberAudio.generate(["七", "四十二"],
        speech_opts: [adapter: SpeechFake],
        concurrency: 1
      )

    assert second.generated == 0
    assert second.skipped == 2
  end

  test "Spanish clips use the es seed prefix and pinned Elvira voice while zh stays unchanged" do
    zh_key = NumberAudio.key("一百零五")
    es_key = NumberAudio.key("ciento cinco", language: "es")

    assert String.starts_with?(zh_key, "seed/audio/numbers/")
    assert String.starts_with?(es_key, "es/seed/audio/numbers/")
    assert zh_key != es_key
    assert NumberAudio.key("ciento cinco", "es") == es_key

    assert {:ok, generated} = NumberAudio.generate_clip("ciento cinco", language: "es")
    assert generated.synthesized == true
    assert generated.key == es_key
    assert generated.key =~ "es/seed/audio/numbers/"

    assert [%{text: "ciento cinco", opts: opts}] = SpeechFake.calls()
    assert opts[:voice] == Speech.default_voice("es")
    assert opts[:voice] == "es-ES-ElviraNeural"
    assert opts[:language] == "es"

    assert {:ok, url_info} = NumberAudio.ensure_url("ciento cinco", language: "es")
    assert url_info.cached? == true
    assert url_info.key == es_key

    # Language isolation: the same text under zh has a different prefix/key and is missing.
    assert {:error, :missing_number_audio} = NumberAudio.ensure_url("ciento cinco")
    assert {:error, :missing_number_audio} = NumberAudio.ensure_url("一百零五", language: "es")
  end

  test "Spanish generation ignores per-request voice overrides" do
    assert {:ok, %{synthesized: true}} =
             NumberAudio.generate_clip("veintiuno",
               language: "es",
               speech_opts: [voice: "zh-CN-XiaoxiaoNeural"]
             )

    assert [%{text: "veintiuno", opts: opts}] = SpeechFake.calls()
    assert opts[:voice] == "es-ES-ElviraNeural"
    assert opts[:language] == "es"
  end

  test "French clips use the fr seed prefix and pinned Denise voice while other languages stay unchanged" do
    zh_key = NumberAudio.key("一百零五")
    fr_key = NumberAudio.key("vingt et un", language: "fr")

    assert String.starts_with?(zh_key, "seed/audio/numbers/")
    assert String.starts_with?(fr_key, "fr/seed/audio/numbers/")
    assert zh_key != fr_key
    assert NumberAudio.key("vingt et un", "fr") == fr_key

    assert {:ok, generated} = NumberAudio.generate_clip("vingt et un", language: "fr")
    assert generated.synthesized == true
    assert generated.key == fr_key
    assert generated.key =~ "fr/seed/audio/numbers/"

    assert [%{text: "vingt et un", opts: opts}] = SpeechFake.calls()
    assert opts[:voice] == Speech.default_voice("fr")
    assert opts[:voice] == "fr-FR-DeniseNeural"
    assert opts[:language] == "fr"

    assert {:ok, url_info} = NumberAudio.ensure_url("vingt et un", language: "fr")
    assert url_info.cached? == true
    assert url_info.key == fr_key

    # Language isolation: the same text under zh has a different prefix/key and is missing.
    assert {:error, :missing_number_audio} = NumberAudio.ensure_url("vingt et un")
    assert {:error, :missing_number_audio} = NumberAudio.ensure_url("一百零五", language: "fr")
  end

  test "French generation ignores per-request voice overrides" do
    assert {:ok, %{synthesized: true}} =
             NumberAudio.generate_clip("vingt et un",
               language: "fr",
               speech_opts: [voice: "zh-CN-XiaoxiaoNeural"]
             )

    assert [%{text: "vingt et un", opts: opts}] = SpeechFake.calls()
    assert opts[:voice] == "fr-FR-DeniseNeural"
    assert opts[:language] == "fr"
  end

  test "generator helper generates French texts with fake adapter and rejects unsupported languages" do
    summary =
      Mix.Tasks.Content.GenerateNumberAudio.generate(["un", "vingt et un"],
        speech_opts: [adapter: SpeechFake],
        language: "fr",
        concurrency: 1
      )

    assert summary.generated == 2
    assert summary.skipped == 0
    assert summary.failed == []
    assert Enum.map(SpeechFake.calls(), & &1.text) |> Enum.sort() == ["un", "vingt et un"]
    assert Enum.all?(SpeechFake.calls(), &(&1.opts[:voice] == "fr-FR-DeniseNeural"))
    assert Enum.all?(SpeechFake.calls(), &(&1.opts[:language] == "fr"))

    assert_raise Mix.Error, ~r/unsupported language/, fn ->
      Mix.Tasks.Content.GenerateNumberAudio.generate(["un"], language: "ru")
    end
  end

  test "generator helper generates Spanish texts with fake adapter and rejects unsupported languages" do
    summary =
      Mix.Tasks.Content.GenerateNumberAudio.generate(["veintiuno", "ciento cinco"],
        speech_opts: [adapter: SpeechFake],
        language: "es",
        concurrency: 1
      )

    assert summary.generated == 2
    assert summary.skipped == 0
    assert summary.failed == []
    assert Enum.map(SpeechFake.calls(), & &1.text) |> Enum.sort() == ["ciento cinco", "veintiuno"]
    assert Enum.all?(SpeechFake.calls(), &(&1.opts[:voice] == "es-ES-ElviraNeural"))
    assert Enum.all?(SpeechFake.calls(), &(&1.opts[:language] == "es"))

    assert_raise Mix.Error, ~r/unsupported language/, fn ->
      Mix.Tasks.Content.GenerateNumberAudio.generate(["uno"], language: "ru")
    end
  end
end
