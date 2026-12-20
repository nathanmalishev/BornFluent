defmodule LanguageApp.Vocabulary.SentenceRoundsTest do
  use LanguageApp.DataCase

  alias LanguageApp.Vocabulary.SentenceRounds
  alias LanguageApp.Vocabulary.TonePairs

  describe "list_rounds/1" do
    test "blanks a sentence token and swaps in a same-sound, different-tone dictionary word" do
      book =
        dictionary_entry_fixture(%{
          simplified: "书",
          pinyin: "shū",
          definitions: ["book"],
          hsk_level: 1
        })

      tree =
        dictionary_entry_fixture(%{
          simplified: "树",
          pinyin: "shù",
          definitions: ["tree"],
          hsk_level: 1
        })

      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter, %{zh_text: "书。", pinyin: "shū.", en_text: "Book."})
      token_fixture(sentence, token_attrs(book, "书", 0, 0, 1))

      assert [round] = SentenceRounds.list_rounds(hsk_level: 1, seed: 1)
      assert round.sentence.id == sentence.id
      assert round.question_key =~ "#{sentence.id}-"
      assert [blank] = round.blanks

      assert blank.token_position == 0
      assert blank.entry.id == book.id
      assert MapSet.new(Enum.map(blank.options, & &1.id)) == MapSet.new([book.id, tree.id])

      assert Enum.map(blank.options, & &1.simplified) |> MapSet.new() ==
               MapSet.new(["书", "树"])

      assert Enum.all?(blank.options, fn option ->
               TonePairs.base_pinyin(option.pinyin) == "shu"
             end)

      refute TonePairs.tone_signature(book.pinyin) == TonePairs.tone_signature(tree.pinyin)
    end

    test "uses only published non-custom stories at the requested HSK level" do
      book = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "树", pinyin: "shù", hsk_level: 1})

      published = story_fixture(%{status: "published", hsk_level: 1})
      published_chapter = chapter_fixture(published)

      published_sentence =
        sentence_fixture(published_chapter, %{zh_text: "书。", pinyin: "shū."})

      token_fixture(published_sentence, token_attrs(book, "书", 0, 0, 1))

      draft = story_fixture(%{status: "draft", hsk_level: 1})
      draft_chapter = chapter_fixture(draft)
      draft_sentence = sentence_fixture(draft_chapter, %{zh_text: "书。"})
      token_fixture(draft_sentence, token_attrs(book, "书", 0, 0, 1))

      custom = story_fixture(%{status: "published", hsk_level: 1, source: "custom"})
      custom_chapter = chapter_fixture(custom)
      custom_sentence = sentence_fixture(custom_chapter, %{zh_text: "书。"})
      token_fixture(custom_sentence, token_attrs(book, "书", 0, 0, 1))

      other_level = story_fixture(%{status: "published", hsk_level: 2})
      other_level_chapter = chapter_fixture(other_level)
      other_level_sentence = sentence_fixture(other_level_chapter, %{zh_text: "书。"})
      token_fixture(other_level_sentence, token_attrs(book, "书", 0, 0, 1))

      assert [round] = SentenceRounds.list_rounds(hsk_level: 1, seed: 1)
      assert round.sentence.id == published_sentence.id
    end

    test "skips sentences with no token that has a tone contrast in the dictionary" do
      cat = dictionary_entry_fixture(%{simplified: "猫", pinyin: "māo", hsk_level: 1})
      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter, %{zh_text: "猫。", pinyin: "māo."})
      token_fixture(sentence, token_attrs(cat, "猫", 0, 0, 1))

      unlinked = sentence_fixture(chapter, %{zh_text: "喵。", pinyin: "miāo."})
      token_fixture(unlinked, %{surface: "喵", pinyin: "miāo", char_start: 0, char_end: 1})

      assert SentenceRounds.list_rounds(hsk_level: 1, seed: 1) == []
    end

    test "returns the same rounds, blanks, and option order for the same seed" do
      book = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "树", pinyin: "shù", hsk_level: 1})
      mother = dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ", hsk_level: 1})

      first_sentence = create_sentence_with_tokens([{book, "书", 0}, {mother, "妈", 1}])
      second_sentence = create_sentence_with_tokens([{book, "书", 0}, {mother, "妈", 1}])

      first = SentenceRounds.list_rounds(hsk_level: 1, seed: 42)
      second = SentenceRounds.list_rounds(hsk_level: 1, seed: 42)

      stamp = fn rounds ->
        Enum.map(rounds, fn round ->
          {round.sentence.id,
           Enum.map(round.blanks, fn blank ->
             {blank.index, blank.token_position, blank.entry.id, Enum.map(blank.options, & &1.id)}
           end)}
        end)
      end

      assert stamp.(first) == stamp.(second)

      assert MapSet.new(Enum.map(first, & &1.sentence.id)) ==
               MapSet.new([first_sentence.id, second_sentence.id])
    end

    test "can ask for one or two missing words" do
      book = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "树", pinyin: "shù", hsk_level: 1})
      mother = dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ", hsk_level: 1})

      create_sentence_with_tokens([{book, "书", 0}, {mother, "妈", 1}])

      blank_counts =
        for seed <- 1..20,
            round <- SentenceRounds.list_rounds(hsk_level: 1, seed: seed),
            do: length(round.blanks)

      assert 1 in blank_counts
      assert 2 in blank_counts
      assert Enum.all?(blank_counts, &(&1 in [1, 2]))
    end

    test "uses sentence-context pronunciation for polyphonic blanks" do
      huan =
        dictionary_entry_fixture(%{
          simplified: "还",
          pinyin: "huán",
          definitions: ["return"],
          hsk_level: 1
        })

      sea =
        dictionary_entry_fixture(%{
          simplified: "海",
          pinyin: "hǎi",
          definitions: ["sea"],
          hsk_level: 1
        })

      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "我还来。",
          pinyin: "wǒ hái lái.",
          en_text: "I still come."
        })

      token_fixture(
        sentence,
        token_attrs(huan, "还", 0, 1, 2)
      )

      assert [round] = SentenceRounds.list_rounds(hsk_level: 1, seed: 1)
      assert [blank] = round.blanks
      assert blank.entry.id == huan.id
      assert blank.entry.pinyin == "hái"

      assert Enum.all?(blank.options, fn option ->
               TonePairs.base_pinyin(option.pinyin) == "hai"
             end)

      assert Enum.any?(blank.options, &(&1.id == sea.id))
      refute Enum.any?(blank.options, &(TonePairs.base_pinyin(&1.pinyin) == "huan"))
    end

    test "excludes ambiguous tokens when sentence pinyin cannot be resolved" do
      huan = dictionary_entry_fixture(%{simplified: "还", pinyin: "huán", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "海", pinyin: "hǎi", hsk_level: 1})
      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "我还来。",
          pinyin: "invalid pinyin mismatch"
        })

      token_fixture(sentence, token_attrs(huan, "还", 0, 1, 2))

      assert SentenceRounds.list_rounds(hsk_level: 1, seed: 1) == []
    end

    test "respects the limit and returns no rounds for an empty set" do
      book = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "树", pinyin: "shù", hsk_level: 1})

      for _ <- 1..3 do
        create_sentence_with_tokens([{book, "书", 0}])
      end

      assert length(SentenceRounds.list_rounds(hsk_level: 1, seed: 1, limit: 2)) == 2
      assert SentenceRounds.list_rounds(hsk_level: 3, seed: 1) == []
      assert SentenceRounds.list_rounds(hsk_level: 1, seed: 1, limit: 0) == []
    end
  end

  defp create_sentence_with_tokens(token_specs) do
    story = story_fixture(%{status: "published", hsk_level: 1})
    chapter = chapter_fixture(story)

    zh_text =
      token_specs
      |> Enum.sort_by(fn {_entry, _surface, position} -> position end)
      |> Enum.map_join("", fn {_entry, surface, _position} -> surface end)

    pinyin =
      token_specs
      |> Enum.sort_by(fn {_entry, _surface, position} -> position end)
      |> Enum.map_join(" ", fn {entry, _surface, _position} -> entry.pinyin end)

    sentence = sentence_fixture(chapter, %{zh_text: zh_text, pinyin: pinyin <> "."})

    token_specs
    |> Enum.sort_by(fn {_entry, _surface, position} -> position end)
    |> Enum.with_index()
    |> Enum.each(fn {{entry, surface, token_position}, index} ->
      char_start =
        if index == 0,
          do: 0,
          else:
            Enum.sum(
              Enum.map(Enum.take(token_specs, index), fn {_, s, _} -> String.length(s) end)
            )

      token_fixture(
        sentence,
        token_attrs(
          entry,
          surface,
          token_position,
          char_start,
          char_start + String.length(surface)
        )
      )
    end)

    sentence
  end

  defp token_attrs(entry, surface, position, char_start, char_end) do
    %{
      position: position,
      surface: surface,
      pinyin: entry.pinyin,
      dictionary_entry_id: entry.id,
      hsk_level: entry.hsk_level,
      char_start: char_start,
      char_end: char_end
    }
  end
end
