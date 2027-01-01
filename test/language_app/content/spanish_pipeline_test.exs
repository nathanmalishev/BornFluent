defmodule LanguageApp.Content.SpanishPipelineTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{Cast, Cover, Pipeline, Prompts, SeedManifest, SpanishImport}
  alias LanguageApp.Content.Prompts.Spanish, as: SpanishPrompts
  alias LanguageApp.Content.Speech
  alias LanguageApp.Content.Tokenizer.Spanish, as: SpanishTokenizer
  alias LanguageApp.Content.Validator.Spanish, as: SpanishValidator
  alias LanguageApp.FakeSpanishDeepSeek
  alias LanguageApp.Library
  alias LanguageApp.Practice.WordAudio, as: PracticeWordAudio

  setup do
    SpanishImport.import_file!()
    index = SpanishTokenizer.load_index()
    manifest = SeedManifest.load!(SeedManifest.default_path("es"))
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

  test "Spanish prompt pack, validator, and draft pipeline are wired end-to-end", %{
    index: index,
    manifest: manifest
  } do
    record = hd(manifest["stories"])
    story = build_story_json(record)

    validation = SpanishValidator.validate(story, 1, index, language: "es")
    assert validation.valid?, inspect(validation.errors)
    assert validation.stats.total_tokens >= 24

    messages = SpanishPrompts.story_generation_messages(1, chapter_count: 3)
    assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
    assert system =~ "Spanish"
    assert user =~ "A1"
    assert SpanishPrompts.story_prompt_version() =~ "es-"
    assert Prompts.story_generation_messages(1) != SpanishPrompts.story_generation_messages(1)

    Process.put(:spanish_story, story)

    Process.put(:spanish_verification, %{
      "passed" => true,
      "score" => 90,
      "issues" => [],
      "summary" => "ok"
    })

    assert {:ok, draft} =
             Pipeline.generate_draft(1,
               language: "es",
               dictionary_index: index,
               deepseek: FakeSpanishDeepSeek,
               chapter_count: 3,
               min_sentences_per_chapter: 4,
               max_sentences_per_chapter: 6,
               max_attempts: 1
             )

    assert draft.validation.valid?
    assert draft.story["title_zh"] == record["title_zh"]
  end

  test "Spanish full pipeline stores es/seed assets and uses Capítulo fallback", %{
    index: index,
    manifest: manifest
  } do
    record = hd(manifest["stories"])
    story = build_story_json(record, chapter_titles?: false)
    Process.put(:spanish_story, story)

    Process.put(:spanish_verification, %{
      "passed" => true,
      "score" => 92,
      "issues" => [],
      "summary" => "ok"
    })

    start_supervised!(LanguageApp.Content.Speech.Fake)

    old_speech = Application.get_env(:language_app, Speech)
    old_storage = Application.get_env(:language_app, LanguageApp.Storage)

    dir =
      Path.join(System.tmp_dir!(), "es_pipeline_#{System.unique_integer([:positive])}")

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
               language: "es",
               slug: "es1-generated",
               deepseek: FakeSpanishDeepSeek,
               speech: LanguageApp.Content.Speech.Fake,
               dictionary_index: index,
               chapter_count: 3,
               min_sentences_per_chapter: 4,
               max_sentences_per_chapter: 6,
               max_attempts: 1,
               tts_concurrency: 1
             )

    assert generated["language"] == "es"
    assert String.starts_with?(generated["cover_image_url"], "es/seed/covers/es1-generated.svg")
    assert File.exists?(Path.join(dir, "es/seed/covers/es1-generated.svg"))

    first_chapter = hd(generated["chapters"])
    assert first_chapter["title_zh"] == "Capítulo 1"
    assert String.starts_with?(first_chapter["audio_url"], "es/seed/audio/es1-generated/")

    assert Enum.all?(generated["word_audio"], fn word ->
             String.starts_with?(word["audio_url"], "es/seed/audio/words/")
           end)

    restored = SeedManifest.restore_story(generated)
    full = Library.get_story_with_content(restored.id)
    assert full.language_code == "es"
    assert length(full.chapters) == 3
  end

  test "Spanish speech, SSML, cast, and cover defaults" do
    assert Speech.default_voice("es") == "es-ES-ElviraNeural"
    assert Speech.voices("es", :male) == ["es-ES-AlvaroNeural"]
    assert Speech.voices("es", :female) == ["es-ES-ElviraNeural", "es-ES-XimenaNeural"]
    assert Speech.valid_voice?("es-ES-ElviraNeural", nil)

    ssml = PracticeWordAudio.build_ssml("hola", "es-ES-ElviraNeural")
    assert ssml =~ "xml:lang='es-ES'"

    assert Cast.role_gender("madre") == :female
    assert Cast.role_gender("padre") == :male

    svg = Cover.svg(%{language: "es", title_zh: "Una historia muy larga de España", hsk_level: 2})
    assert svg =~ "Una historia"
    assert svg =~ "A2"

    default_svg = Cover.svg(%{language: "es", hsk_level: 1})
    assert default_svg =~ "Historia"
    assert default_svg =~ "A Graded Story"
    assert default_svg =~ "A1"
  end
end
