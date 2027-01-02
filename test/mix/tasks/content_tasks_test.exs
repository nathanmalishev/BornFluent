defmodule Mix.Tasks.ContentTasksTest do
  use LanguageApp.DataCase, async: false

  import ExUnit.CaptureIO

  alias LanguageApp.Content.{DeepSeek, SeedGenerator, SeedManifest, Speech}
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

    test "parses Russian levels and labels" do
      assert Mix.Tasks.Content.GenerateStories.parse_levels("1-6", "ru") == [1, 2, 3, 4, 5, 6]
      assert Mix.Tasks.Content.GenerateStories.parse_levels("A1,B2,a2", "ru") == [1, 2, 4]
      assert Mix.Tasks.Content.GenerateStories.parse_levels("1-2,5", "ru") == [1, 2, 5]

      assert_raise ArgumentError, fn ->
        Mix.Tasks.Content.GenerateStories.parse_levels("7", "ru")
      end

      assert SeedGenerator.next_slot_slugs([%{"slug" => "ru1-2"}], 1, 2, "ru") == [
               "ru1-3",
               "ru1-4"
             ]
    end

    test "parses Spanish CEFR levels and labels" do
      assert Mix.Tasks.Content.GenerateStories.parse_levels("1-6", "es") == [1, 2, 3, 4, 5, 6]
      assert Mix.Tasks.Content.GenerateStories.parse_levels("A1,B2,a2", "es") == [1, 2, 4]
      assert Mix.Tasks.Content.GenerateStories.parse_levels("C1", "es") == [5]

      assert_raise ArgumentError, fn ->
        Mix.Tasks.Content.GenerateStories.parse_levels("7", "es")
      end

      assert SeedGenerator.next_slot_slugs([%{"slug" => "es1-1"}], 1, 2, "es") == [
               "es1-2",
               "es1-3"
             ]
    end

    test "parses French CEFR levels and labels" do
      assert Mix.Tasks.Content.GenerateStories.parse_levels("1-6", "fr") == [1, 2, 3, 4, 5, 6]
      assert Mix.Tasks.Content.GenerateStories.parse_levels("A1,B2,a2", "fr") == [1, 2, 4]
      assert Mix.Tasks.Content.GenerateStories.parse_levels("C1", "fr") == [5]

      assert_raise ArgumentError, fn ->
        Mix.Tasks.Content.GenerateStories.parse_levels("7", "fr")
      end

      assert SeedGenerator.next_slot_slugs([%{"slug" => "fr1-2"}], 1, 2, "fr") == [
               "fr1-3",
               "fr1-4"
             ]
    end

    test "rejects invalid specifications" do
      for bad <- ["", "0", "10", "9-2", "abc", "1-10", "1,"] do
        assert_raise ArgumentError, fn ->
          Mix.Tasks.Content.GenerateStories.parse_levels(bad)
        end
      end
    end
  end

  describe "SeedGenerator add helpers" do
    test "next_index/2 and next_slot_slugs/3 compute slots after the highest existing index" do
      stories = [
        %{"hsk_level" => 1, "slug" => "hsk1-1"},
        %{"hsk_level" => 1, "slug" => "hsk1-4"},
        %{"hsk_level" => 2, "slug" => "hsk2-2"},
        %{"hsk_level" => 1, "slug" => "custom-slug"}
      ]

      assert SeedGenerator.next_index(stories, 1) == 4
      assert SeedGenerator.next_index(stories, 2) == 2
      assert SeedGenerator.next_index(stories, 3) == 0
      assert SeedGenerator.next_index(%{"stories" => stories}, 1) == 4
      assert SeedGenerator.next_slot_slugs(stories, 1, 2) == ["hsk1-5", "hsk1-6"]
      assert SeedGenerator.next_slot_slugs(%{"stories" => stories}, 3, 1) == ["hsk3-1"]
      assert SeedGenerator.next_slot_slugs(stories, 1, 0) == []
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

  describe "mix content.import_cedict" do
    test "imports a CC-CEDICT file and prints the report" do
      dir =
        Path.join(System.tmp_dir!(), "import_cedict_task_#{System.unique_integer([:positive])}")

      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)
      path = Path.join(dir, "cedict.u8")

      File.write!(path, "同學 同学 [tong2 xue2] /classmate/\n")

      output =
        capture_io(fn ->
          Mix.Tasks.Content.ImportCedict.run(["--file", path])
        end)

      assert output =~ "CC-CEDICT import complete"
      assert output =~ "source entries:       1"
      assert output =~ "database rows:        1"
      assert output =~ "CC BY-SA 4.0"
      assert Repo.aggregate(LanguageApp.Vocabulary.CedictEntry, :count) == 1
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

    test "supports --add to generate next sequential slots while preserving existing manifest entries",
         context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      output1 =
        capture_io(fn ->
          Mix.Tasks.Content.GenerateStories.run([
            "--levels",
            "1",
            "--add",
            "1",
            "--manifest",
            context.manifest_path
          ])
        end)

      assert output1 =~ "generating hsk1-1"
      assert output1 =~ "add=1"
      assert output1 =~ "generated: 1"

      manifest1 = SeedManifest.load!(context.manifest_path)
      assert [first] = manifest1["stories"]
      assert first["slug"] == "hsk1-1"
      first_db_story = Repo.get_by!(Story, title_zh: "在学校的一天", source: "seed")

      second_story =
        ContentFixtures.valid_story()
        |> Map.put("title_zh", "在学校的第二天")
        |> Map.put("title_en", "A Second Day at School")

      DeepSeekFake.set(story: [second_story], verify: [@verification_pass])

      output2 =
        capture_io(fn ->
          Mix.Tasks.Content.GenerateStories.run([
            "--levels",
            "1",
            "--add",
            "1",
            "--manifest",
            context.manifest_path
          ])
        end)

      assert output2 =~ "generating hsk1-2"
      assert output2 =~ "generated: 1"

      manifest2 = SeedManifest.load!(context.manifest_path)
      assert Enum.map(manifest2["stories"], & &1["slug"]) == ["hsk1-1", "hsk1-2"]
      assert hd(manifest2["stories"]) == first
      assert Repo.aggregate(Story, :count) == 2
      assert Repo.get_by!(Story, title_zh: "在学校的一天", source: "seed").id == first_db_story.id
      assert Repo.get_by!(Story, title_zh: "在学校的第二天", source: "seed").id != first_db_story.id
    end

    test "appends new stories after existing manifest entries instead of re-sorting by level",
         context do
      existing = %{
        "slug" => "hsk2-1",
        "hsk_level" => 2,
        "title_zh" => "Existing HSK 2 story"
      }

      SeedManifest.save!(
        SeedManifest.empty(%{"stories" => [existing]}),
        context.manifest_path
      )

      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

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

      manifest = SeedManifest.load!(context.manifest_path)
      assert Enum.map(manifest["stories"], & &1["slug"]) == ["hsk2-1", "hsk1-1"]
    end

    test "--coverage assigns disjoint missing-word batches to new stories", context do
      DeepSeekFake.set(story: [ContentFixtures.valid_story()], verify: [@verification_pass])

      output1 =
        capture_io(fn ->
          Mix.Tasks.Content.GenerateStories.run([
            "--levels",
            "1",
            "--add",
            "1",
            "--coverage",
            "--words-per-story",
            "1",
            "--manifest",
            context.manifest_path
          ])
        end)

      assert output1 =~ "coverage=true words_per_story=1"
      assert output1 =~ "generating hsk1-1 (1 target words)"

      first_story_call = Enum.find(DeepSeekFake.calls(), &(&1.type == :story))
      assert [%{simplified: "今天"}] = first_story_call.opts[:required_words]

      manifest1 = SeedManifest.load!(context.manifest_path)
      assert [first] = manifest1["stories"]
      assert first["coverage"]["required_words"] == ["今天"]
      assert first["coverage"]["present_words"] == ["今天"]

      # The next coverage story is assigned the next missing word (小).
      second_story =
        ContentFixtures.valid_story()
        |> Map.put("title_zh", "小的学校")
        |> update_in(
          ["chapters", Access.at(0), "sentences", Access.at(0)],
          fn sentence ->
            %{
              sentence
              | "zh_text" => "今天，小在学校。",
                "pinyin" => "Jīntiān, xiǎo zài xuéxiào.",
                "en_text" => "Today, Xiao is at school."
            }
          end
        )

      DeepSeekFake.set(story: [second_story], verify: [@verification_pass])

      output2 =
        capture_io(fn ->
          Mix.Tasks.Content.GenerateStories.run([
            "--levels",
            "1",
            "--add",
            "1",
            "--coverage",
            "--words-per-story",
            "1",
            "--manifest",
            context.manifest_path
          ])
        end)

      assert output2 =~ "generating hsk1-2 (1 target words)"
      second_story_call = Enum.find(DeepSeekFake.calls(), &(&1.type == :story))
      assert [%{simplified: "小"}] = second_story_call.opts[:required_words]

      manifest2 = SeedManifest.load!(context.manifest_path)
      assert Enum.map(manifest2["stories"], & &1["slug"]) == ["hsk1-1", "hsk1-2"]
      assert Enum.at(manifest2["stories"], 1)["coverage"]["required_words"] == ["小"]
    end

    test "--coverage assigns distinct batches to multiple new stories in one run",
         context do
      DeepSeekFake.set(
        story: fn _level, opts ->
          word = opts[:required_words] |> List.first() |> Map.get(:simplified)

          ContentFixtures.valid_story()
          |> Map.put("title_zh", "故事#{word}")
          |> Map.put("title_en", "Story #{word}")
        end,
        verify: @verification_pass
      )

      output =
        capture_io(fn ->
          Mix.Tasks.Content.GenerateStories.run([
            "--levels",
            "1",
            "--add",
            "2",
            "--coverage",
            "--words-per-story",
            "1",
            "--manifest",
            context.manifest_path
          ])
        end)

      assert output =~ "generating hsk1-1 (1 target words)"
      assert output =~ "generating hsk1-2 (1 target words)"
      assert output =~ "generated: 2"

      story_calls = DeepSeekFake.calls() |> Enum.filter(&(&1.type == :story))
      assert length(story_calls) == 2

      required =
        story_calls
        |> Enum.map(fn call -> Enum.map(call.opts[:required_words], & &1.simplified) end)
        |> List.flatten()
        |> Enum.sort()

      assert required == ["今天", "早上"]

      manifest = SeedManifest.load!(context.manifest_path)
      assert manifest["story_count"] == 2

      required_by_slug =
        Map.new(manifest["stories"], fn story ->
          {story["slug"], story["coverage"]["required_words"]}
        end)

      assert required_by_slug == %{"hsk1-1" => ["今天"], "hsk1-2" => ["早上"]}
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

      assert_raise Mix.Error, ~r/either --count or --add/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--levels",
          "1",
          "--count",
          "1",
          "--add",
          "1",
          "--manifest",
          context.manifest_path
        ])
      end

      assert_raise Mix.Error, ~r/--add must be >= 1/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--levels",
          "1",
          "--add",
          "0",
          "--manifest",
          context.manifest_path
        ])
      end

      assert_raise Mix.Error, ~r/--words-per-story requires --coverage/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--levels",
          "1",
          "--words-per-story",
          "5",
          "--manifest",
          context.manifest_path
        ])
      end

      assert_raise Mix.Error, ~r/--words-per-story must be >= 1/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--levels",
          "1",
          "--coverage",
          "--words-per-story",
          "0",
          "--manifest",
          context.manifest_path
        ])
      end

      assert_raise Mix.Error, ~r/--coverage is only supported for zh/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--language",
          "ru",
          "--coverage",
          "--manifest",
          context.manifest_path
        ])
      end

      assert_raise Mix.Error, ~r/--coverage is only supported for zh/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--language",
          "es",
          "--coverage",
          "--manifest",
          context.manifest_path
        ])
      end

      assert_raise Mix.Error, ~r/--coverage is only supported for zh/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--language",
          "fr",
          "--coverage",
          "--manifest",
          context.manifest_path
        ])
      end

      assert_raise Mix.Error, ~r/unsupported language/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--language",
          "de",
          "--manifest",
          context.manifest_path
        ])
      end

      assert_raise Mix.Error, ~r/--coverage cannot be combined with --force/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--levels",
          "1",
          "--coverage",
          "--force",
          "--manifest",
          context.manifest_path
        ])
      end

      assert_raise Mix.Error, ~r/coverage batch of 500 words needs at least 2000 tokens/, fn ->
        Mix.Tasks.Content.GenerateStories.run([
          "--levels",
          "1",
          "--coverage",
          "--words-per-story",
          "500",
          "--manifest",
          context.manifest_path
        ])
      end
    end

    test "validate_coverage_batch_size!/2 rejects batches that cannot fit the story limits" do
      assert :ok = SeedGenerator.validate_coverage_batch_size!(10, [])

      assert :ok =
               SeedGenerator.validate_coverage_batch_size!(80,
                 chapter_count: 1,
                 max_sentences_per_chapter: 4
               )

      assert_raise ArgumentError, ~r/coverage batch of 81 words needs at least 324 tokens/, fn ->
        SeedGenerator.validate_coverage_batch_size!(81,
          chapter_count: 1,
          max_sentences_per_chapter: 4
        )
      end

      assert_raise ArgumentError, ~r/above max_tokens_total 100/, fn ->
        SeedGenerator.validate_coverage_batch_size!(30, max_tokens_total: 100)
      end
    end

    test "validate_batch_grapheme_budget!/2 accounts for required word lengths" do
      words = fn count -> List.duplicate(%{simplified: "二字"}, count) end

      assert :ok = SeedGenerator.validate_batch_grapheme_budget!(words.(336), [])

      assert_raise ArgumentError, ~r/needs at least 1685 graphemes/, fn ->
        SeedGenerator.validate_batch_grapheme_budget!(words.(337), [])
      end
    end
  end

  defp restore_env(module, nil), do: Application.delete_env(:language_app, module)
  defp restore_env(module, value), do: Application.put_env(:language_app, module, value)
end
