defmodule LanguageApp.Content.WordAudioTest do
  use LanguageApp.DataCase, async: false

  import Ecto.Query

  alias LanguageApp.Vocabulary
  alias LanguageApp.Content.{Speech, WordAudio}
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake
  alias LanguageApp.Content.Workers.GenerateWordAudioWorker
  alias LanguageApp.Storage.Local

  setup do
    start_supervised!(SpeechFake)
    SpeechFake.reset()

    old_speech = Application.get_env(:language_app, Speech)
    Application.put_env(:language_app, Speech, adapter: SpeechFake)

    on_exit(fn ->
      if is_nil(old_speech) do
        Application.delete_env(:language_app, Speech)
      else
        Application.put_env(:language_app, Speech, old_speech)
      end
    end)

    prefix = "test-word-audio-#{System.unique_integer([:positive])}"
    on_exit(fn -> File.rm_rf(Path.join(Local.root(), prefix)) end)

    %{prefix: prefix}
  end

  describe "key/3" do
    test "is deterministic and distinguishes words and pinyin" do
      key = WordAudio.key("苹果", "píng guǒ", "seed")
      assert key == WordAudio.key("苹果", "píng guǒ", "seed")
      assert key =~ "seed/audio/words/"
      assert key =~ ".mp3"
      assert WordAudio.key("苹果", "píng guǒ") =~ "audio/words/"
      refute WordAudio.key("苹果", "píng guǒ") == WordAudio.key("苹果", "píng guo")
      refute WordAudio.key("苹果", "píng guǒ") == WordAudio.key("书", "shū")
    end
  end

  describe "ensure_entry_audio/2" do
    test "synthesizes, stores, links the entry, and skips existing audio", %{prefix: prefix} do
      entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})

      assert {:ok, updated} =
               WordAudio.ensure_entry_audio(entry, key_prefix: prefix)

      expected_key = WordAudio.key("苹果", "píng guǒ", prefix)
      assert updated.audio_url == expected_key
      assert File.exists?(Path.join(Local.root(), expected_key))
      assert [%{text: "苹果"}] = SpeechFake.calls()

      assert {:ok, again} = WordAudio.ensure_entry_audio(updated, key_prefix: prefix)
      assert again.audio_url == expected_key
      assert length(SpeechFake.calls()) == 1
    end

    test "always synthesizes word audio with the default female voice", %{prefix: prefix} do
      entry = dictionary_entry_fixture(%{simplified: "老师", pinyin: "lǎoshī"})

      old_voice = System.get_env("AZURE_SPEECH_VOICE")
      System.put_env("AZURE_SPEECH_VOICE", "zh-CN-YunxiNeural")

      on_exit(fn ->
        if is_nil(old_voice) do
          System.delete_env("AZURE_SPEECH_VOICE")
        else
          System.put_env("AZURE_SPEECH_VOICE", old_voice)
        end
      end)

      assert {:ok, _updated} =
               WordAudio.ensure_entry_audio(entry,
                 key_prefix: prefix,
                 voice: "zh-CN-YunxiNeural",
                 speech_opts: [voice: "zh-CN-XiaoyiNeural", main_voice: "zh-CN-YunyangNeural"]
               )

      assert [%{text: "老师", opts: opts}] = SpeechFake.calls()
      assert opts[:voice] == Speech.default_voice()
      assert opts[:voice] == "zh-CN-XiaoxiaoNeural"
      refute Keyword.has_key?(opts, :main_voice)
    end

    test "returns a structured error when speech fails", %{prefix: prefix} do
      entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      SpeechFake.set(speech: fn _text, _opts -> {:error, :rate_limited} end)

      assert {:error, {:word_audio_failed, "苹果", {:speech_failed, "苹果", :rate_limited}}} =
               WordAudio.ensure_entries_for_record(
                 %{
                   "chapters" => [
                     %{
                       "sentences" => [
                         %{
                           "tokens" => [
                             %{
                               "dictionary_simplified" => entry.simplified,
                               "dictionary_pinyin" => entry.pinyin
                             }
                           ]
                         }
                       ]
                     }
                   ]
                 },
                 key_prefix: prefix
               )
    end
  end

  describe "link_seed_audio!/1" do
    test "links entries with existing seed clips without overwriting existing audio" do
      root = Path.join(System.tmp_dir!(), "seed-audio-test-#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf(root) end)

      linked_entry = dictionary_entry_fixture(%{simplified: "百", pinyin: "bǎi"})
      missing_entry = dictionary_entry_fixture(%{simplified: "摆", pinyin: "bǎi"})

      existing_entry =
        dictionary_entry_fixture(%{
          simplified: "白",
          pinyin: "bái",
          audio_url: "seed/audio/words/custom.mp3"
        })

      key = WordAudio.key("百", "bǎi", "seed")
      path = Path.join(root, String.replace_prefix(key, "seed/", ""))
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "mp3")

      assert WordAudio.link_seed_audio!(root: root) == 1

      assert Vocabulary.get_dictionary_entry(linked_entry.id).audio_url == key
      assert Vocabulary.get_dictionary_entry(missing_entry.id).audio_url == nil

      assert Vocabulary.get_dictionary_entry(existing_entry.id).audio_url ==
               "seed/audio/words/custom.mp3"

      assert WordAudio.link_seed_audio!(root: root) == 0
    end
  end

  describe "language scoping for seed word audio" do
    test "link_seed_audio!/1 only links entries for the requested language" do
      root = Path.join(System.tmp_dir!(), "seed-audio-lang-#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf(root) end)

      zh_entry =
        dictionary_entry_fixture(%{language_code: "zh", simplified: "hola", pinyin: "hola"})

      es_entry =
        dictionary_entry_fixture(%{language_code: "es", simplified: "hola", pinyin: "hola"})

      es_key = WordAudio.key("hola", "hola", "es/seed")
      es_path = Path.join(root, String.replace_prefix(es_key, "es/seed/", ""))
      File.mkdir_p!(Path.dirname(es_path))
      File.write!(es_path, "mp3")

      assert WordAudio.link_seed_audio!(root: root, prefix: "es/seed", language: "es") == 1
      assert Vocabulary.get_dictionary_entry(es_entry.id).audio_url == es_key
      assert Vocabulary.get_dictionary_entry(zh_entry.id).audio_url == nil

      zh_key = WordAudio.key("hola", "hola", "seed")
      zh_path = Path.join(root, String.replace_prefix(zh_key, "seed/", ""))
      File.mkdir_p!(Path.dirname(zh_path))
      File.write!(zh_path, "mp3")

      assert WordAudio.link_seed_audio!(root: root, prefix: "seed", language: "zh") == 1
      assert Vocabulary.get_dictionary_entry(zh_entry.id).audio_url == zh_key
    end

    test "find_entry/3 and put_audio_url/4 normalize language aliases and reject unknown codes" do
      zh_entry =
        dictionary_entry_fixture(%{language_code: "zh", simplified: "chat", pinyin: "chat"})

      fr_entry =
        dictionary_entry_fixture(%{language_code: "fr", simplified: "chat", pinyin: "chat"})

      assert WordAudio.find_entry("chat", "chat", "fr").id == fr_entry.id
      assert WordAudio.find_entry("chat", "chat", :fr).id == fr_entry.id
      assert WordAudio.find_entry("chat", "chat", "fr-FR").id == fr_entry.id
      assert WordAudio.find_entry("chat", "chat", "chinese").id == zh_entry.id

      assert_raise ArgumentError, fn ->
        WordAudio.find_entry("chat", "chat", "xx")
      end

      assert WordAudio.put_audio_url(
               "chat",
               "chat",
               "fr/seed/audio/words/chat.mp3",
               "fr"
             ) == :ok

      assert Vocabulary.get_dictionary_entry(fr_entry.id).audio_url ==
               "fr/seed/audio/words/chat.mp3"

      assert Vocabulary.get_dictionary_entry(zh_entry.id).audio_url == nil

      legacy =
        dictionary_entry_fixture(%{
          language_code: "zh",
          simplified: "legacy-only",
          pinyin: "legacy-only"
        })

      assert WordAudio.put_audio_url(
               "legacy-only",
               "legacy-only",
               "audio/words/legacy-only.mp3"
             ) == :ok

      assert Vocabulary.get_dictionary_entry(legacy.id).audio_url ==
               "audio/words/legacy-only.mp3"
    end

    test "synthesize_word/3 isolates non-Chinese runtime keys by language" do
      fr_entry =
        dictionary_entry_fixture(%{
          language_code: "fr",
          simplified: "collision-wort",
          pinyin: "collision-wort"
        })

      es_entry =
        dictionary_entry_fixture(%{
          language_code: "es",
          simplified: "collision-wort",
          pinyin: "collision-wort"
        })

      zh_entry =
        dictionary_entry_fixture(%{
          language_code: "zh",
          simplified: "collision-wort",
          pinyin: "collision-wort"
        })

      cleanup_keys = [
        WordAudio.key("collision-wort", "collision-wort", "fr"),
        WordAudio.key("collision-wort", "collision-wort", "es"),
        WordAudio.key("collision-wort", "collision-wort")
      ]

      on_exit(fn ->
        for key <- cleanup_keys, do: File.rm(Path.join(Local.root(), key))
      end)

      assert {:ok, fr_updated} = WordAudio.ensure_entry_audio(fr_entry)
      assert {:ok, es_updated} = WordAudio.ensure_entry_audio(es_entry)
      assert {:ok, zh_updated} = WordAudio.ensure_entry_audio(zh_entry)

      assert fr_updated.audio_url =~ ~r/^fr\/audio\/words\/[0-9a-f]{24}\.mp3$/
      assert es_updated.audio_url =~ ~r/^es\/audio\/words\/[0-9a-f]{24}\.mp3$/
      assert zh_updated.audio_url =~ ~r/^audio\/words\/[0-9a-f]{24}\.mp3$/

      assert fr_updated.audio_url != es_updated.audio_url
      assert fr_updated.audio_url != zh_updated.audio_url
      assert es_updated.audio_url != zh_updated.audio_url

      voices = Enum.map(SpeechFake.calls(), & &1.opts[:voice])
      assert "fr-FR-DeniseNeural" in voices
      assert "es-ES-ElviraNeural" in voices
      assert "zh-CN-XiaoxiaoNeural" in voices

      assert File.exists?(Path.join(Local.root(), fr_updated.audio_url))
      assert File.exists?(Path.join(Local.root(), es_updated.audio_url))

      assert {:ok, fr_again} =
               WordAudio.ensure_entry_audio(fr_updated, force: true, key_prefix: nil)

      assert fr_again.audio_url == fr_updated.audio_url
      assert length(SpeechFake.calls()) == 4

      assert {:ok, _} =
               WordAudio.ensure_entries_for_record(
                 %{
                   "language" => "fr",
                   "chapters" => [
                     %{
                       "sentences" => [
                         %{
                           "tokens" => [
                             %{
                               "dictionary_simplified" => "collision-wort",
                               "dictionary_pinyin" => "collision-wort"
                             }
                           ]
                         }
                       ]
                     }
                   ]
                 },
                 tts_concurrency: 1
               )
    end
  end

  describe "ensure_entries_for_record/2" do
    test "generates one clip per distinct token word and reuses entries", %{prefix: prefix} do
      apple = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      book = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})

      record = %{
        "chapters" => [
          %{
            "sentences" => [
              %{
                "tokens" => [
                  %{
                    "dictionary_simplified" => apple.simplified,
                    "dictionary_pinyin" => apple.pinyin
                  },
                  %{
                    "dictionary_simplified" => book.simplified,
                    "dictionary_pinyin" => book.pinyin
                  },
                  %{
                    "dictionary_simplified" => apple.simplified,
                    "dictionary_pinyin" => apple.pinyin
                  }
                ]
              }
            ]
          }
        ]
      }

      assert {:ok, word_audio} = WordAudio.ensure_entries_for_record(record, key_prefix: prefix)
      assert length(word_audio) == 2
      assert Enum.all?(word_audio, &(&1["audio_url"] =~ "#{prefix}/audio/words/"))
      assert length(SpeechFake.calls()) == 2

      assert Vocabulary.get_dictionary_entry(apple.id).audio_url ==
               WordAudio.key("苹果", "píng guǒ", prefix)

      assert Vocabulary.get_dictionary_entry(book.id).audio_url ==
               WordAudio.key("书", "shū", prefix)

      # Second run reuses the stored clips without new speech calls.
      assert {:ok, _again} = WordAudio.ensure_entries_for_record(record, key_prefix: prefix)
      assert length(SpeechFake.calls()) == 2
    end
  end

  describe "GenerateWordAudioWorker" do
    test "generates for entries without audio and skips entries that already have it" do
      missing = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})

      existing =
        dictionary_entry_fixture(%{
          simplified: "书",
          pinyin: "shū",
          audio_url: "seed/audio/words/book.mp3"
        })

      assert {:ok, %{dictionary_entry_id: id, skipped: false}} =
               GenerateWordAudioWorker.perform(%Oban.Job{
                 args: %{"dictionary_entry_id" => missing.id}
               })

      assert id == missing.id
      assert Vocabulary.get_dictionary_entry(missing.id).audio_url =~ "audio/words/"
      assert length(SpeechFake.calls()) == 1

      assert {:ok, %{dictionary_entry_id: existing_id, skipped: true}} =
               GenerateWordAudioWorker.perform(%Oban.Job{
                 args: %{"dictionary_entry_id" => existing.id}
               })

      assert existing_id == existing.id
      assert length(SpeechFake.calls()) == 1

      assert {:cancel, message} =
               GenerateWordAudioWorker.perform(%Oban.Job{
                 args: %{"dictionary_entry_id" => 999_999}
               })

      assert message =~ "not found"
    end

    test "regenerates a standalone clip when the referenced object is missing" do
      entry =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          audio_url: "seed/audio/words/missing.mp3"
        })

      old_storage = Application.get_env(:language_app, LanguageApp.Storage)
      old_missing = Application.get_env(:language_app, :storage_stub_missing)

      on_exit(fn ->
        restore_env(LanguageApp.Storage, old_storage)
        restore_env(:storage_stub_missing, old_missing)
      end)

      Application.put_env(:language_app, LanguageApp.Storage, adapter: LanguageApp.StorageStub)

      Application.put_env(:language_app, :storage_stub_missing, ["seed/audio/words/missing.mp3"])

      assert {:ok, %{dictionary_entry_id: id, skipped: false}} =
               GenerateWordAudioWorker.perform(%Oban.Job{
                 args: %{"dictionary_entry_id" => entry.id}
               })

      assert id == entry.id
      updated = Vocabulary.get_dictionary_entry(entry.id)
      refute updated.audio_url == "seed/audio/words/missing.mp3"
      assert updated.audio_url =~ "audio/words/"
      assert length(SpeechFake.calls()) == 1
    end

    test "enqueue/1 inserts a unique job" do
      entry = dictionary_entry_fixture()
      assert :ok = GenerateWordAudioWorker.enqueue(entry.id)
      assert [job] = all_enqueued(worker: GenerateWordAudioWorker)
      assert job.args["dictionary_entry_id"] == entry.id
    end
  end

  describe "pending_entry_ids/1" do
    test "returns pending job entry ids restricted to the requested ids" do
      entry = dictionary_entry_fixture()
      other = dictionary_entry_fixture()

      assert WordAudio.pending_entry_ids([]) == MapSet.new()
      assert WordAudio.pending_entry_ids([entry.id]) == MapSet.new()

      assert :ok = GenerateWordAudioWorker.enqueue(entry.id)

      pending = WordAudio.pending_entry_ids([entry.id, other.id])
      assert pending == MapSet.new([entry.id])
      refute MapSet.member?(pending, other.id)
      assert WordAudio.pending_entry_ids([other.id]) == MapSet.new()
      assert WordAudio.pending_entry_ids([999_999]) == MapSet.new()

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(GenerateWordAudioWorker)),
        set: [state: "executing"]
      )

      assert WordAudio.pending_entry_ids([entry.id]) == MapSet.new([entry.id])

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(GenerateWordAudioWorker)),
        set: [state: "completed"]
      )

      assert WordAudio.pending_entry_ids([entry.id]) == MapSet.new()
    end

    test "filters by id in the database for integer and numeric-string args" do
      entry = dictionary_entry_fixture()
      string_entry = dictionary_entry_fixture()

      assert :ok = GenerateWordAudioWorker.enqueue(entry.id)

      {:ok, _job} =
        Oban.insert(
          GenerateWordAudioWorker.new(%{"dictionary_entry_id" => to_string(string_entry.id)})
        )

      for _ <- 1..60 do
        unrelated = dictionary_entry_fixture()
        assert :ok = GenerateWordAudioWorker.enqueue(unrelated.id)
      end

      assert WordAudio.pending_entry_ids([entry.id]) == MapSet.new([entry.id])
      assert WordAudio.pending_entry_ids([string_entry.id]) == MapSet.new([string_entry.id])

      assert WordAudio.pending_entry_ids([entry.id, string_entry.id]) ==
               MapSet.new([entry.id, string_entry.id])

      assert WordAudio.pending_entry_ids([999_999]) == MapSet.new()

      Repo.update_all(
        from(j in Oban.Job,
          where: j.worker == ^inspect(GenerateWordAudioWorker),
          where: fragment("json_extract(?, '$.dictionary_entry_id') = ?", j.args, ^entry.id)
        ),
        set: [state: "completed"]
      )

      assert WordAudio.pending_entry_ids([entry.id]) == MapSet.new()
      assert WordAudio.pending_entry_ids([string_entry.id]) == MapSet.new([string_entry.id])
    end

    test "excludes malformed job args" do
      entry = dictionary_entry_fixture()
      assert :ok = GenerateWordAudioWorker.enqueue(entry.id)

      {:ok, _job} =
        Oban.insert(GenerateWordAudioWorker.new(%{"dictionary_entry_id" => "not-an-id"}))

      assert WordAudio.pending_entry_ids([entry.id]) == MapSet.new([entry.id])
    end
  end

  defp restore_env(key, nil), do: Application.delete_env(:language_app, key)
  defp restore_env(key, value), do: Application.put_env(:language_app, key, value)
end
