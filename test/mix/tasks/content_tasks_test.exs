defmodule Mix.Tasks.ContentTasksTest do
  use LanguageApp.DataCase, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.Content.{DeepSeek, Speech}
  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake
  alias LanguageApp.ContentFixtures
  alias LanguageApp.Library
  alias LanguageApp.Library.Story
  alias LanguageApp.Repo
  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary.DictionaryEntry

  @verification_pass %{
    "passed" => true,
    "score" => 93,
    "issues" => [],
    "summary" => "Publishable."
  }

  describe "parse_levels/1" do
    test "parses ranges and comma lists into a sorted unique list" do
      assert Mix.Tasks.Content.GenerateStories.parse_levels("1-9") == Enum.to_list(1..9)
      assert Mix.Tasks.Content.GenerateStories.parse_levels("1,3,5") == [1, 3, 5]
      assert Mix.Tasks.Content.GenerateStories.parse_levels("1-3,7-9,2") == [1, 2, 3, 7, 8, 9]
    end

    test "rejects invalid specifications" do
      for bad <- ["", "0", "10", "9-2", "abc", "1-10", "1,"] do
        assert_raise ArgumentError, fn ->
          Mix.Tasks.Content.GenerateStories.parse_levels(bad)
        end
      end
    end
  end

  describe "mix content.import_hsk" do
    test "imports a JSON file and prints the report" do
      dir = Path.join(System.tmp_dir!(), "import_hsk_task_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)
      path = Path.join(dir, "words.json")

      File.write!(
        path,
        Jason.encode!([
          %{
            "source_id" => "L1-0001",
            "simplified" => "好",
            "traditional" => "好",
            "pinyin" => "hǎo",
            "definitions" => ["good"],
            "hsk_level" => 1,
            "pos" => "A",
            "frequency_rank" => 20
          },
          %{
            "source_id" => "L1-0002",
            "simplified" => "好",
            "traditional" => "好",
            "pinyin" => "hǎo",
            "definitions" => ["fine"],
            "hsk_level" => 2,
            "pos" => "A",
            "frequency_rank" => 30
          }
        ])
      )

      output =
        capture_io(fn ->
          Mix.Tasks.Content.ImportHsk.run(["--file", path])
        end)

      assert output =~ "HSK import complete"
      assert output =~ "source records:       2"
      assert output =~ "unique entries:       1"
      assert output =~ "duplicate keys merged: 1"
      assert output =~ "database matched:     1"
      assert output =~ "HSK 1: 1"
      assert output =~ "CC-CEDICT"
      assert Repo.aggregate(DictionaryEntry, :count) == 1
    end
  end

  describe "mix content.generate_stories" do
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
          "generate_stories_task_#{System.unique_integer([:positive])}"
        )

      File.mkdir_p!(tmp)

      # Keep generated test assets out of the real seed uploads directory.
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
      manifest_path = Path.join(tmp, "stories.json")
      %{manifest_path: manifest_path, tmp: tmp}
    end

    test "runs the pipeline, publishes stories, saves the manifest, and skips on re-run",
         context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      output =
        capture_io(fn ->
          Mix.Tasks.Content.GenerateStories.run([
            "--levels",
            "1",
            "--count",
            "1",
            "--manifest",
            context.manifest_path
          ])
        end)

      assert output =~ "generating hsk1-1"
      assert output =~ "generated: 1"
      assert output =~ "failed:    0"
      assert output =~ "HSK 1: 1"

      assert File.exists?(context.manifest_path)
      manifest = LanguageApp.Content.SeedManifest.load!(context.manifest_path)
      assert manifest["story_count"] == 1
      assert [story] = manifest["stories"]
      assert story["slug"] == "hsk1-1"
      assert story["status"] == "published"
      assert story["verification_status"] == "passed"
      assert story["verified_at"] != nil
      assert story["cover_image_url"] == "seed/covers/hsk1-1.svg"
      assert length(story["chapters"]) == 3

      # Persisted into the database as a published seed story.
      db_story = Repo.get_by!(Library.Story, title_zh: "在学校的一天", source: "seed")
      assert db_story.status == "published"
      assert db_story.verification_status == "passed"
      full = Library.get_story_with_content(db_story.id)
      assert Enum.all?(full.chapters, &(is_binary(&1.audio_url) and &1.audio_duration_ms > 0))

      # Assets are under the configured storage root (seed/... keys).
      assert File.exists?(Path.join(Path.join(context.tmp, "uploads"), "seed/covers/hsk1-1.svg"))

      assert File.exists?(
               Path.join(Path.join(context.tmp, "uploads"), "seed/audio/hsk1-1/chapter-1.mp3")
             )

      calls_after_first = length(DeepSeekFake.calls())
      speech_after_first = length(SpeechFake.calls())

      # Second run without --force skips (no paid API calls).
      output2 =
        capture_io(fn ->
          Mix.Tasks.Content.GenerateStories.run([
            "--levels",
            "1",
            "--count",
            "1",
            "--manifest",
            context.manifest_path
          ])
        end)

      assert output2 =~ "skipping hsk1-1"
      assert output2 =~ "generated: 0"
      assert output2 =~ "skipped:   1"
      assert length(DeepSeekFake.calls()) == calls_after_first
      assert length(SpeechFake.calls()) == speech_after_first

      # Force regenerates the slot in place (same manifest slug/count).
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      output3 =
        capture_io(fn ->
          Mix.Tasks.Content.GenerateStories.run([
            "--levels",
            "1",
            "--count",
            "1",
            "--force",
            "--manifest",
            context.manifest_path
          ])
        end)

      assert output3 =~ "generated: 1"
      manifest2 = LanguageApp.Content.SeedManifest.load!(context.manifest_path)
      assert manifest2["story_count"] == 1
      assert Repo.aggregate(Story, :count) == 1
    end

    test "raises for invalid options", context do
      assert_raise Mix.Error, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--levels",
          "0-2",
          "--manifest",
          context.manifest_path
        ])
      end
    end
  end

  defp restore_env(module, nil), do: Application.delete_env(:language_app, module)
  defp restore_env(module, value), do: Application.put_env(:language_app, module, value)
end
