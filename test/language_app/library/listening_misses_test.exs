defmodule LanguageApp.Library.ListeningMissesTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Library.{ListeningMisses, UserListeningMiss}

  defp create_sentence(level, opts \\ []) do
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

  describe "record_result/4" do
    test "records misses with an incrementing count and clears on pass" do
      user = user_fixture()
      sentence = create_sentence(1)

      assert {:ok, miss} = ListeningMisses.record_result(user.id, sentence.id, 79)
      assert miss.miss_count == 1
      assert miss.last_score == 79

      assert {:ok, miss} = ListeningMisses.record_result(user.id, sentence.id, 40)
      assert miss.miss_count == 2
      assert miss.last_score == 40

      assert ListeningMisses.list_focus_sentence_ids(user.id, 1) == [sentence.id]
      assert ListeningMisses.missed_counts(user.id)[1] == 1

      assert {:ok, :cleared} = ListeningMisses.record_result(user.id, sentence.id, 80)
      assert ListeningMisses.list_focus_sentence_ids(user.id, 1) == []
      assert ListeningMisses.missed_counts(user.id)[1] == 0
      refute Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence.id)
    end

    test "keeps misses separate per user and HSK level" do
      user = user_fixture()
      other_user = user_fixture()
      level_one = create_sentence(1)
      level_two = create_sentence(2)

      ListeningMisses.record_result(user.id, level_one.id, 50)
      ListeningMisses.record_result(user.id, level_two.id, 50)

      assert [level_one.id] == ListeningMisses.list_focus_sentence_ids(user.id, 1)
      assert [level_two.id] == ListeningMisses.list_focus_sentence_ids(user.id, 2)
      assert ListeningMisses.list_focus_sentence_ids(other_user.id, 1) == []

      counts = ListeningMisses.missed_counts(user.id)
      assert counts[1] == 1
      assert counts[2] == 1
      assert counts[3] == 0
    end

    test "scopes miss counts and focus lists by language" do
      user = user_fixture()
      zh_sentence = create_sentence(1)
      ru_sentence = create_sentence(1, language_code: "ru")

      {:ok, _} = ListeningMisses.record_result(user.id, zh_sentence.id, 40)
      {:ok, _} = ListeningMisses.record_result(user.id, ru_sentence.id, 40)

      assert ListeningMisses.missed_counts(user.id, language: "zh")[1] == 1
      assert ListeningMisses.missed_counts(user.id, language: "ru")[1] == 1
      assert ListeningMisses.missed_counts(user.id)[1] == 2

      assert ListeningMisses.list_focus_sentence_ids(user.id, 1, 10, language: "zh") == [
               zh_sentence.id
             ]

      assert ListeningMisses.list_focus_sentence_ids(user.id, 1, 10, language: "ru") == [
               ru_sentence.id
             ]
    end

    test "overlapping failed grades preserve every increment" do
      user = user_fixture()
      sentence = create_sentence(1)

      results =
        1..3
        |> Task.async_stream(
          fn _ -> ListeningMisses.record_result(user.id, sentence.id, 50) end,
          max_concurrency: 3,
          timeout: 15_000
        )
        |> Enum.to_list()

      assert Enum.all?(results, fn
               {:ok, {:ok, %UserListeningMiss{}}} -> true
               _ -> false
             end)

      miss = Repo.get_by!(UserListeningMiss, user_id: user.id, sentence_id: sentence.id)
      assert miss.miss_count == 3
    end

    test "returns an error changeset for out-of-range scores" do
      user = user_fixture()
      sentence = create_sentence(1)

      assert {:error, %Ecto.Changeset{}} =
               ListeningMisses.record_result(user.id, sentence.id, 101)

      refute Repo.get_by(UserListeningMiss, user_id: user.id, sentence_id: sentence.id)
    end

    test "lists only unresolved misses from published official sentences" do
      user = user_fixture()
      eligible = create_sentence(1)
      draft = create_sentence(1, status: "draft")
      custom = create_sentence(1, source: "custom")

      ListeningMisses.record_result(user.id, eligible.id, 60)
      ListeningMisses.record_result(user.id, draft.id, 60)
      ListeningMisses.record_result(user.id, custom.id, 60)

      assert [eligible.id] == ListeningMisses.list_focus_sentence_ids(user.id, 1)
      assert ListeningMisses.missed_counts(user.id)[1] == 1
    end

    test "isolates French misses from Chinese, Spanish, and Russian and reports CEFR levels" do
      user = user_fixture()
      fr_sentence = create_sentence(6, language_code: "fr")
      zh_sentence = create_sentence(1, language_code: "zh")
      es_sentence = create_sentence(3, language_code: "es")
      ru_sentence = create_sentence(2, language_code: "ru")

      {:ok, _} = ListeningMisses.record_result(user.id, fr_sentence.id, 40)
      {:ok, _} = ListeningMisses.record_result(user.id, zh_sentence.id, 40)
      {:ok, _} = ListeningMisses.record_result(user.id, es_sentence.id, 40)
      {:ok, _} = ListeningMisses.record_result(user.id, ru_sentence.id, 40)

      fr_counts = ListeningMisses.missed_counts(user.id, language: "fr")
      assert Map.keys(fr_counts) |> Enum.sort() == Enum.to_list(1..6)
      assert fr_counts[6] == 1
      assert fr_counts[1] == 0

      zh_counts = ListeningMisses.missed_counts(user.id, language: "zh")
      assert Map.keys(zh_counts) |> Enum.sort() == Enum.to_list(1..9)
      assert zh_counts[1] == 1
      assert zh_counts[6] == 0

      es_counts = ListeningMisses.missed_counts(user.id, language: "es")
      assert es_counts[3] == 1
      assert es_counts[6] == 0

      assert ListeningMisses.list_focus_sentence_ids(user.id, 6, 10, language: "fr") == [
               fr_sentence.id
             ]

      assert ListeningMisses.list_focus_sentence_ids(user.id, 1, 10, language: "fr") == []

      assert ListeningMisses.list_focus_sentence_ids(user.id, 1, 10, language: "zh") == [
               zh_sentence.id
             ]

      assert ListeningMisses.list_focus_sentence_ids(user.id, 3, 10, language: "es") == [
               es_sentence.id
             ]

      assert ListeningMisses.list_focus_sentence_ids(user.id, 2, 10, language: "ru") == [
               ru_sentence.id
             ]
    end

    test "isolates Spanish misses from Chinese and Russian and reports CEFR levels" do
      user = user_fixture()
      es_sentence = create_sentence(6, language_code: "es")
      zh_sentence = create_sentence(1, language_code: "zh")
      ru_sentence = create_sentence(2, language_code: "ru")

      {:ok, _} = ListeningMisses.record_result(user.id, es_sentence.id, 40)
      {:ok, _} = ListeningMisses.record_result(user.id, zh_sentence.id, 40)
      {:ok, _} = ListeningMisses.record_result(user.id, ru_sentence.id, 40)

      es_counts = ListeningMisses.missed_counts(user.id, language: "es")
      assert Map.keys(es_counts) |> Enum.sort() == Enum.to_list(1..6)
      assert es_counts[6] == 1

      zh_counts = ListeningMisses.missed_counts(user.id, language: "zh")
      assert Map.keys(zh_counts) |> Enum.sort() == Enum.to_list(1..9)
      assert zh_counts[1] == 1
      assert zh_counts[6] == 0

      assert ListeningMisses.list_focus_sentence_ids(user.id, 6, 10, language: "es") == [
               es_sentence.id
             ]

      assert ListeningMisses.list_focus_sentence_ids(user.id, 1, 10, language: "es") == []

      assert ListeningMisses.list_focus_sentence_ids(user.id, 1, 10, language: "zh") == [
               zh_sentence.id
             ]

      assert ListeningMisses.list_focus_sentence_ids(user.id, 2, 10, language: "ru") == [
               ru_sentence.id
             ]
    end
  end
end
