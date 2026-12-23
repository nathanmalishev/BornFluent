defmodule LanguageApp.Library.ListeningRoundsTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Library.ListeningRounds

  defp create_sentences(level, count, opts \\ []) do
    attrs = Keyword.get(opts, :story_attrs, %{})
    story = story_fixture(Map.merge(%{status: "published", hsk_level: level}, attrs))
    chapter = chapter_fixture(story)

    for index <- 1..count do
      suffix = System.unique_integer([:positive])

      sentence_fixture(chapter, %{
        position: index,
        zh_text: "句子#{suffix}第#{index}句。",
        pinyin: "jù zi #{index}.",
        en_text: "Sentence #{suffix} number #{index}."
      })
    end
  end

  describe "list_rounds/1" do
    test "returns ten unique sentences from the selected HSK level" do
      create_sentences(1, 12)
      create_sentences(2, 12)

      rounds = ListeningRounds.list_rounds(hsk_level: 1, seed: 42, limit: 10)

      assert length(rounds) == 10
      assert Enum.map(rounds, & &1.sentence.id) |> Enum.uniq() |> length() == 10
      assert Enum.all?(rounds, &(&1.sentence.zh_text =~ "句子"))
      assert Enum.all?(rounds, &(&1.sentence.en_text =~ "Sentence"))

      assert Enum.map(rounds, & &1.question_key) ==
               Enum.map(Enum.with_index(rounds), fn {round, index} ->
                 "#{index}-#{round.sentence.id}"
               end)
    end

    test "is deterministic for a fixed seed and varies across seeds" do
      create_sentences(1, 20)

      first = ListeningRounds.list_rounds(hsk_level: 1, seed: 123, limit: 10)
      second = ListeningRounds.list_rounds(hsk_level: 1, seed: 123, limit: 10)
      other = ListeningRounds.list_rounds(hsk_level: 1, seed: 456, limit: 10)

      assert Enum.map(first, & &1.sentence.id) == Enum.map(second, & &1.sentence.id)
      assert Enum.map(first, & &1.question_key) == Enum.map(second, & &1.question_key)
      assert Enum.map(first, & &1.sentence.id) != Enum.map(other, & &1.sentence.id)
    end

    test "excludes drafts, custom stories, blank text, and other HSK levels" do
      create_sentences(1, 10, story_attrs: %{status: "draft"})
      create_sentences(1, 10, story_attrs: %{source: "custom"})
      create_sentences(2, 10)

      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)
      sentence_fixture(chapter, %{zh_text: "   ", en_text: "Blank Chinese."})
      sentence_fixture(chapter, %{zh_text: "空白英文。", en_text: "  "})
      sentence_fixture(chapter, %{zh_text: "", en_text: "Empty Chinese."})

      assert ListeningRounds.list_rounds(hsk_level: 1, seed: 1, limit: 10) == []
      assert length(ListeningRounds.list_rounds(hsk_level: 2, seed: 1, limit: 10)) == 10
    end

    test "returns fewer rounds when the corpus is sparse and handles invalid options" do
      create_sentences(1, 3)

      assert length(ListeningRounds.list_rounds(hsk_level: 1, seed: 5, limit: 10)) == 3
      assert ListeningRounds.list_rounds(hsk_level: 1, seed: 5, limit: 0) == []
      assert ListeningRounds.list_rounds(hsk_level: 99, seed: 5) == []
      assert ListeningRounds.list_rounds(seed: 5) == []
    end

    test "keeps a randomized pool of at most 200 sentences per HSK category" do
      create_sentences(1, 250)

      assert ListeningRounds.pool_limit() == 200

      pool =
        ListeningRounds.list_rounds(hsk_level: 1, seed: 11, limit: 500)

      assert length(pool) == 200
      assert pool |> Enum.map(& &1.sentence.id) |> Enum.uniq() |> length() == 200

      same_pool =
        ListeningRounds.list_rounds(hsk_level: 1, seed: 11, limit: 500)

      assert Enum.map(pool, & &1.sentence.id) == Enum.map(same_pool, & &1.sentence.id)

      rounds = ListeningRounds.list_rounds(hsk_level: 1, seed: 11, limit: 10)
      assert length(rounds) == 10

      assert Enum.map(rounds, & &1.sentence.id) ==
               pool |> Enum.map(& &1.sentence.id) |> Enum.take(10)
    end

    test "places focus sentence ids first and fills the rest deterministically" do
      sentences = create_sentences(1, 15)
      focus_one = Enum.at(sentences, 3)
      focus_two = Enum.at(sentences, 8)
      focus_ids = [focus_one.id, focus_two.id]

      rounds =
        ListeningRounds.list_rounds(
          hsk_level: 1,
          seed: 42,
          limit: 10,
          focus_sentence_ids: focus_ids
        )

      ids = Enum.map(rounds, & &1.sentence.id)
      assert Enum.take(ids, 2) == focus_ids
      assert length(ids) == 10
      assert length(Enum.uniq(ids)) == 10
      refute focus_one.id in Enum.drop(ids, 2)
      refute focus_two.id in Enum.drop(ids, 2)

      same =
        ListeningRounds.list_rounds(
          hsk_level: 1,
          seed: 42,
          limit: 10,
          focus_sentence_ids: focus_ids
        )

      assert Enum.map(same, & &1.sentence.id) == ids

      assert rounds |> Enum.map(& &1.question_key) ==
               Enum.map(Enum.with_index(rounds), fn {round, index} ->
                 "#{index}-#{round.sentence.id}"
               end)
    end

    test "ignores invalid or out-of-level focus sentence ids" do
      sentences = create_sentences(1, 12)
      other_level = create_sentences(2, 3)

      rounds =
        ListeningRounds.list_rounds(
          hsk_level: 1,
          seed: 11,
          limit: 10,
          focus_sentence_ids: [999_999, hd(other_level).id, Enum.at(sentences, 2).id]
        )

      ids = Enum.map(rounds, & &1.sentence.id)
      assert length(ids) == 10
      assert Enum.at(ids, 0) == Enum.at(sentences, 2).id
      refute Enum.at(other_level, 0).id in ids
    end

    test "accepts string level and seed values" do
      create_sentences(1, 10)

      assert length(ListeningRounds.list_rounds(hsk_level: "1", seed: "77", limit: 10)) == 10
    end
  end

  describe "available_counts/0" do
    test "counts usable published official sentences per HSK level" do
      create_sentences(1, 10)
      create_sentences(2, 3)
      create_sentences(3, 4, story_attrs: %{status: "draft"})
      create_sentences(4, 4, story_attrs: %{source: "custom"})

      story = story_fixture(%{status: "published", hsk_level: 2})
      chapter = chapter_fixture(story)
      sentence_fixture(chapter, %{zh_text: "  ", en_text: "Blank Chinese."})
      sentence_fixture(chapter, %{zh_text: " \t\n ", en_text: "Whitespace Chinese."})
      sentence_fixture(chapter, %{zh_text: "空白。", en_text: ""})
      sentence_fixture(chapter, %{zh_text: "空白英文。", en_text: " \n\t "})

      counts = ListeningRounds.available_counts()

      assert Map.keys(counts) |> Enum.sort() == Enum.to_list(1..9)
      assert counts[1] == 10
      assert counts[2] == 3
      assert counts[3] == 0
      assert counts[4] == 0
    end
  end
end
