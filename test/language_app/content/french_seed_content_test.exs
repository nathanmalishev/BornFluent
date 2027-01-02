defmodule LanguageApp.Content.FrenchSeedContentTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{
    FrenchImport,
    NumberAudio,
    SeedAssets,
    SeedManifest,
    Validator,
    WordAudio
  }

  alias LanguageApp.Content.Tokenizer.French, as: FrenchTokenizer
  alias LanguageApp.Library
  alias LanguageApp.Numbers

  defp local_path(key) do
    prefix = "fr/seed/"

    relative =
      case String.replace_prefix(key, prefix, "") do
        ^key -> key
        rel -> rel
      end

    Path.join(SeedAssets.default_root("fr"), relative)
  end

  test "French fixture dictionary, stories, covers, and audio are complete and valid" do
    {:ok, rows, _total, _dups, _extra} = FrenchImport.prepare(FrenchImport.default_path())
    assert length(rows) == 520
    assert Enum.count(rows, &(length(&1.forms) > 0)) == 520

    words = FrenchImport.import_file!(FrenchImport.default_path())
    assert words.unique_entries == 520
    assert words.forms_upserted == 4_685
    assert words.count_by_level == %{1 => 271, 2 => 71, 3 => 54, 4 => 33, 5 => 47, 6 => 44}

    # Re-import is idempotent.
    again = FrenchImport.import_file!(FrenchImport.default_path())
    assert again.unique_entries == 520
    assert again.db_matched == 520

    # Every dictionary word has a committed standalone clip generated with the
    # pinned French default female voice (fr-FR-DeniseNeural).
    for row <- rows do
      key = WordAudio.key(row.simplified, row.pinyin, "fr/seed")
      assert File.regular?(local_path(key)), "missing word clip for #{row.simplified}: #{key}"
    end

    # Every pre-generated French number clip exists for the number games.
    number_texts = Numbers.pregen_texts("fr")
    assert length(number_texts) == 369

    for text <- number_texts do
      key = NumberAudio.key(text, language: "fr")
      assert String.starts_with?(key, "fr/seed/audio/numbers/")
      assert File.regular?(local_path(key)), "missing number clip for #{text}: #{key}"
    end

    manifest = SeedManifest.load!(SeedManifest.default_path("fr"))
    assert manifest["language"] == "fr"
    assert manifest["story_count"] == 19

    assert manifest["stories_by_level"] == %{
             "1" => 4,
             "2" => 3,
             "3" => 3,
             "4" => 3,
             "5" => 3,
             "6" => 3
           }

    index = FrenchTokenizer.load_index()

    for story <- manifest["stories"] do
      validation =
        Validator.French.validate(story, story["hsk_level"], index,
          language: "fr",
          max_unknown_words: 0,
          max_missing_level_words: 0
        )

      assert validation.valid?, "#{story["slug"]}: #{inspect(validation.errors)}"

      cover_key = story["cover_image_url"]
      assert String.starts_with?(cover_key, "fr/seed/covers/")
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
        assert String.starts_with?(word["audio_url"], "fr/seed/audio/words/")
        assert File.regular?(local_path(word["audio_url"]))
      end
    end

    stats = SeedManifest.restore!(manifest)
    assert stats.stories == 19
    assert stats.chapters == 57
    assert stats.sentences == 285
    assert stats.tokens == 2_975

    assert length(Library.list_published_stories(nil, language: "fr")) == 19
    assert Library.list_hsk_levels(language: "fr") == [1, 2, 3, 4, 5, 6]
    assert Library.list_published_stories(nil, language: "zh") == []
    assert Library.list_published_stories(nil, language: "es") == []
    assert Library.list_published_stories(nil, language: "ru") == []

    # Restore is idempotent and scoped to French.
    skip_stats = SeedManifest.restore_missing!(manifest, language: "fr")
    assert skip_stats.stories == 0
    assert skip_stats.skipped == 19
    assert length(Library.list_published_stories(nil, language: "fr")) == 19
  end
end
