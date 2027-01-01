defmodule LanguageApp.ReleaseTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{SeedManifest, WordAudio}
  alias LanguageApp.Library
  alias LanguageApp.Library.Story
  alias LanguageApp.MobileAPI.SeedReadiness
  alias LanguageApp.Release
  alias LanguageApp.Vocabulary.{CedictEntry, DictionaryEntry}

  defp temp_dir do
    dir =
      Path.join(
        System.tmp_dir!(),
        "release_test_#{System.unique_integer([:positive, :monotonic])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  defp story_record(attrs \\ %{}) do
    base = %{
      "slug" => "release-sync-1",
      "hsk_level" => 1,
      "title_zh" => "发布同步一",
      "title_en" => "Release Sync One",
      "description" => "A release sync test story.",
      "cover_image_url" => "seed/covers/release-sync-1.svg",
      "status" => "published",
      "source" => "seed",
      "verification_status" => "passed",
      "verification_notes" => "AI verifier passed (score 92).",
      "verified_at" => "2026-12-17T00:00:00Z",
      "published_at" => "2026-12-17T00:00:01Z",
      "chapters" => [
        %{
          "position" => 0,
          "title_zh" => "第一章",
          "title_en" => "Chapter One",
          "audio_url" => "seed/audio/release-sync-1/chapter-1.mp3",
          "audio_duration_ms" => 800,
          "sentences" => [
            %{
              "position" => 0,
              "zh_text" => "今天。",
              "pinyin" => "Jīntiān.",
              "en_text" => "Today.",
              "audio_url" => "seed/audio/release-sync-1/chapter-1/sentence-1.mp3",
              "audio_start_ms" => 0,
              "audio_end_ms" => 800,
              "tokens" => [
                %{
                  "position" => 0,
                  "surface" => "今天",
                  "pinyin" => "jīntiān",
                  "hsk_level" => 1,
                  "char_start" => 0,
                  "char_end" => 2,
                  "start_ms" => 30,
                  "end_ms" => 700,
                  "dictionary_simplified" => "今天",
                  "dictionary_pinyin" => "jīntiān"
                }
              ]
            }
          ]
        }
      ]
    }

    Map.merge(base, attrs)
  end

  defp save_manifest!(dir, name, stories) do
    path = Path.join(dir, name)
    SeedManifest.save!(SeedManifest.empty(%{"stories" => stories}), path)
    path
  end

  test "Russian sync links custom-root clips using the ru/seed prefix", %{} do
    dir = temp_dir()
    manifest_path = save_manifest!(dir, "ru-empty.json", [])
    ru_root = Path.join(dir, "ru-root")

    entry =
      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "мама",
        pinyin: "ма́ма",
        definitions: ["mother"],
        hsk_level: 1
      })

    clip_key = WordAudio.key("мама", "ма́ма", "ru/seed")
    clip_path = Path.join(ru_root, String.replace_prefix(clip_key, "ru/seed/", ""))
    File.mkdir_p!(Path.dirname(clip_path))
    File.write!(clip_path, "mp3")

    synced =
      Release.sync(
        language: "ru",
        manifest_path: manifest_path,
        dictionary_path: "/nonexistent/ru.json",
        seed_audio_root: ru_root
      )

    assert synced.word_audio_linked >= 1
    assert Repo.get_by!(DictionaryEntry, id: entry.id).audio_url == clip_key
  end

  test "Spanish sync links custom-root clips using the es/seed prefix", %{} do
    dir = temp_dir()
    manifest_path = save_manifest!(dir, "es-empty.json", [])
    es_root = Path.join(dir, "es-root")

    entry =
      dictionary_entry_fixture(%{
        language_code: "es",
        simplified: "hola",
        pinyin: "hola",
        definitions: ["hello"],
        hsk_level: 1
      })

    clip_key = WordAudio.key("hola", "hola", "es/seed")
    clip_path = Path.join(es_root, String.replace_prefix(clip_key, "es/seed/", ""))
    File.mkdir_p!(Path.dirname(clip_path))
    File.write!(clip_path, "mp3")

    synced =
      Release.sync(
        language: "es",
        manifest_path: manifest_path,
        dictionary_path: "/nonexistent/es.json",
        seed_audio_root: es_root
      )

    assert synced.language == "es"
    assert synced.word_audio_linked >= 1
    assert Repo.get_by!(DictionaryEntry, id: entry.id).audio_url == clip_key
  end

  test "Spanish sync imports Spanish dictionary and restores Spanish manifest", %{} do
    dir = temp_dir()

    dictionary_path = Path.join(dir, "es_words.json")

    File.write!(
      dictionary_path,
      Jason.encode!([
        %{
          "simplified" => "hola",
          "traditional" => nil,
          "pinyin" => "hola",
          "definitions" => ["hello"],
          "hsk_level" => 1,
          "pos" => "interjection",
          "frequency_rank" => 1,
          "forms" => ["hola"]
        }
      ])
    )

    story =
      story_record(%{
        "slug" => "es-release-sync-1",
        "language" => "es",
        "title_zh" => "Hola",
        "title_en" => "Hello",
        "cover_image_url" => "es/seed/covers/es-release-sync-1.svg",
        "chapters" => [
          %{
            "position" => 0,
            "title_zh" => "Capítulo uno",
            "title_en" => "Chapter One",
            "audio_url" => "es/seed/audio/es-release-sync-1/chapter-1.mp3",
            "audio_duration_ms" => 800,
            "sentences" => [
              %{
                "position" => 0,
                "zh_text" => "Hola.",
                "pinyin" => "Hola.",
                "en_text" => "Hello.",
                "audio_url" => "es/seed/audio/es-release-sync-1/chapter-1/sentence-1.mp3",
                "audio_start_ms" => 0,
                "audio_end_ms" => 800,
                "tokens" => [
                  %{
                    "position" => 0,
                    "surface" => "Hola",
                    "pinyin" => "hola",
                    "hsk_level" => 1,
                    "char_start" => 0,
                    "char_end" => 4,
                    "start_ms" => 30,
                    "end_ms" => 700,
                    "dictionary_simplified" => "hola",
                    "dictionary_pinyin" => "hola"
                  }
                ]
              }
            ]
          }
        ]
      })

    manifest_path = save_manifest!(dir, "es-stories.json", [story])

    synced =
      Release.sync(
        language: "es",
        manifest_path: manifest_path,
        dictionary_path: dictionary_path,
        auto_import_cedict: false,
        link_word_audio: false
      )

    assert %{
             dictionary_imported: 1,
             stories: 1,
             chapters: 1,
             sentences: 1,
             tokens: 1,
             language: "es"
           } = synced

    restored = Repo.get_by!(LanguageApp.Library.Story, title_zh: "Hola")
    assert restored.language_code == "es"
    assert restored.cover_image_url == "es/seed/covers/es-release-sync-1.svg"
  end

  test "French sync links custom-root clips using the fr/seed prefix", %{} do
    dir = temp_dir()
    manifest_path = save_manifest!(dir, "fr-empty.json", [])
    fr_root = Path.join(dir, "fr-root")

    entry =
      dictionary_entry_fixture(%{
        language_code: "fr",
        simplified: "bonjour",
        pinyin: "bonjour",
        definitions: ["hello"],
        hsk_level: 1
      })

    clip_key = WordAudio.key("bonjour", "bonjour", "fr/seed")
    clip_path = Path.join(fr_root, String.replace_prefix(clip_key, "fr/seed/", ""))
    File.mkdir_p!(Path.dirname(clip_path))
    File.write!(clip_path, "mp3")

    synced =
      Release.sync(
        language: "fr",
        manifest_path: manifest_path,
        dictionary_path: "/nonexistent/fr.json",
        seed_audio_root: fr_root
      )

    assert synced.language == "fr"
    assert synced.word_audio_linked >= 1
    assert Repo.get_by!(DictionaryEntry, id: entry.id).audio_url == clip_key
  end

  test "French sync imports French dictionary and restores French manifest", %{} do
    dir = temp_dir()

    dictionary_path = Path.join(dir, "fr_words.json")

    File.write!(
      dictionary_path,
      Jason.encode!([
        %{
          "simplified" => "bonjour",
          "traditional" => nil,
          "pinyin" => "bonjour",
          "definitions" => ["hello", "good morning"],
          "hsk_level" => 1,
          "pos" => "interjection",
          "frequency_rank" => 1,
          "forms" => ["bonjour"]
        }
      ])
    )

    story =
      story_record(%{
        "slug" => "fr-release-sync-1",
        "language" => "fr",
        "title_zh" => "Bonjour",
        "title_en" => "Hello",
        "cover_image_url" => "fr/seed/covers/fr-release-sync-1.svg",
        "chapters" => [
          %{
            "position" => 0,
            "title_zh" => "Chapitre un",
            "title_en" => "Chapter One",
            "audio_url" => "fr/seed/audio/fr-release-sync-1/chapter-1.mp3",
            "audio_duration_ms" => 800,
            "sentences" => [
              %{
                "position" => 0,
                "zh_text" => "Bonjour.",
                "pinyin" => "Bonjour.",
                "en_text" => "Hello.",
                "audio_url" => "fr/seed/audio/fr-release-sync-1/chapter-1/sentence-1.mp3",
                "audio_start_ms" => 0,
                "audio_end_ms" => 800,
                "tokens" => [
                  %{
                    "position" => 0,
                    "surface" => "Bonjour",
                    "pinyin" => "bonjour",
                    "hsk_level" => 1,
                    "char_start" => 0,
                    "char_end" => 7,
                    "start_ms" => 30,
                    "end_ms" => 700,
                    "dictionary_simplified" => "bonjour",
                    "dictionary_pinyin" => "bonjour"
                  }
                ]
              }
            ]
          }
        ]
      })

    manifest_path = save_manifest!(dir, "fr-stories.json", [story])

    synced =
      Release.sync(
        language: "fr",
        manifest_path: manifest_path,
        dictionary_path: dictionary_path,
        auto_import_cedict: false,
        link_word_audio: false
      )

    assert %{
             dictionary_imported: 1,
             stories: 1,
             chapters: 1,
             sentences: 1,
             tokens: 1,
             language: "fr"
           } = synced

    restored = Repo.get_by!(LanguageApp.Library.Story, title_zh: "Bonjour")
    assert restored.language_code == "fr"
    assert restored.cover_image_url == "fr/seed/covers/fr-release-sync-1.svg"
  end

  test "skips word audio linking during Release.sync on R2 until seed asset sync succeeds" do
    dir = temp_dir()
    manifest_path = save_manifest!(dir, "empty.json", [])
    seed_audio_root = Path.join(dir, "seed-assets")

    entry =
      dictionary_entry_fixture(%{
        simplified: "百",
        pinyin: "bǎi",
        definitions: ["hundred"],
        hsk_level: 1
      })

    clip_key = WordAudio.key("百", "bǎi", "seed")
    clip_path = Path.join(seed_audio_root, String.replace_prefix(clip_key, "seed/", ""))
    File.mkdir_p!(Path.dirname(clip_path))
    File.write!(clip_path, "mp3")

    old_storage = Application.get_env(:language_app, LanguageApp.Storage)
    SeedReadiness.reset()

    on_exit(fn ->
      restore_env(LanguageApp.Storage, old_storage)
      SeedReadiness.reset()
    end)

    Application.put_env(
      :language_app,
      LanguageApp.Storage,
      Keyword.put(old_storage || [], :adapter, LanguageApp.Storage.R2)
    )

    synced =
      Release.sync(
        manifest_path: manifest_path,
        dictionary_path: "/nonexistent/hsk.json",
        # Avoid importing the real 125k-row CC-CEDICT dataset in this test.
        auto_import_cedict: false,
        seed_audio_root: seed_audio_root
      )

    assert synced.word_audio_linked == 0
    assert Repo.get_by!(DictionaryEntry, id: entry.id).audio_url == nil
    refute SeedReadiness.ready?()

    # A failed asset sync must not publish references to missing objects.
    assert_raise RuntimeError, fn ->
      Release.sync_seed_assets(
        seed_audio_root: seed_audio_root,
        head_fun: fn _key -> :missing end,
        put_fun: fn _key, _body, _content_type -> {:error, :upload_failed} end,
        manifest_get_fun: fn -> :missing end,
        manifest_put_fun: fn _binary -> :ok end
      )
    end

    assert Repo.get_by!(DictionaryEntry, id: entry.id).audio_url == nil
    refute SeedReadiness.ready?()

    # Once upload succeeds, the standalone reference is safe to link and the
    # remote media manifest may advertise packaged keys.
    Release.sync_seed_assets(
      seed_audio_root: seed_audio_root,
      head_fun: fn _key -> :missing end,
      put_fun: fn key, _body, _content_type -> {:ok, key} end,
      manifest_get_fun: fn -> :missing end,
      manifest_put_fun: fn _binary -> :ok end
    )

    assert SeedReadiness.ready?()
    assert Repo.get_by!(DictionaryEntry, id: entry.id).audio_url == clip_key
  end

  test "sync_seed_assets_safely retries with backoff and marks readiness only after success" do
    dir = temp_dir()
    manifest_root = Path.join(dir, "manifest")
    File.mkdir_p!(manifest_root)

    old_storage = Application.get_env(:language_app, LanguageApp.Storage)
    old_manifest_root = Application.get_env(:language_app, :mobile_media_manifest_root)

    Application.put_env(
      :language_app,
      LanguageApp.Storage,
      Keyword.put(old_storage || [], :adapter, LanguageApp.StorageStub)
    )

    Application.put_env(:language_app, :mobile_media_manifest_root, manifest_root)
    SeedReadiness.reset()

    on_exit(fn ->
      restore_env(LanguageApp.Storage, old_storage)

      case old_manifest_root do
        nil -> Application.delete_env(:language_app, :mobile_media_manifest_root)
        value -> Application.put_env(:language_app, :mobile_media_manifest_root, value)
      end

      SeedReadiness.reset()
    end)

    Process.put(:release_sync_attempts, 0)

    sync_fun = fn ->
      attempt = Process.get(:release_sync_attempts, 0) + 1
      Process.put(:release_sync_attempts, attempt)
      refute SeedReadiness.ready?()

      if attempt < 3 do
        raise "transient upload failure #{attempt}"
      else
        %{uploaded: 1, skipped: 0}
      end
    end

    summary =
      Release.sync_seed_assets_safely(
        max_attempts: 3,
        initial_backoff_ms: 100,
        max_backoff_ms: 1_000,
        sleep_fun: fn ms -> send(self(), {:slept, ms}) end,
        sync_fun: sync_fun
      )

    assert summary == %{uploaded: 1, skipped: 0}
    assert_receive {:slept, 100}
    assert_receive {:slept, 200}
    assert Process.get(:release_sync_attempts) == 3
    assert SeedReadiness.ready?()

    # Exhausting max_attempts returns the error and leaves readiness false.
    SeedReadiness.reset()

    assert {:error, message} =
             Release.sync_seed_assets_safely(
               max_attempts: 1,
               initial_backoff_ms: 0,
               sleep_fun: fn _ms -> :ok end,
               sync_fun: fn -> raise "permanent failure" end
             )

    assert message =~ "permanent failure"
    refute SeedReadiness.ready?()
  end

  test "sync/1 imports HSK when empty, restores only missing stories, and is idempotent" do
    dir = temp_dir()

    dictionary_path = Path.join(dir, "hsk.json")

    File.write!(
      dictionary_path,
      Jason.encode!([
        %{
          "source_id" => "L1-0001",
          "simplified" => "今天",
          "traditional" => "今天",
          "pinyin" => "jīntiān",
          "definitions" => ["today"],
          "hsk_level" => 1,
          "pos" => "T",
          "frequency_rank" => 1
        }
      ])
    )

    first_path = save_manifest!(dir, "stories-1.json", [story_record()])

    seed_audio_root = Path.join(dir, "seed-assets")
    clip_key = WordAudio.key("今天", "jīntiān", "seed")
    clip_path = Path.join(seed_audio_root, String.replace_prefix(clip_key, "seed/", ""))
    File.mkdir_p!(Path.dirname(clip_path))
    File.write!(clip_path, "mp3")

    first =
      Release.sync(
        manifest_path: first_path,
        dictionary_path: dictionary_path,
        auto_import_cedict: false,
        seed_audio_root: seed_audio_root
      )

    assert %{
             dictionary_imported: 1,
             stories: 1,
             chapters: 1,
             sentences: 1,
             tokens: 1,
             skipped: 0,
             existing: 0,
             word_audio_linked: 1
           } = first

    assert Repo.get_by!(DictionaryEntry, simplified: "今天", pinyin: "jīntiān").audio_url ==
             clip_key

    first_story = Repo.get_by!(Story, title_zh: "发布同步一")
    assert first_story.status == "published"
    assert first_story.source == "seed"

    second_record =
      story_record(%{
        "slug" => "release-sync-2",
        "title_zh" => "发布同步二",
        "title_en" => "Release Sync Two",
        "cover_image_url" => "seed/covers/release-sync-2.svg"
      })

    second_path = save_manifest!(dir, "stories-2.json", [story_record(), second_record])

    # Dictionary is no longer empty, so the dictionary path is not read.
    second =
      Release.sync(
        manifest_path: second_path,
        dictionary_path: "/nonexistent/hsk.json",
        auto_import_cedict: false,
        seed_audio_root: seed_audio_root
      )

    assert %{
             dictionary_imported: 0,
             stories: 1,
             chapters: 1,
             sentences: 1,
             tokens: 1,
             skipped: 1,
             existing: 1
           } = second

    assert Repo.get_by!(Story, title_zh: "发布同步一").id == first_story.id
    assert Repo.get_by!(Story, title_zh: "发布同步二").id != first_story.id
    assert Repo.aggregate(Story, :count) == 2

    third =
      Release.sync(
        manifest_path: second_path,
        dictionary_path: "/nonexistent/hsk.json",
        auto_import_cedict: false,
        seed_audio_root: seed_audio_root
      )

    assert %{
             dictionary_imported: 0,
             stories: 0,
             chapters: 0,
             sentences: 0,
             tokens: 0,
             skipped: 2,
             existing: 2
           } = third

    assert Repo.aggregate(Story, :count) == 2

    assert %{chapters: 1} = %{
             chapters: length(Library.get_story_with_content(first_story.id).chapters)
           }
  end

  test "sync/1 imports full CC-CEDICT only when cedict_entries is empty" do
    dir = temp_dir()
    manifest_path = save_manifest!(dir, "empty.json", [])
    cedict_path = Path.join(dir, "cedict.u8")
    File.write!(cedict_path, "同學 同学 [tong2 xue2] /classmate/\n")

    first =
      Release.sync(
        manifest_path: manifest_path,
        auto_import_hsk: false,
        cedict_path: cedict_path
      )

    assert first.cedict_imported == 1
    assert Repo.aggregate(CedictEntry, :count) == 1

    second =
      Release.sync(
        manifest_path: manifest_path,
        auto_import_hsk: false,
        cedict_path: "/nonexistent/cedict.gz"
      )

    assert second.cedict_imported == 0
    assert Repo.aggregate(CedictEntry, :count) == 1
  end

  defp restore_env(module, nil), do: Application.delete_env(:language_app, module)
  defp restore_env(module, value), do: Application.put_env(:language_app, module, value)
end
