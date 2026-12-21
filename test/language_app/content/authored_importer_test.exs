defmodule LanguageApp.Content.AuthoredImporterTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{
    AuthoredImporter,
    Cast,
    DeepSeek,
    SeedManifest,
    Speech
  }

  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake
  alias LanguageApp.ContentFixtures
  alias LanguageApp.Library
  alias LanguageApp.Library.Story
  alias LanguageApp.Repo
  alias LanguageApp.Storage

  @verification_pass %{
    "passed" => true,
    "score" => 93,
    "issues" => [],
    "summary" => "Publishable."
  }

  @markdown """
  ## HSK 1

  ### 对话 / Dialogues

  #### 1. 你好！

  思齐：你好！

  大卫：你好！

  ### 故事 / Stories

  #### 1. 在学校的一天

  今天是星期三。

  思齐去学校。
  """

  defp authored_story(source) do
    %{
      "title_zh" => source.title,
      "title_en" => "Test #{source.sequence}",
      "description" => "A test authored story.",
      "narrator_gender" => source.narrator_gender,
      "characters" => source.characters,
      "chapters" => [
        %{
          "title_zh" => source.title,
          "title_en" => "Full text",
          "sentences" =>
            Enum.map(source.sentences, fn sentence ->
              Map.merge(sentence, %{"pinyin" => "Nǐ hǎo.", "en_text" => "Hello."})
            end)
        }
      ]
    }
  end

  setup do
    start_supervised!(DeepSeekFake)
    start_supervised!(SpeechFake)
    DeepSeekFake.reset()
    SpeechFake.reset()

    old_deepseek = Application.get_env(:language_app, DeepSeek)
    old_speech = Application.get_env(:language_app, Speech)
    old_storage = Application.get_env(:language_app, Storage)

    Application.put_env(:language_app, DeepSeek, adapter: DeepSeekFake)
    Application.put_env(:language_app, Speech, adapter: SpeechFake)

    tmp =
      Path.join(
        System.tmp_dir!(),
        "authored_importer_test_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(tmp)

    Application.put_env(:language_app, Storage,
      adapter: LanguageApp.Storage.Local,
      local: [root: Path.join(tmp, "uploads"), url_prefix: "/uploads"]
    )

    on_exit(fn ->
      restore_env(DeepSeek, old_deepseek)
      restore_env(Speech, old_speech)
      restore_env(Storage, old_storage)
      File.rm_rf(tmp)
    end)

    ContentFixtures.insert_test_dictionary!()

    markdown_path = Path.join(tmp, "stories.md")
    File.write!(markdown_path, @markdown)
    manifest_path = Path.join(tmp, "stories.json")

    %{markdown_path: markdown_path, manifest_path: manifest_path, tmp: tmp}
  end

  defp restore_env(module, nil), do: Application.delete_env(:language_app, module)
  defp restore_env(module, value), do: Application.put_env(:language_app, module, value)

  test "imports authored Markdown through the pipeline, saves manifest/assets, and skips reruns",
       context do
    DeepSeekFake.set(
      story: fn _level, opts ->
        source = Keyword.get(opts, :authored_source)
        authored_story(source)
      end,
      verify: @verification_pass
    )

    result =
      AuthoredImporter.generate(
        file: context.markdown_path,
        levels: [1],
        manifest_path: context.manifest_path,
        pipeline_opts: [tts_concurrency: 1, max_attempts: 1]
      )

    assert result.generated == 2
    assert result.skipped == 0
    assert result.failed == 0

    manifest = SeedManifest.load!(context.manifest_path)
    assert manifest["story_count"] == 2

    stories = manifest["stories"]
    assert Enum.map(stories, & &1["slug"]) == ["authored-hsk1-01", "authored-hsk1-02"]

    dialogue = Enum.find(stories, &(&1["slug"] == "authored-hsk1-01"))
    assert dialogue["title_zh"] == "你好！"
    assert dialogue["status"] == "published"
    assert dialogue["verification_status"] == "passed"
    assert get_in(dialogue, ["generation", "prompt_version"]) == "story-authored-v1"
    assert length(dialogue["chapters"]) == 1

    cast = Cast.normalize(dialogue["cast"])
    assert cast["characters"] == ["思齐", "大卫"]
    assert cast["genders"]["思齐"] == "female"
    assert cast["genders"]["大卫"] == "male"

    # Custom proper-name index entry supplied the token pinyin even though the
    # name is not in the HSK dictionary (dictionary_simplified is nil).
    story_sentence =
      Enum.find(stories, &(&1["slug"] == "authored-hsk1-02"))
      |> get_in(["chapters", Access.at(0), "sentences"])
      |> Enum.find(&(&1["zh_text"] == "思齐去学校。"))

    name_token = Enum.find(story_sentence["tokens"], &(&1["surface"] == "思齐"))
    assert name_token["pinyin"] == "sīqí"
    assert name_token["dictionary_simplified"] == nil

    # Assets are written under the configured local storage root.
    assert File.exists?(Path.join([context.tmp, "uploads", "seed/covers/authored-hsk1-01.svg"]))

    assert File.exists?(
             Path.join([
               context.tmp,
               "uploads",
               "seed/audio/authored-hsk1-01/chapter-1/sentence-1.mp3"
             ])
           )

    # Persisted into the database as published seed stories.
    assert Repo.aggregate(Story, :count) == 2
    db_story = Repo.get_by!(Story, title_zh: "你好！", source: "seed")
    assert db_story.status == "published"
    assert db_story.verification_status == "passed"

    full = Library.get_story_with_content(db_story.id)
    assert [chapter] = full.chapters
    assert length(chapter.sentences) == 2

    assert Enum.all?(
             chapter.sentences,
             &(is_binary(&1.audio_url) and not is_nil(&1.audio_end_ms))
           )

    # Rerun skips everything with no paid provider calls.
    deepseek_calls = length(DeepSeekFake.calls())
    speech_calls = length(SpeechFake.calls())

    result2 =
      AuthoredImporter.generate(
        file: context.markdown_path,
        levels: [1],
        manifest_path: context.manifest_path,
        pipeline_opts: [tts_concurrency: 1, max_attempts: 1]
      )

    assert result2.generated == 0
    assert result2.skipped == 2
    assert result2.failed == 0
    assert length(DeepSeekFake.calls()) == deepseek_calls
    assert length(SpeechFake.calls()) == speech_calls
    assert SeedManifest.load!(context.manifest_path)["story_count"] == 2
  end
end
