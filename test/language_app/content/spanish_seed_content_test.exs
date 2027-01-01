defmodule LanguageApp.Content.SpanishSeedContentTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{
    Coverage,
    NumberAudio,
    SeedAssets,
    SeedManifest,
    SpanishImport,
    Validator,
    WordAudio
  }

  alias LanguageApp.Content.Tokenizer.Spanish, as: SpanishTokenizer
  alias LanguageApp.Library
  alias LanguageApp.Numbers

  defp local_path(key) do
    prefix = "es/seed/"

    relative =
      case String.replace_prefix(key, prefix, "") do
        ^key -> key
        rel -> rel
      end

    Path.join(SeedAssets.default_root("es"), relative)
  end

  test "Spanish fixture dictionary, stories, covers, and audio are complete and valid" do
    {:ok, rows, _total, _dups, _extra} = SpanishImport.prepare(SpanishImport.default_path())
    assert length(rows) == 549
    assert Enum.count(rows, &(length(&1.forms) > 0)) == 549

    words = SpanishImport.import_file!(SpanishImport.default_path())
    assert words.unique_entries == 549
    assert words.forms_upserted == 3_971
    assert words.count_by_level == %{1 => 211, 2 => 200, 3 => 65, 4 => 29, 5 => 29, 6 => 15}

    # Re-import is idempotent.
    again = SpanishImport.import_file!(SpanishImport.default_path())
    assert again.unique_entries == 549
    assert again.db_matched == 549

    # Every dictionary word has a committed standalone clip (pinned Elvira voice
    # is enforced by the generator script and WordAudio key formula).
    for row <- rows do
      key = WordAudio.key(row.simplified, row.pinyin, "es/seed")
      assert File.regular?(local_path(key)), "missing word clip for #{row.simplified}: #{key}"
    end

    # Every pre-generated Spanish number clip exists for the number games.
    number_texts = Numbers.pregen_texts("es")
    assert length(number_texts) == 369

    for text <- number_texts do
      key = NumberAudio.key(text, language: "es")
      assert File.regular?(local_path(key)), "missing number clip for #{text}: #{key}"
    end

    manifest = SeedManifest.load!(SeedManifest.default_path("es"))
    assert manifest["language"] == "es"
    assert manifest["story_count"] == 37

    assert manifest["stories_by_level"] == %{
             "1" => 7,
             "2" => 6,
             "3" => 6,
             "4" => 6,
             "5" => 6,
             "6" => 6
           }

    index = SpanishTokenizer.load_index()

    for story <- manifest["stories"] do
      validation =
        Validator.Spanish.validate(story, story["hsk_level"], index,
          language: "es",
          max_unknown_words: 0,
          max_missing_level_words: 0
        )

      assert validation.valid?, "#{story["slug"]}: #{inspect(validation.errors)}"

      cover_key = story["cover_image_url"]
      assert String.starts_with?(cover_key, "es/seed/covers/")
      assert File.regular?(local_path(cover_key))

      for chapter <- story["chapters"] do
        assert File.regular?(local_path(chapter["audio_url"]))

        for sentence <- chapter["sentences"] do
          assert File.regular?(local_path(sentence["audio_url"]))
          assert File.regular?(local_path(sentence["english_audio_url"]))
          assert sentence["audio_end_ms"] > sentence["audio_start_ms"]

          assert Enum.all?(sentence["tokens"], fn token ->
                   token["start_ms"] < token["end_ms"] and
                     token["char_start"] < token["char_end"]
                 end)
        end
      end

      lemmas =
        for chapter <- story["chapters"],
            sentence <- chapter["sentences"],
            token <- sentence["tokens"],
            into: MapSet.new() do
          token["dictionary_simplified"]
        end

      assert MapSet.new(Enum.map(story["word_audio"], & &1["simplified"])) == lemmas

      for word <- story["word_audio"] do
        assert String.starts_with?(word["audio_url"], "es/seed/audio/words/")
        assert File.regular?(local_path(word["audio_url"]))
      end
    end

    stats = SeedManifest.restore!(manifest)
    assert stats.stories == 37
    assert stats.chapters == 111
    assert stats.sentences == 573
    assert stats.tokens == 4_967

    assert length(Library.list_published_stories(nil, language: "es")) == 37
    assert Library.list_hsk_levels(language: "es") == [1, 2, 3, 4, 5, 6]
    assert Library.list_published_stories(nil, language: "zh") == []

    # Restore is idempotent and scoped to Spanish.
    skip_stats = SeedManifest.restore_missing!(manifest, language: "es")
    assert skip_stats.stories == 0
    assert skip_stats.skipped == 37
    assert length(Library.list_published_stories(nil, language: "es")) == 37
  end

  test "Spanish seed stories cover every dictionary entry at or below its CEFR level" do
    {:ok, rows, _total, _dups, _extra} = SpanishImport.prepare(SpanishImport.default_path())
    assert length(rows) == 549

    manifest = SeedManifest.load!(SeedManifest.default_path("es"))
    report = Coverage.analyze(manifest["stories"], rows)

    assert report.totals.total == 549
    assert report.totals.covered_by_level == 549
    assert report.totals.missing_by_level == 0

    assert Enum.all?(report.levels, fn {_level, stats} ->
             stats.missing_by_level == 0
           end)
  end
end
