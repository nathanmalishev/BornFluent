defmodule LanguageApp.Library.ListeningHistoryTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Library.{ListeningHistory, UserListeningHistory}

  defp create_sentence(level \\ 1, opts \\ []) do
    story =
      story_fixture(
        Map.merge(%{status: "published", hsk_level: level, source: "seed"}, Map.new(opts))
      )

    chapter = chapter_fixture(story)

    sentence_fixture(chapter, %{
      zh_text: "听力句子#{System.unique_integer([:positive])}。",
      pinyin: "tīng lì jù zi.",
      en_text: "Listening sentence #{System.unique_integer([:positive])}."
    })
  end

  describe "record_seen/3" do
    test "inserts and updates last_listened_at with an incrementing attempt count" do
      user = user_fixture()
      sentence = create_sentence()
      t1 = ~U[2026-01-01 10:00:00Z]
      t2 = ~U[2026-01-01 11:00:00Z]

      assert {:ok, first} = ListeningHistory.record_seen(user.id, sentence.id, now: t1)
      assert first.attempt_count == 1
      assert first.last_listened_at == t1

      assert {:ok, second} = ListeningHistory.record_seen(user.id, sentence.id, now: t2)
      assert second.attempt_count == 2
      assert second.last_listened_at == t2

      assert ListeningHistory.last_seen_by_sentence_id(user.id) == %{sentence.id => t2}

      assert ListeningHistory.last_seen_by_sentence_id(user.id, 1) == %{sentence.id => t2}

      assert Enum.count(Repo.all(UserListeningHistory), &(&1.user_id == user.id)) == 1
    end

    test "increments attempt_count atomically for concurrent writes" do
      user = user_fixture()
      sentence = create_sentence()
      t1 = ~U[2026-01-01 10:00:00Z]
      t2 = ~U[2026-01-01 11:00:00Z]

      assert {:ok, first} = ListeningHistory.record_seen(user.id, sentence.id, now: t1)
      assert first.attempt_count == 1

      results =
        1..2
        |> Task.async_stream(
          fn _ -> ListeningHistory.record_seen(user.id, sentence.id, now: t2) end,
          timeout: :infinity
        )
        |> Enum.map(fn {:ok, result} -> result end)

      assert Enum.all?(
               results,
               &(match?({:ok, %{attempt_count: 2, last_listened_at: ^t2}}, &1) or
                   match?({:ok, %{attempt_count: 3, last_listened_at: ^t2}}, &1))
             )

      history = Repo.get_by!(UserListeningHistory, user_id: user.id, sentence_id: sentence.id)
      assert history.attempt_count == 3
      assert history.last_listened_at == t2
    end

    test "keeps history separate per user and filters by HSK level" do
      user = user_fixture()
      other_user = user_fixture()
      level_one = create_sentence(1)
      level_two = create_sentence(2)

      t1 = ~U[2026-01-01 10:00:00Z]
      t2 = ~U[2026-01-02 10:00:00Z]

      ListeningHistory.record_seen(user.id, level_one.id, now: t1)
      ListeningHistory.record_seen(user.id, level_two.id, now: t2)
      ListeningHistory.record_seen(other_user.id, level_one.id, now: t2)

      level_one_history = ListeningHistory.last_seen_by_sentence_id(user.id, 1)
      assert level_one_history == %{level_one.id => t1}
      refute Map.has_key?(level_one_history, level_two.id)

      assert ListeningHistory.last_seen_by_sentence_id(user.id, 2) == %{level_two.id => t2}
      assert ListeningHistory.last_seen_by_sentence_id(user.id) |> map_size() == 2
      assert ListeningHistory.last_seen_by_sentence_id(other_user.id, 1) == %{level_one.id => t2}
    end

    test "filters recency by language so French does not mix with Chinese, Spanish, or Russian" do
      user = user_fixture()
      fr_sentence = create_sentence(1, language_code: "fr")
      zh_sentence = create_sentence(1, language_code: "zh")
      es_sentence = create_sentence(1, language_code: "es")
      ru_sentence = create_sentence(2, language_code: "ru")

      t1 = ~U[2026-01-01 10:00:00Z]
      t2 = ~U[2026-01-02 10:00:00Z]
      t3 = ~U[2026-01-03 10:00:00Z]
      t4 = ~U[2026-01-04 10:00:00Z]

      ListeningHistory.record_seen(user.id, fr_sentence.id, now: t1)
      ListeningHistory.record_seen(user.id, zh_sentence.id, now: t2)
      ListeningHistory.record_seen(user.id, es_sentence.id, now: t3)
      ListeningHistory.record_seen(user.id, ru_sentence.id, now: t4)

      assert ListeningHistory.last_seen_by_sentence_id(user.id, 1, language: "fr") == %{
               fr_sentence.id => t1
             }

      assert ListeningHistory.last_seen_by_sentence_id(user.id, 1, language: "zh") == %{
               zh_sentence.id => t2
             }

      assert ListeningHistory.last_seen_by_sentence_id(user.id, 1, language: "es") == %{
               es_sentence.id => t3
             }

      assert ListeningHistory.last_seen_by_sentence_id(user.id, 2, language: "ru") == %{
               ru_sentence.id => t4
             }

      assert map_size(ListeningHistory.last_seen_by_sentence_id(user.id, 1)) == 3
    end

    test "filters recency by language so Spanish does not mix with Chinese or Russian" do
      user = user_fixture()
      es_sentence = create_sentence(1, language_code: "es")
      zh_sentence = create_sentence(1, language_code: "zh")
      ru_sentence = create_sentence(2, language_code: "ru")

      t1 = ~U[2026-01-01 10:00:00Z]
      t2 = ~U[2026-01-02 10:00:00Z]
      t3 = ~U[2026-01-03 10:00:00Z]

      ListeningHistory.record_seen(user.id, es_sentence.id, now: t1)
      ListeningHistory.record_seen(user.id, zh_sentence.id, now: t2)
      ListeningHistory.record_seen(user.id, ru_sentence.id, now: t3)

      assert ListeningHistory.last_seen_by_sentence_id(user.id, 1, language: "es") == %{
               es_sentence.id => t1
             }

      assert ListeningHistory.last_seen_by_sentence_id(user.id, 1, language: "zh") == %{
               zh_sentence.id => t2
             }

      assert ListeningHistory.last_seen_by_sentence_id(user.id, 2, language: "ru") == %{
               ru_sentence.id => t3
             }

      assert map_size(ListeningHistory.last_seen_by_sentence_id(user.id, 1)) == 2
    end
  end
end
