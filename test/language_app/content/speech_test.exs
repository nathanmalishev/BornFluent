defmodule LanguageApp.Content.SpeechTest do
  use ExUnit.Case, async: false

  alias LanguageApp.Content.{Speech, Timing}
  alias LanguageApp.Content.Speech.{Azure, Fake}

  describe "Speech configuration" do
    test "defaults to the Azure adapter and resolves voice/script" do
      assert Speech.adapter([]) == Azure
      assert Speech.adapter(adapter: Fake) == Fake
      assert Speech.voice([]) == "zh-CN-XiaoxiaoNeural"
      assert Speech.voice(voice: "zh-CN-YunxiNeural") == "zh-CN-YunxiNeural"
      assert Speech.english_voice(english_voice: "en-US-GuyNeural") == "en-US-GuyNeural"

      with_env(%{"AZURE_SPEECH_ENGLISH_VOICE" => nil}, fn ->
        assert Speech.english_voice([]) == "en-US-AriaNeural"
      end)

      assert File.exists?(Speech.script_path([]))
      assert Speech.script_path(script: "/tmp/custom.py") == "/tmp/custom.py"
    end

    test "supports Spanish voices with a pinned default female voice" do
      assert Speech.default_voice("es") == "es-ES-ElviraNeural"
      assert Speech.default_voice(:es) == "es-ES-ElviraNeural"
      assert "es-ES-ElviraNeural" in Speech.voices("es")
      assert "es-ES-XimenaNeural" in Speech.voices_for_gender(:female, "es")
      assert "es-ES-AlvaroNeural" in Speech.voices_for_gender(:male, "es")
      assert Speech.valid_voice?("es-ES-ElviraNeural", "es")
      assert Speech.valid_voice?("es-ES-AlvaroNeural", "es")
      refute Speech.valid_voice?("es-ES-ElviraNeural", "ru")
      refute Speech.valid_voice?("ru-RU-SvetlanaNeural", "es")
      assert Speech.resolve_voice("es-ES-ElviraNeural", "es") == "es-ES-ElviraNeural"
      assert Speech.resolve_voice("bogus", "es") == "es-ES-ElviraNeural"
      assert Speech.voice(language: "es") == "es-ES-ElviraNeural"
      assert Speech.story_voice(language: "es") in Speech.voices("es")
      assert {"Elvira · warm female", "es-ES-ElviraNeural"} in Speech.voice_options("es")
      assert Speech.voice_gender("es-ES-ElviraNeural") == :female
      assert Speech.voice_gender("es-ES-AlvaroNeural") == :male
    end

    test "supports French voices with a pinned default female voice" do
      assert Speech.default_voice("fr") == "fr-FR-DeniseNeural"
      assert Speech.default_voice(:fr) == "fr-FR-DeniseNeural"
      assert "fr-FR-DeniseNeural" in Speech.voices("fr")
      assert "fr-FR-EloiseNeural" in Speech.voices("fr")
      assert "fr-FR-HenriNeural" in Speech.voices("fr")
      assert "fr-FR-EloiseNeural" in Speech.voices_for_gender(:female, "fr")
      assert "fr-FR-HenriNeural" in Speech.voices_for_gender(:male, "fr")
      assert Speech.valid_voice?("fr-FR-DeniseNeural", "fr")
      assert Speech.valid_voice?("fr-FR-HenriNeural", "fr")
      refute Speech.valid_voice?("fr-FR-DeniseNeural", "es")
      refute Speech.valid_voice?("es-ES-ElviraNeural", "fr")
      refute Speech.valid_voice?("ru-RU-SvetlanaNeural", "fr")
      assert Speech.resolve_voice("fr-FR-EloiseNeural", "fr") == "fr-FR-EloiseNeural"
      assert Speech.resolve_voice("bogus", "fr") == "fr-FR-DeniseNeural"
      assert Speech.voice(language: "fr") == "fr-FR-DeniseNeural"
      assert Speech.story_voice(language: "fr") in Speech.voices("fr")
      assert {"Denise · warm female", "fr-FR-DeniseNeural"} in Speech.voice_options("fr")
      assert {"Eloise · clear female", "fr-FR-EloiseNeural"} in Speech.voice_options("fr")
      assert {"Henri · friendly male", "fr-FR-HenriNeural"} in Speech.voice_options("fr")
      assert Speech.voice_gender("fr-FR-DeniseNeural") == :female
      assert Speech.voice_gender("fr-FR-EloiseNeural") == :female
      assert Speech.voice_gender("fr-FR-HenriNeural") == :male
    end

    test "classifies voices by gender and filters the pool by gender" do
      assert Speech.voice_gender("zh-CN-XiaoxiaoNeural") == :female
      assert Speech.voice_gender("zh-CN-YunxiNeural") == :male
      assert Speech.voice_gender("unknown-voice") == nil
      assert Speech.normalize_gender("Male") == :male
      assert Speech.normalize_gender("female") == :female
      assert Speech.normalize_gender("other") == nil

      female = Speech.voices(:female)
      male = Speech.voices(:male)
      assert "zh-CN-XiaoxiaoNeural" in female
      assert "zh-CN-YunxiNeural" in male
      assert Enum.all?(female, &(Speech.voice_gender(&1) == :female))
      assert Enum.all?(male, &(Speech.voice_gender(&1) == :male))
      assert Enum.sort(female ++ male) == Enum.sort(Speech.voices())
    end

    test "offers a curated Mandarin voice pool and picks randomly per story" do
      voices = Speech.voices()
      assert length(voices) > 1
      assert "zh-CN-XiaoxiaoNeural" in voices
      assert "zh-CN-YunxiNeural" in voices

      assert Speech.story_voice(voice: "zh-CN-YunxiNeural") == "zh-CN-YunxiNeural"
      assert Speech.story_voice() in voices

      draws = for _ <- 1..50, do: Speech.story_voice()
      assert Enum.all?(draws, &(&1 in voices))
      assert length(Enum.uniq(draws)) > 1
    end

    test "accepts the configured Chinese pin even outside AZURE_SPEECH_VOICES, scoped to Chinese" do
      with_env(
        %{
          "AZURE_SPEECH_VOICE" => "zh-CN-YunyangNeural",
          "AZURE_SPEECH_VOICES" => "zh-CN-XiaoyiNeural"
        },
        fn ->
          assert Speech.valid_voice?("zh-CN-YunyangNeural", "zh")
          assert Speech.valid_voice?("zh-CN-YunyangNeural", nil)
          refute Speech.valid_voice?("zh-CN-YunyangNeural", "ru")
          assert Speech.resolve_voice("zh-CN-YunyangNeural", "zh") == "zh-CN-YunyangNeural"
          assert Speech.default_voice("zh") == "zh-CN-XiaoxiaoNeural"
        end
      )
    end

    test "voices/1 with gender strings filters the configured pool" do
      with_env(
        %{
          "AZURE_SPEECH_VOICE" => "",
          "AZURE_SPEECH_VOICES" => "zh-CN-YunxiNeural, zh-CN-XiaoyiNeural"
        },
        fn ->
          assert Speech.voices("female") == ["zh-CN-XiaoyiNeural"]
          assert Speech.voices("male") == ["zh-CN-YunxiNeural"]
        end
      )
    end

    test "voices/1 with no gender match falls back to the configured pool" do
      with_env(
        %{
          "AZURE_SPEECH_VOICE" => "",
          "AZURE_SPEECH_VOICES" => "zh-CN-XiaoyiNeural"
        },
        fn ->
          assert Speech.voices(:male) == ["zh-CN-XiaoyiNeural"]
          assert Speech.voices(:female) == ["zh-CN-XiaoyiNeural"]
        end
      )
    end

    test "AZURE_SPEECH_VOICE pins a voice and AZURE_SPEECH_VOICES overrides the pool" do
      with_env(
        %{
          "AZURE_SPEECH_VOICE" => "zh-CN-YunyangNeural",
          "AZURE_SPEECH_VOICES" => "zh-CN-YunxiNeural, zh-CN-XiaoyiNeural"
        },
        fn ->
          assert Speech.story_voice() == "zh-CN-YunyangNeural"
          assert Speech.voice([]) == "zh-CN-YunyangNeural"
        end
      )

      with_env(
        %{
          "AZURE_SPEECH_VOICE" => "",
          "AZURE_SPEECH_VOICES" => "zh-CN-YunxiNeural, zh-CN-XiaoyiNeural"
        },
        fn ->
          assert Speech.voices() == ["zh-CN-YunxiNeural", "zh-CN-XiaoyiNeural"]
          assert Speech.story_voice() in ["zh-CN-YunxiNeural", "zh-CN-XiaoyiNeural"]
          assert Speech.voice([]) == "zh-CN-XiaoxiaoNeural"
        end
      )
    end
  end

  describe "Speech.Fake" do
    setup do
      start_supervised!(Fake)
      :ok
    end

    test "returns deterministic audio, duration and per-character word boundaries" do
      assert {:ok, result} = Speech.synthesize("你好，世界。", adapter: Fake)

      assert result.audio == "FAKE_MP3:你好，世界。"
      assert result.audio_duration_ms == 650
      assert result.text == "你好，世界。"
      assert result.voice == "fake-voice"

      assert Enum.map(
               result.words,
               &{&1.text, &1.char_start, &1.char_end, &1.start_ms, &1.end_ms}
             ) == [
               {"你", 0, 1, 50, 150},
               {"好", 1, 2, 150, 250},
               {"世", 3, 4, 250, 350},
               {"界", 4, 5, 350, 450}
             ]

      # Timings integrate with Timing.map_tokens.
      tokens = [
        %{position: 0, surface: "你好", char_start: 0, char_end: 2},
        %{position: 1, surface: "世界", char_start: 3, char_end: 5}
      ]

      mapped = Timing.map_tokens(tokens, result.words, result.audio_duration_ms)
      assert [%{start_ms: 50, end_ms: 250}, %{start_ms: 250, end_ms: 450}] = mapped
    end

    test "supports scripted failures and records calls" do
      Fake.set(
        speech: [
          {:error, :azure_down},
          %{audio: "abc", audio_duration_ms: 1000, words: [], text: "hi"}
        ]
      )

      assert {:error, :azure_down} = Speech.synthesize("你好", adapter: Fake)

      assert {:ok, %{audio: "abc", audio_duration_ms: 1000}} =
               Speech.synthesize("你好", adapter: Fake)

      assert {:error, :fake_exhausted} = Speech.synthesize("你好", adapter: Fake)
      assert length(Fake.calls()) == 3
      assert hd(Fake.calls()).text == "你好"
    end

    test "default_result/1 is deterministic without any Agent state" do
      assert {:ok, result} = Fake.default_result("好")
      assert result.audio_duration_ms == 500
      assert result.audio == "FAKE_MP3:好"
      assert [%{text: "好", char_start: 0, char_end: 1}] = result.words
    end
  end

  describe "Speech.Azure adapter (stubbed local python script, no network)" do
    setup do
      tmp_dir =
        Path.join(System.tmp_dir!(), "speech_azure_test_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)

      # Stub script mimics scripts/azure_tts_timing.py: writes timing JSON and
      # an MP3 file from --text/--out/--audio args.
      script = Path.join(tmp_dir, "stub_tts.py")

      File.write!(script, """
      import json, sys
      args = sys.argv[1:]
      def get(flag):
          return args[args.index(flag) + 1] if flag in args else None
      text = get("--text")
      out = get("--out")
      audio = get("--audio")
      voice = get("--voice")
      words = []
      idx = 0
      for ch in text:
          if '\\u4e00' <= ch <= '\\u9fff':
              words.append({
                  "text": ch,
                  "offset_ms": 100 * idx + 25,
                  "duration_ms": 100,
                  "text_offset": idx,
                  "text_length": 1,
              })
              idx += 1
      dur = 100 * idx + 250
      with open(out, "w", encoding="utf-8") as f:
          json.dump({
              "schema_version": 1,
              "provider": "azure",
              "voice": voice,
              "audio_format": "audio-24khz-48kbitrate-mono-mp3",
              "text": text,
              "audio_file": "speech.mp3",
              "audio_duration_ms": dur,
              "words": words,
          }, f, ensure_ascii=False)
      with open(audio, "wb") as f:
          f.write(b"ID3-STUB-MP3:" + text.encode("utf-8"))
      """)

      on_exit(fn -> File.rm_rf(tmp_dir) end)
      %{script: script}
    end

    test "invokes the script, parses timings, normalizes ms and returns audio binary", %{
      script: script
    } do
      assert {:ok, result} =
               Azure.synthesize("你好，世界。",
                 script: script,
                 check_env: false,
                 voice: "zh-CN-XiaoxiaoNeural"
               )

      assert result.audio == "ID3-STUB-MP3:你好，世界。"
      assert result.audio_duration_ms == 650
      assert result.voice == "zh-CN-XiaoxiaoNeural"
      assert result.text == "你好，世界。"

      assert Enum.map(
               result.words,
               &{&1.text, &1.char_start, &1.char_end, &1.start_ms, &1.end_ms}
             ) == [
               {"你", 0, 1, 25, 125},
               {"好", 1, 2, 125, 225},
               {"世", 3, 4, 225, 325},
               {"界", 4, 5, 325, 425}
             ]
    end

    test "returns a clear error when the script exits non-zero", %{script: script} do
      failing = script <> ".fail.py"

      File.write!(
        failing,
        "import sys\nprint('error: missing environment variable(s): AZURE_SPEECH_KEY', file=sys.stderr)\nsys.exit(2)\n"
      )

      assert {:error, {:tts_failed, 2, output}} =
               Azure.synthesize("你好", script: failing, check_env: false)

      assert output =~ "AZURE_SPEECH_KEY"
    end

    test "returns clear errors for missing script and missing credentials", %{script: script} do
      assert {:error, {:tts_script_not_found, _}} =
               Azure.synthesize("你好", script: "/nonexistent/tts.py", check_env: false)

      # With check_env true and env variables unset, fail before running.
      old_key = System.get_env("AZURE_SPEECH_KEY")
      old_region = System.get_env("AZURE_SPEECH_REGION")
      System.delete_env("AZURE_SPEECH_KEY")
      System.delete_env("AZURE_SPEECH_REGION")

      on_exit(fn ->
        if old_key, do: System.put_env("AZURE_SPEECH_KEY", old_key)
        if old_region, do: System.put_env("AZURE_SPEECH_REGION", old_region)
      end)

      assert {:error, {:missing_azure_credentials, missing}} =
               Azure.synthesize("你好", script: script)

      assert missing == ["AZURE_SPEECH_KEY", "AZURE_SPEECH_REGION"]
    end

    test "returns :timeout when the script exceeds the timeout", %{script: script} do
      slow = script <> ".slow.py"
      File.write!(slow, "import time\ntime.sleep(2)\n")

      assert {:error, :timeout} =
               Azure.synthesize("你好", script: slow, check_env: false, timeout: 100)
    end

    test "returns clear errors for invalid timing JSON" do
      tmp_dir =
        Path.join(System.tmp_dir!(), "speech_azure_bad_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf(tmp_dir) end)
      script = Path.join(tmp_dir, "bad.py")

      File.write!(
        script,
        "import sys, json\nout=sys.argv[sys.argv.index('--out')+1]\nopen(out,'w').write('not json')\n"
      )

      assert {:error, :invalid_timing_json} =
               Azure.synthesize("你好", script: script, check_env: false)
    end
  end

  describe "azure_tts_timing.py language derivation" do
    test "derives SDK language and SSML xml:lang from the voice prefix" do
      script = Speech.script_path([])

      python = """
      import importlib.util, sys

      spec = importlib.util.spec_from_file_location("tts", sys.argv[1])
      mod = importlib.util.module_from_spec(spec)
      spec.loader.exec_module(mod)

      assert mod._voice_language("en-US-AriaNeural") == "en-US"
      assert mod._voice_language("zh-CN-XiaoxiaoNeural") == "zh-CN"

      ssml_en = mod._build_ssml("Hello.", "en-US-AriaNeural")
      assert 'xml:lang="en-US"' in ssml_en
      assert '<voice name="en-US-AriaNeural">Hello.</voice>' in ssml_en

      ssml_zh = mod._build_ssml("你好。", "zh-CN-XiaoxiaoNeural")
      assert 'xml:lang="zh-CN"' in ssml_zh

      captured = {}

      class FakeSpeechConfig:
          def __init__(self, subscription=None, region=None):
              self.speech_synthesis_language = None
              self.speech_synthesis_voice_name = None
              captured["config"] = self

          def set_speech_synthesis_output_format(self, fmt):
              self.output_format = fmt

      class FakeResult:
          reason = "completed"
          audio_data = b"ID3-FAKE"
          audio_duration = None

      class FakeFuture:
          def get(self):
              return FakeResult()

      class FakeBoundary:
          def connect(self, callback):
              pass

      class FakeSynthesizer:
          def __init__(self, speech_config=None, audio_config=None):
              self.speech_config = speech_config
              self.synthesis_word_boundary = FakeBoundary()

          def speak_text_async(self, text):
              captured["text"] = text
              return FakeFuture()

      class FakeFormat:
          class _Member:
              name = "Audio24Khz48KBitRateMonoMp3"

      FakeFormat.Audio24Khz48KBitRateMonoMp3 = FakeFormat._Member()

      class FakeFormatEnum:
          __members__ = {"Audio24Khz48KBitRateMonoMp3": FakeFormat.Audio24Khz48KBitRateMonoMp3}

      class FakeResultReason:
          SynthesizingAudioCompleted = "completed"
          Canceled = "canceled"

      class FakeSdk:
          SpeechConfig = FakeSpeechConfig
          SpeechSynthesizer = FakeSynthesizer
          SpeechSynthesisOutputFormat = FakeFormatEnum
          ResultReason = FakeResultReason

      audio, boundaries, duration = mod._synthesize_with_sdk(
          FakeSdk,
          "Hello.",
          voice="en-US-AriaNeural",
          audio_format="audio-24khz-48kbitrate-mono-mp3",
          key="unused",
          region="unused",
      )

      assert captured["config"].speech_synthesis_language == "en-US"
      assert captured["config"].speech_synthesis_voice_name == "en-US-AriaNeural"
      assert audio == b"ID3-FAKE"

      audio_zh, _, _ = mod._synthesize_with_sdk(
          FakeSdk,
          "你好。",
          voice="zh-CN-XiaoxiaoNeural",
          audio_format="audio-24khz-48kbitrate-mono-mp3",
          key="unused",
          region="unused",
      )
      assert captured["config"].speech_synthesis_language == "zh-CN"
      print("OK")
      """

      {output, status} =
        System.cmd("python3", ["-B", "-c", python, script], stderr_to_stdout: true)

      assert status == 0, output
      assert output =~ "OK"
    end
  end

  defp with_env(values, fun) do
    old = Map.new(values, fn {key, _} -> {key, System.get_env(key)} end)

    try do
      Enum.each(values, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)

      fun.()
    after
      Enum.each(old, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end
  end
end
