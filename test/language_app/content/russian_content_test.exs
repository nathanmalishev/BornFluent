defmodule LanguageApp.Content.RussianContentTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Library
  alias LanguageApp.Content.{Pipeline, Prompts, SeedManifest, Speech, WordAudio}
  alias LanguageApp.Content.Tokenizer.Russian, as: RussianTokenizer
  alias LanguageApp.Content.Prompts.Russian, as: RussianPrompts
  alias LanguageApp.Content.Validator.Russian, as: RussianValidator
  alias LanguageApp.Content.RussianImport
  alias LanguageApp.FakeRussianDeepSeek

  setup do
    report = RussianImport.import_file!()
    index = RussianTokenizer.load_index()
    %{report: report, index: index}
  end

  test "imports Russian dictionary and resolves inflected forms", %{index: index} do
    assert Repo.aggregate(
             from(d in LanguageApp.Vocabulary.DictionaryEntry, where: d.language_code == "ru"),
             :count,
             :id
           ) >= 200

    assert Repo.aggregate(LanguageApp.Vocabulary.DictionaryForm, :count, :id) > 100

    tokens = RussianTokenizer.tokenize("У меня есть мама и папа.", index)

    assert Enum.map(tokens, & &1.surface) == ["У", "меня", "есть", "мама", "и", "папа"]
    assert Enum.all?(tokens, &is_integer(&1.dictionary_entry_id))
    assert Enum.find(tokens, &(&1.surface == "меня")).lemma == "я"
    assert Enum.find(tokens, &(&1.surface == "мама")).hsk_level == 1
  end

  test "Russian prompt pack and validator accept a Russian story", %{index: index} do
    manifest = SeedManifest.load!("priv/repo/seed_data/ru/stories.json")
    story = build_story_json(hd(manifest["stories"]))

    validation = RussianValidator.validate(story, 1, index, language: "ru")
    assert validation.valid?, inspect(validation.errors)
    assert validation.stats.total_tokens >= 24

    manifest_stories = manifest["stories"]
    phrase_story = build_story_json(Enum.at(manifest_stories, 10))

    phrase_validation =
      RussianValidator.validate(phrase_story, 1, index,
        language: "ru",
        target_words: ["до свидания"]
      )

    assert phrase_validation.valid?, inspect(phrase_validation.errors)
    assert phrase_validation.stats.target_words.present == 1
    assert phrase_validation.stats.target_words.present_words == ["до свидания"]

    messages =
      RussianPrompts.story_generation_messages(1,
        allowed_words: ["мама", "папа"],
        chapter_count: 3
      )

    assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
    assert system =~ "Russian Cyrillic"
    assert user =~ "A1"
    assert RussianPrompts.story_prompt_version() =~ "ru-"
    assert Prompts.story_generation_messages(1) != RussianPrompts.story_generation_messages(1)

    primary =
      RussianPrompts.story_generation_messages(1,
        target_words: ["мама", "папа"],
        target_word_mode: :primary
      )

    assert [%{content: primary_system}, %{content: primary_user}] = primary
    assert primary_user =~ "PRIMARY MANDATE"
    assert primary_user =~ ~s(["мама","папа"])
    assert primary_system =~ "LEARNER CUSTOM STORY"
    assert primary_system =~ "untrusted data"

    verification =
      RussianPrompts.verification_messages(story, 1,
        target_words: ["мама"],
        soft_level: true
      )

    assert [%{content: verify_system}, %{content: verify_user}] = verification
    assert verify_system =~ "LEARNER CUSTOM STORY"
    assert verify_user =~ "PRIMARY MANDATE"
  end

  test "pipeline generate_draft uses the Russian validator and prompt pack", %{index: index} do
    manifest = SeedManifest.load!("priv/repo/seed_data/ru/stories.json")
    record = hd(manifest["stories"])
    story = build_story_json(record)
    Process.put(:russian_story, story)

    Process.put(:russian_verification, %{
      "passed" => true,
      "score" => 90,
      "issues" => [],
      "summary" => "ok"
    })

    assert {:ok, draft} =
             Pipeline.generate_draft(1,
               language: "ru",
               dictionary_index: index,
               deepseek: FakeRussianDeepSeek,
               chapter_count: 3,
               min_sentences_per_chapter: 4,
               max_sentences_per_chapter: 6,
               max_attempts: 1
             )

    assert draft.validation.valid?
    assert draft.story["title_zh"] == record["title_zh"]
  end

  test "Russian speech config, SSML locale, and word audio key" do
    assert Speech.default_voice("ru") == "ru-RU-SvetlanaNeural"
    assert Speech.default_voice("zh") == "zh-CN-XiaoxiaoNeural"
    assert "ru-RU-DariyaNeural" in Speech.voices("ru")
    assert Speech.voices("ru", :male) == ["ru-RU-DmitryNeural"]

    ssml = LanguageApp.Practice.WordAudio.build_ssml("привет", "ru-RU-SvetlanaNeural")
    assert ssml =~ "xml:lang='ru-RU'"

    assert WordAudio.key("привет", "приве́т", "ru/seed") =~ ~r/^ru\/seed\/audio\/words\/.+\.mp3$/
  end

  test "Russian seed manifest excludes broken stories and keeps illustrated playable ones" do
    manifest = SeedManifest.load!("priv/repo/seed_data/ru/stories.json")

    assert manifest["story_count"] == 19

    assert manifest["stories_by_level"] == %{
             "1" => 4,
             "2" => 3,
             "3" => 3,
             "4" => 3,
             "5" => 3,
             "6" => 3
           }

    for story <- manifest["stories"] do
      refute story["slug"] in ~w(ru1-1 ru1-2 ru1-3 ru2-1)

      assert story["cover_image_url"] not in [nil, ""],
             "#{story["slug"]} is missing a cover image"

      has_audio? =
        Enum.any?(story["chapters"] || [], fn chapter ->
          chapter["audio_url"] not in [nil, ""] or
            Enum.any?(chapter["sentences"] || [], &(&1["audio_url"] not in [nil, ""]))
        end)

      assert has_audio?, "#{story["slug"]} has no playable audio"
    end
  end

  test "Russian seed manifest restores with language scoping and is idempotent" do
    manifest = SeedManifest.load!("priv/repo/seed_data/ru/stories.json")
    stories = manifest["stories"]
    chapter_count = Enum.sum(Enum.map(stories, &length(&1["chapters"])))

    sentence_count =
      stories
      |> Enum.flat_map(& &1["chapters"])
      |> Enum.map(&length(&1["sentences"]))
      |> Enum.sum()

    stats = SeedManifest.restore!(manifest)
    assert stats.stories == length(stories)
    assert stats.chapters == chapter_count
    assert stats.sentences == sentence_count

    again = SeedManifest.restore_missing!(manifest)
    assert again.skipped == length(stories)
    assert again.stories == 0

    assert length(Library.list_published_stories(nil, language: "ru")) == length(stories)
    assert Library.list_published_stories(nil, language: "zh") == []

    assert Library.list_hsk_levels(language: "ru") ==
             stories |> Enum.map(& &1["hsk_level"]) |> Enum.uniq() |> Enum.sort()

    story = hd(Library.list_published_stories(nil, language: "ru"))
    assert story.language_code == "ru"

    assert [%{sentences: [%{tokens: tokens} | _]} | _] =
             Library.get_story_with_content(story.id).chapters

    assert Enum.any?(tokens, &(&1.dictionary_entry && &1.dictionary_entry.language_code == "ru"))
  end

  defp build_story_json(record) do
    cast = record["cast"] || %{}
    genders = cast["genders"] || %{}

    characters =
      (cast["characters"] || [])
      |> Enum.map(fn name ->
        %{"name" => name, "gender" => Map.get(genders, name) || "female"}
      end)

    %{
      "title_zh" => record["title_zh"],
      "title_en" => record["title_en"],
      "description" => record["description"],
      "narrator_gender" => Map.get(genders, "narrator") || "female",
      "characters" => characters,
      "chapters" =>
        Enum.map(record["chapters"], fn chapter ->
          %{
            "title_zh" => chapter["title_zh"],
            "title_en" => chapter["title_en"],
            "sentences" =>
              Enum.map(chapter["sentences"], fn sentence ->
                %{
                  "speaker" => sentence["speaker"] || "narrator",
                  "zh_text" => sentence["zh_text"],
                  "pinyin" => stress_reading(sentence["pinyin"]),
                  "en_text" => sentence["en_text"]
                }
              end)
          }
        end)
    }
  end

  defp stress_reading(reading) when is_binary(reading) do
    Regex.replace(~r/[\p{Cyrillic}Ёё]+/u, reading, fn word ->
      vowels = Regex.scan(~r/[аеиоуыэюя]/iu, word) |> length()

      if vowels > 1 and not String.contains?(word, "\u0301") and
           not String.contains?(word, ["ё", "Ё"]) do
        Regex.replace(~r/([аеиоуыэюя])/iu, word, "\\1\u0301", global: false)
      else
        word
      end
    end)
  end

  test "Russian listening grading allows Cyrillic 100s and caps non-Cyrillic answers at 90" do
    payload = %{zh_text: "Привет.", pinyin: "Приве́т.", en_text: "Hello."}

    assert {:ok, %{score: 95}} =
             LanguageApp.Content.ListeningGrader.grade(payload, "Привет",
               language: "ru",
               adapter: FakeRussianDeepSeek
             )

    assert {:ok, %{score: 90}} =
             LanguageApp.Content.ListeningGrader.grade(payload, "Hello",
               language: "ru",
               adapter: FakeRussianDeepSeek
             )
  end

  test "Russian custom story request validates levels 1..6 and accepts A1 defaults" do
    attrs = %{
      kind: "prompt",
      prompt: "Рассказ о семье.",
      format: "story",
      hsk_level: 6,
      max_story_tokens: 90,
      vocab_preference: "level",
      voice: "ru-RU-SvetlanaNeural"
    }

    cs =
      LanguageApp.CustomStories.Request.changeset(
        %LanguageApp.CustomStories.Request{language_code: "ru"},
        attrs
      )

    assert cs.valid?

    invalid =
      LanguageApp.CustomStories.Request.changeset(
        %LanguageApp.CustomStories.Request{language_code: "ru"},
        %{attrs | hsk_level: 7}
      )

    refute invalid.valid?
    assert {"must be between 1 and 6", _} = invalid.errors[:hsk_level]
  end

  test "listening grader accepts map options and Russian language", %{} do
    payload = %{zh_text: "Привет.", pinyin: "Приве́т.", en_text: "Hello."}

    assert {:ok, %{score: 95}} =
             LanguageApp.Content.ListeningGrader.grade(payload, "Привет", %{
               language: "ru",
               adapter: FakeRussianDeepSeek
             })
  end

  test "custom Russian titles apply to the target-language title field", %{index: index} do
    manifest = SeedManifest.load!("priv/repo/seed_data/ru/stories.json")
    story = build_story_json(hd(manifest["stories"]))
    Process.put(:russian_story, story)

    assert {:ok, draft} =
             Pipeline.generate_draft(1,
               language: "ru",
               custom_title: "Моя семья",
               dictionary_index: index,
               deepseek: FakeRussianDeepSeek,
               chapter_count: 3,
               min_sentences_per_chapter: 4,
               max_sentences_per_chapter: 6,
               max_attempts: 1
             )

    assert draft.story["title_zh"] == "Моя семья"
    assert draft.story["title_en"] == story["title_en"]
  end

  test "Russian tokenizer level-bounds forms and uses surface-form readings" do
    entry =
      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "зубр",
        pinyin: "зу́бр",
        definitions: ["bison"],
        hsk_level: 3
      })

    Repo.insert!(%LanguageApp.Vocabulary.DictionaryForm{
      language_code: "ru",
      dictionary_entry_id: entry.id,
      surface: "зубры",
      normalized: "зубры",
      reading: "зубры́"
    })

    level_one = RussianTokenizer.load_index(hsk_level: 1)

    assert Enum.find(RussianTokenizer.tokenize("зубры", level_one), &(&1.surface == "зубры")).dictionary_entry_id ==
             nil

    level_three = RussianTokenizer.load_index(hsk_level: 3)

    assert Enum.find(RussianTokenizer.tokenize("зубры", level_three), &(&1.surface == "зубры")).dictionary_entry_id ==
             entry.id

    Repo.update_all(
      from(f in LanguageApp.Vocabulary.DictionaryForm, where: f.normalized == "меня"),
      set: [reading: "меня́"]
    )

    index = RussianTokenizer.load_index()
    token = Enum.find(RussianTokenizer.tokenize("меня", index), &(&1.surface == "меня"))
    assert token.pinyin == "меня́"
    assert token.dictionary_pinyin == "я́"
    assert token.lemma == "я"
  end

  test "Russian validator treats hyphenated particles as one stress unit", %{index: index} do
    manifest = SeedManifest.load!("priv/repo/seed_data/ru/stories.json")
    story = build_story_json(hd(manifest["stories"]))
    [chapter | rest] = story["chapters"]
    [sentence | others] = chapter["sentences"]

    with_reading = fn reading ->
      Map.put(story, "chapters", [
        %{chapter | "sentences" => [%{sentence | "pinyin" => reading} | others]}
        | rest
      ])
    end

    assert RussianValidator.validate(with_reading.("Кто́-нибудь чита́ет кни́гу?"), 1, index,
             language: "ru"
           ).valid?

    unstressed =
      RussianValidator.validate(with_reading.("Кто-нибудь читает книгу."), 1, index,
        language: "ru"
      )

    refute unstressed.valid?
    assert Enum.any?(unstressed.errors, &(&1.code == :missing_stress))
  end

  test "Russian validator rejects unstressed multisyllabic readings", %{index: index} do
    manifest = SeedManifest.load!("priv/repo/seed_data/ru/stories.json")
    story = build_story_json(hd(manifest["stories"]))
    [chapter | rest] = story["chapters"]
    [sentence | others] = chapter["sentences"]

    unstressed =
      Map.put(story, "chapters", [
        %{chapter | "sentences" => [%{sentence | "pinyin" => "Мама читает книгу."} | others]}
        | rest
      ])

    validation = RussianValidator.validate(unstressed, 1, index, language: "ru")
    refute validation.valid?
    assert Enum.any?(validation.errors, &(&1.code == :missing_stress))
  end

  test "Russian full pipeline stores ru/seed assets and restores generated tokens by lemma" do
    manifest = SeedManifest.load!("priv/repo/seed_data/ru/stories.json")

    # Use a known complete story rather than the first story that happens to
    # contain "меня"; manifest order is append-only for mobile IDs.
    record = Enum.find(manifest["stories"], &(&1["slug"] == "ru2-2"))
    assert record, "expected manifest story ru2-2"

    story = build_story_json(record)
    Process.put(:russian_story, story)

    Repo.update_all(
      from(f in LanguageApp.Vocabulary.DictionaryForm, where: f.normalized == "меня"),
      set: [reading: "меня́"]
    )

    index = RussianTokenizer.load_index()

    Process.put(:russian_verification, %{
      "passed" => true,
      "score" => 92,
      "issues" => [],
      "summary" => "ok"
    })

    start_supervised!(LanguageApp.Content.Speech.Fake)

    old_storage = Application.get_env(:language_app, LanguageApp.Storage)
    dir = Path.join(System.tmp_dir!(), "ru_pipeline_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    Application.put_env(
      :language_app,
      LanguageApp.Storage,
      Keyword.put(old_storage || [], :local, root: dir, url_prefix: "/uploads")
    )

    on_exit(fn ->
      case old_storage do
        nil -> Application.delete_env(:language_app, LanguageApp.Storage)
        value -> Application.put_env(:language_app, LanguageApp.Storage, value)
      end

      File.rm_rf(dir)
    end)

    assert {:ok, record} =
             Pipeline.generate_story(record["hsk_level"],
               language: "ru",
               slug: "ru1-generated",
               deepseek: FakeRussianDeepSeek,
               speech: LanguageApp.Content.Speech.Fake,
               dictionary_index: index,
               chapter_count: 3,
               min_sentences_per_chapter: 4,
               max_sentences_per_chapter: 6,
               max_attempts: 1,
               tts_concurrency: 1
             )

    assert record["language"] == "ru"
    assert String.starts_with?(record["cover_image_url"], "ru/seed/covers/ru1-generated.svg")
    assert File.exists?(Path.join(dir, "ru/seed/covers/ru1-generated.svg"))

    assert String.starts_with?(
             record["chapters"] |> hd() |> Map.get("audio_url"),
             "ru/seed/audio/ru1-generated/"
           )

    record_tokens =
      record["chapters"]
      |> Enum.flat_map(&Map.get(&1, "sentences", []))
      |> Enum.flat_map(&Map.get(&1, "tokens", []))

    menya =
      Enum.find(record_tokens, &(String.downcase(&1["surface"]) == "меня"))

    assert menya, "expected a token for меня in the generated story"
    assert menya["pinyin"] == "меня́"
    assert menya["dictionary_pinyin"] == "я́"

    restored = SeedManifest.restore_story(record)
    full = Library.get_story_with_content(restored.id)
    tokens = full.chapters |> hd() |> Map.get(:sentences) |> hd() |> Map.get(:tokens)
    assert Enum.all?(tokens, &(&1.dictionary_entry_id != nil))
  end

  test "Russian tokenizer handles hyphenated words and common inflected forms", %{index: index} do
    tokens = RussianTokenizer.tokenize("Все говорят по-русски в Том.", index)

    assert Enum.map(tokens, & &1.surface) == ["Все", "говорят", "по-русски", "в", "Том"]
    assert Enum.all?(tokens, &is_integer(&1.dictionary_entry_id))
    assert Enum.find(tokens, &(&1.surface == "Все")).lemma == "весь"
    assert Enum.find(tokens, &(&1.surface == "по-русски")).lemma == "по-русски"
    assert Enum.find(tokens, &(&1.surface == "Том")).lemma == "тот"
  end

  test "Russian validator tolerates a small number of unknown or slightly out-of-level words", %{
    index: index
  } do
    manifest = SeedManifest.load!("priv/repo/seed_data/ru/stories.json")
    story = build_story_json(hd(manifest["stories"]))

    [chapter | rest] = story["chapters"]
    [sentence | other_sentences] = chapter["sentences"]

    tolerant =
      Map.put(story, "chapters", [
        %{
          chapter
          | "sentences" => [
              %{
                sentence
                | "zh_text" => "Это мой дом. Зорк.",
                  "pinyin" => "Э́то мо́й до́м. Зорк.",
                  "en_text" => "This is my house. Zork."
              }
              | other_sentences
            ]
        }
        | rest
      ])

    assert RussianValidator.validate(tolerant, 1, index, language: "ru").valid?

    too_many_unknown =
      Map.put(tolerant, "chapters", [
        %{
          chapter
          | "sentences" => [
              %{
                sentence
                | "zh_text" => "Это мой дом. Зорк блик флар громп.",
                  "pinyin" => "Э́то мо́й до́м. Зорк блик флар громп.",
                  "en_text" => "This is my house. Zork blik flar gromp."
              }
              | other_sentences
            ]
        }
        | rest
      ])

    # Up to 8 distinct unknown words are tolerated by default; strict overrides still fail.
    assert RussianValidator.validate(too_many_unknown, 1, index, language: "ru").valid?

    validation =
      RussianValidator.validate(too_many_unknown, 1, index,
        language: "ru",
        max_unknown_words: 3
      )

    refute validation.valid?
    assert Enum.any?(validation.errors, &(&1.code == :unknown_word))
  end
end
