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

  defp create_spanish_sentences(level, count, opts \\ []) do
    attrs =
      Map.merge(
        %{status: "published", hsk_level: level, language_code: "es"},
        Map.new(Keyword.get(opts, :story_attrs, %{}))
      )

    story = story_fixture(attrs)
    chapter = chapter_fixture(story)

    for index <- 1..count do
      suffix = System.unique_integer([:positive])
      spanish = "Hoy vamos al parque con #{suffix} amigos número #{index}."

      sentence_fixture(chapter, %{
        position: index,
        zh_text: spanish,
        pinyin: spanish,
        en_text: "Today we go to the park with friends #{suffix} number #{index}."
      })
    end
  end

  defp create_french_sentences(level, count, opts \\ []) do
    attrs =
      Map.merge(
        %{status: "published", hsk_level: level, language_code: "fr"},
        Map.new(Keyword.get(opts, :story_attrs, %{}))
      )

    story = story_fixture(attrs)
    chapter = chapter_fixture(story)

    for index <- 1..count do
      suffix = System.unique_integer([:positive])
      french = "Nous visitons le marché avec #{suffix} amis numéro #{index}."

      sentence_fixture(chapter, %{
        position: index,
        zh_text: french,
        pinyin: french,
        en_text: "We visit the market with friends #{suffix} number #{index}."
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

    test "excludes greetings and trivial short listening answers" do
      sentences = create_sentences(1, 10)
      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      excluded_texts = [
        "你好！",
        "谢谢。",
        "有。",
        "没有。",
        "谢谢妈妈。",
        "你好，我叫大卫。",
        "早上好！",
        "明天见！"
      ]

      excluded =
        Enum.map(excluded_texts, fn zh_text ->
          sentence_fixture(chapter, %{zh_text: zh_text, en_text: "Trivial response."})
        end)

      rounds = ListeningRounds.list_rounds(hsk_level: 1, seed: 42, limit: 50)
      round_ids = Enum.map(rounds, & &1.sentence.id)

      assert Enum.sort(round_ids) == sentences |> Enum.map(& &1.id) |> Enum.sort()
      Enum.each(excluded, fn sentence -> refute sentence.id in round_ids end)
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

    test "prefers unseen sentences and then the least recently seen ones" do
      sentences = create_sentences(1, 12)
      ids = Enum.map(sentences, & &1.id)

      [unseen_a, unseen_b, old, older, recent, newest | _] = ids

      last_seen = %{
        old => ~U[2026-01-01 10:00:00Z],
        older => ~U[2026-01-01 09:00:00Z],
        recent => ~U[2026-01-03 10:00:00Z],
        newest => ~U[2026-01-04 10:00:00Z]
      }

      rounds =
        ListeningRounds.list_rounds(
          hsk_level: 1,
          seed: 42,
          limit: 10,
          last_seen_by_sentence_id: last_seen
        )

      round_ids = Enum.map(rounds, & &1.sentence.id)
      assert length(round_ids) == 10

      seen_ids = Enum.filter(round_ids, &Map.has_key?(last_seen, &1))
      # Eight unseen sentences fill the first slots, then the two oldest seen.
      assert length(Enum.reject(round_ids, &Map.has_key?(last_seen, &1))) == 8
      assert seen_ids == [older, old]
      refute recent in round_ids
      refute newest in round_ids
      assert unseen_a in round_ids
      assert unseen_b in round_ids
    end

    test "ranks unseen and older sentences before truncating a large pool" do
      sentences = create_sentences(1, 400)
      unseen = Enum.take(sentences, 10)
      seen = Enum.drop(sentences, 10)
      last_seen = Map.new(seen, fn s -> {s.id, ~U[2026-01-01 10:00:00Z]} end)

      rounds =
        ListeningRounds.list_rounds(
          hsk_level: 1,
          seed: 42,
          limit: 10,
          last_seen_by_sentence_id: last_seen
        )

      ids = Enum.map(rounds, & &1.sentence.id)
      assert Enum.sort(ids) == Enum.sort(Enum.map(unseen, & &1.id))
    end

    test "keeps a recently practiced focus sentence ahead of unseen regular sentences" do
      sentences = create_sentences(1, 12)
      focus = Enum.at(sentences, 0)
      seen_at = ~U[2026-01-05 10:00:00Z]

      rounds =
        ListeningRounds.list_rounds(
          hsk_level: 1,
          seed: 7,
          limit: 10,
          focus_sentence_ids: [focus.id],
          last_seen_by_sentence_id: %{focus.id => seen_at}
        )

      round_ids = Enum.map(rounds, & &1.sentence.id)
      assert length(round_ids) == 10
      assert hd(round_ids) == focus.id
    end

    test "restores an exact sentence id snapshot order" do
      sentences = create_sentences(1, 12)
      snapshot = sentences |> Enum.take(10) |> Enum.reverse() |> Enum.map(& &1.id)

      rounds =
        ListeningRounds.list_rounds(
          hsk_level: 1,
          seed: 42,
          limit: 10,
          sentence_ids: snapshot
        )

      assert Enum.map(rounds, & &1.sentence.id) == snapshot

      assert Enum.map(rounds, & &1.question_key) ==
               Enum.map(Enum.with_index(sentences |> Enum.take(10)), fn {_s, i} ->
                 "#{i}-#{Enum.at(snapshot, i)}"
               end)
    end

    test "excludes non-focus sentence ids from the fill pool" do
      sentences = create_sentences(1, 15)
      focus_one = Enum.at(sentences, 0)
      excluded = Enum.take(sentences, 5) |> Enum.map(& &1.id)

      rounds =
        ListeningRounds.list_rounds(
          hsk_level: 1,
          seed: 42,
          limit: 10,
          focus_sentence_ids: [focus_one.id],
          exclude_sentence_ids: excluded
        )

      ids = Enum.map(rounds, & &1.sentence.id)
      assert length(ids) == 10
      assert hd(ids) == focus_one.id

      assert Enum.all?(Enum.drop(ids, 1), fn id -> id not in excluded end)
    end

    test "groups sentences by their individual HSK level rather than the story level" do
      sentences = create_sentences(1, 12)
      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      advanced =
        sentence_fixture(chapter, %{
          zh_text: "我和朋友去郊区的滑雪场滑雪。",
          pinyin: "Wǒ hé péngyou qù jiāoqū de huáxuěchǎng huáxuě.",
          en_text: "My friend and I go skiing at a ski resort in the suburbs."
        })

      token_fixture(advanced, %{
        position: 0,
        surface: "滑雪",
        pinyin: "huáxuě",
        hsk_level: 7,
        char_start: 0,
        char_end: 2
      })

      assert {:ok, %{hsk_level: 7}} = LanguageApp.Library.regrade_sentence_hsk_level(advanced.id)

      level_one_ids =
        ListeningRounds.list_rounds(hsk_level: 1, seed: 1, limit: 20)
        |> Enum.map(& &1.sentence.id)

      assert advanced.id not in level_one_ids
      assert Enum.sort(level_one_ids) == sentences |> Enum.map(& &1.id) |> Enum.sort()

      level_seven_ids =
        ListeningRounds.list_rounds(hsk_level: 7, seed: 1, limit: 20)
        |> Enum.map(& &1.sentence.id)

      assert advanced.id in level_seven_ids
    end

    test "regrade_all_sentence_hsk_levels recomputes stored sentence levels" do
      sentences = create_sentences(1, 11)
      advanced = List.last(sentences)

      token_fixture(advanced, %{
        position: 0,
        surface: "滑雪",
        pinyin: "huáxuě",
        hsk_level: 7,
        char_start: 0,
        char_end: 2
      })

      sentence = LanguageApp.Library.get_sentence(advanced.id)
      assert is_nil(sentence.hsk_level)

      summary = LanguageApp.Library.regrade_all_sentence_hsk_levels()
      assert summary.updated == 11
      assert summary.total == 11
      assert LanguageApp.Library.get_sentence(advanced.id).hsk_level == 7
      refute LanguageApp.Library.get_sentence(hd(sentences).id).hsk_level == 7
    end

    test "accepts string level and seed values" do
      create_sentences(1, 10)

      assert length(ListeningRounds.list_rounds(hsk_level: "1", seed: "77", limit: 10)) == 10
    end
  end

  describe "French support" do
    test "lists only French stories for the requested language and CEFR level" do
      french = create_french_sentences(1, 12)
      create_sentences(1, 12)
      create_french_sentences(2, 12)

      french_ids = Enum.map(french, & &1.id)
      rounds = ListeningRounds.list_rounds(language: "fr", hsk_level: 1, seed: 42, limit: 10)

      assert length(rounds) == 10
      assert Enum.all?(rounds, &(&1.sentence.zh_text =~ "Nous visitons le marché"))
      assert Enum.all?(rounds, &(&1.sentence.id in french_ids))

      zh_rounds = ListeningRounds.list_rounds(hsk_level: 1, seed: 42, limit: 10)
      assert Enum.all?(zh_rounds, &(&1.sentence.zh_text =~ "句子"))
      refute Enum.any?(zh_rounds, &(&1.sentence.id in french_ids))

      assert ListeningRounds.list_rounds(language: "fr", hsk_level: 7, seed: 42) == []
    end

    test "accepts CEFR level labels and string levels for French" do
      create_french_sentences(1, 10)

      assert length(ListeningRounds.list_rounds(language: "fr", hsk_level: "A1", seed: 7)) == 10
      assert length(ListeningRounds.list_rounds(language: "fr", hsk_level: "1", seed: 7)) == 10
    end

    test "excludes French greetings and short trivial utterances" do
      valid = create_french_sentences(1, 10)
      story = story_fixture(%{status: "published", hsk_level: 1, language_code: "fr"})
      chapter = chapter_fixture(story)

      excluded_texts = [
        "Bonjour.",
        "Bonsoir.",
        "Salut.",
        "Merci.",
        "Merci beaucoup.",
        "Au revoir.",
        "Bonne journée.",
        "Bonne nuit.",
        "De rien.",
        "Pardon.",
        "Désolé.",
        "Ça va ?",
        "Oui.",
        "Non.",
        "Comment allez-vous ?",
        "Je vais bien.",
        "Bonjour à tous."
      ]

      excluded =
        Enum.map(excluded_texts, fn text ->
          sentence_fixture(chapter, %{zh_text: text, pinyin: text, en_text: "Trivial response."})
        end)

      rounds = ListeningRounds.list_rounds(language: "fr", hsk_level: 1, seed: 42, limit: 50)
      round_ids = Enum.map(rounds, & &1.sentence.id)

      assert Enum.sort(round_ids) == valid |> Enum.map(& &1.id) |> Enum.sort()
      Enum.each(excluded, fn sentence -> refute sentence.id in round_ids end)
    end

    test "available_counts returns French CEFR levels and counts" do
      create_french_sentences(1, 10)
      create_french_sentences(2, 3)
      create_sentences(1, 5)

      fr_counts = ListeningRounds.available_counts("fr")
      assert Map.keys(fr_counts) |> Enum.sort() == Enum.to_list(1..6)
      assert fr_counts[1] == 10
      assert fr_counts[2] == 3
      assert fr_counts[3] == 0

      zh_counts = ListeningRounds.available_counts()
      assert Map.keys(zh_counts) |> Enum.sort() == Enum.to_list(1..9)
      assert zh_counts[1] == 5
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

      greeting_story = story_fixture(%{status: "published", hsk_level: 1})
      greeting_chapter = chapter_fixture(greeting_story)

      Enum.each(["你好！", "谢谢。", "有。", "你好，我叫大卫。"], fn zh_text ->
        sentence_fixture(greeting_chapter, %{zh_text: zh_text, en_text: "Trivial response."})
      end)

      counts = ListeningRounds.available_counts()

      assert Map.keys(counts) |> Enum.sort() == Enum.to_list(1..9)
      assert counts[1] == 10
      assert counts[2] == 3
      assert counts[3] == 0
      assert counts[4] == 0
    end
  end

  describe "Spanish support" do
    test "lists only Spanish stories for the requested language and CEFR level" do
      spanish = create_spanish_sentences(1, 12)
      create_sentences(1, 12)
      create_spanish_sentences(2, 12)

      spanish_ids = Enum.map(spanish, & &1.id)
      rounds = ListeningRounds.list_rounds(language: "es", hsk_level: 1, seed: 42, limit: 10)

      assert length(rounds) == 10
      assert Enum.all?(rounds, &(&1.sentence.zh_text =~ "Hoy vamos al parque"))
      assert Enum.all?(rounds, &(&1.sentence.id in spanish_ids))

      zh_rounds = ListeningRounds.list_rounds(hsk_level: 1, seed: 42, limit: 10)
      assert Enum.all?(zh_rounds, &(&1.sentence.zh_text =~ "句子"))
      refute Enum.any?(zh_rounds, &(&1.sentence.id in spanish_ids))

      assert ListeningRounds.list_rounds(language: "es", hsk_level: 7, seed: 42) == []
    end

    test "accepts CEFR level labels and string levels for Spanish" do
      create_spanish_sentences(1, 10)

      assert length(ListeningRounds.list_rounds(language: "es", hsk_level: "A1", seed: 7)) == 10
      assert length(ListeningRounds.list_rounds(language: "es", hsk_level: "1", seed: 7)) == 10
    end

    test "excludes Spanish greetings and short trivial utterances" do
      valid = create_spanish_sentences(1, 10)
      story = story_fixture(%{status: "published", hsk_level: 1, language_code: "es"})
      chapter = chapter_fixture(story)

      excluded_texts = [
        "Hola.",
        "Gracias.",
        "Adiós.",
        "Buenos días.",
        "Buenas tardes.",
        "Buenas noches.",
        "Por favor.",
        "De nada.",
        "Perdón.",
        "Lo siento.",
        "Sí.",
        "No.",
        "Hola a todos.",
        "Vivo aquí."
      ]

      excluded =
        Enum.map(excluded_texts, fn text ->
          sentence_fixture(chapter, %{zh_text: text, pinyin: text, en_text: "Trivial response."})
        end)

      rounds = ListeningRounds.list_rounds(language: "es", hsk_level: 1, seed: 42, limit: 50)
      round_ids = Enum.map(rounds, & &1.sentence.id)

      assert Enum.sort(round_ids) == valid |> Enum.map(& &1.id) |> Enum.sort()
      Enum.each(excluded, fn sentence -> refute sentence.id in round_ids end)
    end

    test "available_counts returns language-specific levels and counts" do
      create_spanish_sentences(1, 10)
      create_spanish_sentences(2, 3)
      create_sentences(1, 5)

      es_counts = ListeningRounds.available_counts("es")
      assert Map.keys(es_counts) |> Enum.sort() == Enum.to_list(1..6)
      assert es_counts[1] == 10
      assert es_counts[2] == 3
      assert es_counts[3] == 0

      zh_counts = ListeningRounds.available_counts()
      assert Map.keys(zh_counts) |> Enum.sort() == Enum.to_list(1..9)
      assert zh_counts[1] == 5

      ru_counts = ListeningRounds.available_counts("ru")
      assert Map.keys(ru_counts) |> Enum.sort() == Enum.to_list(1..6)
    end
  end
end
