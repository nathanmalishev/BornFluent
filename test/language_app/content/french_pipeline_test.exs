defmodule LanguageApp.Content.FrenchPipelineTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{Cast, Cover, FrenchImport, Pipeline, Prompts, SeedManifest}
  alias LanguageApp.Content.Prompts.French, as: FrenchPrompts
  alias LanguageApp.Content.Speech
  alias LanguageApp.Content.Tokenizer.French, as: FrenchTokenizer
  alias LanguageApp.Content.Validator.French, as: FrenchValidator
  alias LanguageApp.FakeFrenchDeepSeek
  alias LanguageApp.Library
  alias LanguageApp.Practice.WordAudio, as: PracticeWordAudio

  setup do
    FrenchImport.import_file!()
    index = FrenchTokenizer.load_index()
    manifest = SeedManifest.load!(SeedManifest.default_path("fr"))
    %{index: index, manifest: manifest}
  end

  defp build_story_json(record, opts \\ []) do
    cast = record["cast"] || %{}
    genders = cast["genders"] || %{}

    characters =
      (cast["characters"] || [])
      |> Enum.map(fn name ->
        %{"name" => name, "gender" => Map.get(genders, name) || "female"}
      end)

    chapter_titles? = Keyword.get(opts, :chapter_titles?, true)

    %{
      "title_zh" => record["title_zh"],
      "title_en" => record["title_en"],
      "description" => record["description"],
      "narrator_gender" => Map.get(genders, "narrator") || "female",
      "characters" => characters,
      "chapters" =>
        Enum.map(record["chapters"], fn chapter ->
          base = %{
            "title_en" => chapter["title_en"],
            "sentences" =>
              Enum.map(chapter["sentences"], fn sentence ->
                %{
                  "speaker" => sentence["speaker"] || "narrator",
                  "zh_text" => sentence["zh_text"],
                  "pinyin" => sentence["pinyin"],
                  "en_text" => sentence["en_text"]
                }
              end)
          }

          if chapter_titles?, do: Map.put(base, "title_zh", chapter["title_zh"]), else: base
        end)
    }
  end

  test "French prompt pack, validator, and draft pipeline are wired end-to-end", %{
    index: index,
    manifest: manifest
  } do
    record = hd(manifest["stories"])
    story = build_story_json(record)

    validation = FrenchValidator.validate(story, 1, index, language: "fr")
    assert validation.valid?, inspect(validation.errors)
    assert validation.stats.total_tokens >= 24

    messages = FrenchPrompts.story_generation_messages(1, chapter_count: 3)
    assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
    assert system =~ "French"
    assert user =~ "A1"
    assert FrenchPrompts.story_prompt_version() =~ "fr-"
    assert Prompts.story_generation_messages(1) != FrenchPrompts.story_generation_messages(1)

    Process.put(:french_story, story)

    Process.put(:french_verification, %{
      "passed" => true,
      "score" => 90,
      "issues" => [],
      "summary" => "ok"
    })

    assert {:ok, draft} =
             Pipeline.generate_draft(1,
               language: "fr",
               dictionary_index: index,
               deepseek: FakeFrenchDeepSeek,
               chapter_count: 3,
               min_sentences_per_chapter: 4,
               max_sentences_per_chapter: 6,
               max_attempts: 1
             )

    assert draft.validation.valid?
    assert draft.story["title_zh"] == record["title_zh"]
  end

  test "French full pipeline stores fr/seed assets and uses Chapitre fallback", %{
    index: index,
    manifest: manifest
  } do
    record = hd(manifest["stories"])
    story = build_story_json(record, chapter_titles?: false)
    Process.put(:french_story, story)

    Process.put(:french_verification, %{
      "passed" => true,
      "score" => 92,
      "issues" => [],
      "summary" => "ok"
    })

    start_supervised!(LanguageApp.Content.Speech.Fake)

    old_speech = Application.get_env(:language_app, Speech)
    old_storage = Application.get_env(:language_app, LanguageApp.Storage)

    dir =
      Path.join(System.tmp_dir!(), "fr_pipeline_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)

    Application.put_env(
      :language_app,
      Speech,
      Keyword.put(old_speech || [], :adapter, LanguageApp.Content.Speech.Fake)
    )

    Application.put_env(
      :language_app,
      LanguageApp.Storage,
      Keyword.put(old_storage || [], :local, root: dir, url_prefix: "/uploads")
    )

    on_exit(fn ->
      case old_speech do
        nil -> Application.delete_env(:language_app, Speech)
        value -> Application.put_env(:language_app, Speech, value)
      end

      case old_storage do
        nil -> Application.delete_env(:language_app, LanguageApp.Storage)
        value -> Application.put_env(:language_app, LanguageApp.Storage, value)
      end

      File.rm_rf(dir)
    end)

    assert {:ok, generated} =
             Pipeline.generate_story(1,
               language: "fr",
               slug: "fr1-generated",
               deepseek: FakeFrenchDeepSeek,
               speech: LanguageApp.Content.Speech.Fake,
               dictionary_index: index,
               chapter_count: 3,
               min_sentences_per_chapter: 4,
               max_sentences_per_chapter: 6,
               max_attempts: 1,
               tts_concurrency: 1
             )

    assert generated["language"] == "fr"

    cover_key = "fr/seed/covers/fr1-generated.svg"
    assert String.starts_with?(generated["cover_image_url"], cover_key)
    assert File.exists?(Path.join(dir, cover_key))

    first_chapter = hd(generated["chapters"])
    assert first_chapter["title_zh"] == "Chapitre 1"
    assert String.starts_with?(first_chapter["audio_url"], "fr/seed/audio/fr1-generated/")

    assert generated["word_audio"] != []

    assert Enum.all?(generated["word_audio"], fn word ->
             String.starts_with?(word["audio_url"], "fr/seed/audio/words/")
           end)

    restored = SeedManifest.restore_story(generated)
    full = Library.get_story_with_content(restored.id)
    assert full.language_code == "fr"
    assert length(full.chapters) == 3
  end

  test "French speech, SSML, cast, and cover defaults" do
    assert Speech.default_voice("fr") == "fr-FR-DeniseNeural"
    assert Speech.voices("fr", :male) == ["fr-FR-HenriNeural"]

    assert Speech.voices("fr", :female) == [
             "fr-FR-DeniseNeural",
             "fr-FR-EloiseNeural"
           ]

    assert Speech.valid_voice?("fr-FR-DeniseNeural", nil)

    ssml = PracticeWordAudio.build_ssml("bonjour", "fr-FR-DeniseNeural")
    assert ssml =~ "xml:lang='fr-FR'"

    assert Cast.role_gender("mère") == :female
    assert Cast.role_gender("père") == :male
    assert Cast.role_gender("professeure") == :female

    svg =
      Cover.svg(%{language: "fr", title_zh: "Une histoire très longue de France", hsk_level: 2})

    assert svg =~ "Une histoire"
    assert svg =~ "A2"

    default_svg = Cover.svg(%{language: "fr", hsk_level: 1})
    assert default_svg =~ "Histoire"
    assert default_svg =~ "A Graded Story"
    assert default_svg =~ "A1"
  end
end
