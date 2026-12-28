defmodule LanguageApp.AdminTest do
  use LanguageApp.DataCase

  alias LanguageApp.{Accounts, Admin, Library, Vocabulary}
  alias LanguageApp.TestWorker

  setup do
    %{user: user_fixture(%{username: "learner_one"})}
  end

  test "overview_stats returns headline counts", %{user: user} do
    story = story_fixture(%{status: "published", hsk_level: 2})
    story_fixture(%{status: "draft", hsk_level: 1})
    entry = dictionary_entry_fixture()

    {:ok, _} =
      Library.update_user_story_progress(user.id, story.id, %{percent_complete: 25.0})

    {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "known")
    Accounts.record_login(user)
    assert {:ok, _job} = %{"value" => 1} |> TestWorker.new() |> Oban.insert()

    stats = Admin.overview_stats()

    assert stats.total_users == 1
    assert stats.stories_total == 2
    assert stats.stories_published == 1
    assert stats.story_progress_rows == 1
    assert stats.word_progress_rows == 1
    assert stats.active_sessions == 0
    assert stats.jobs_total == 1
    assert stats.job_counts["available"] == 1
  end

  test "list_users_with_stats aggregates reading and vocabulary activity", %{user: user} do
    other = user_fixture(%{username: "learner_two"})
    story = story_fixture(%{status: "published", hsk_level: 1})
    entry = dictionary_entry_fixture()

    {:ok, _} =
      Library.update_user_story_progress(user.id, story.id, %{
        percent_complete: 100.0,
        completed_at: DateTime.utc_now()
      })

    {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "known")

    page = Admin.list_users_with_stats()
    rows = page.entries
    row = Enum.find(rows, &(&1.id == user.id))
    other_row = Enum.find(rows, &(&1.id == other.id))

    assert row.stories_started == 1
    assert row.stories_completed == 1
    assert row.words_saved == 1
    assert row.words_known == 1
    assert other_row.stories_started == 0
    assert other_row.words_saved == 0
    assert page.total_count == 2
    assert page.page == 1
    assert page.total_pages == 1
  end

  test "list_users_with_stats paginates and clamps out-of-range pages", %{user: _user} do
    for i <- 1..3, do: user_fixture(%{username: "paged_user_#{i}"})

    page1 = Admin.list_users_with_stats(page: 1, per_page: 2)
    page2 = Admin.list_users_with_stats(page: 2, per_page: 2)
    page99 = Admin.list_users_with_stats(page: 99, per_page: 2)
    fallback = Admin.list_users_with_stats(page: "bogus", per_page: 2)

    assert page1.total_count == 4
    assert page1.total_pages == 2
    assert length(page1.entries) == 2
    assert length(page2.entries) == 2
    assert page2.page == 2
    assert page99.page == 2
    assert fallback.page == 1

    assert page1.entries
           |> Enum.map(& &1.id)
           |> MapSet.new()
           |> MapSet.disjoint?(page2.entries |> Enum.map(& &1.id) |> MapSet.new())
  end

  test "get_user_detail includes account, reading, vocabulary, and settings", %{user: user} do
    story = story_fixture(%{status: "published", hsk_level: 3, title_en: "Test Story"})
    entry = dictionary_entry_fixture(%{simplified: "学习", pinyin: "xué xí"})

    {:ok, progress} =
      Library.update_user_story_progress(user.id, story.id, %{
        percent_complete: 50.0,
        completed_at: DateTime.utc_now()
      })

    {:ok, word} = Vocabulary.mark_word(user.id, entry.id, "learning")
    Accounts.record_login(user)

    detail = Admin.get_user_detail(user.id)

    assert detail.user.id == user.id
    assert %DateTime{} = detail.last_login_at
    assert detail.active_sessions == 0
    assert detail.stats.stories_started == 1
    assert detail.stats.stories_completed == 1
    assert detail.stats.words_saved == 1
    assert detail.stats.words_learning == 1
    assert [%{id: progress_id}] = detail.story_progress.entries
    assert progress_id == progress.id
    assert [%{id: word_id}] = detail.words.entries
    assert word_id == word.id
    assert detail.settings.theme == "light"

    assert Admin.get_user_detail(-1) == nil
  end

  test "get_user_detail paginates reading progress and vocabulary tables", %{user: user} do
    stories =
      for _ <- 1..3 do
        story_fixture(%{status: "published", hsk_level: 1})
      end

    entries = for _ <- 1..3, do: dictionary_entry_fixture()

    for story <- stories do
      {:ok, _} = Library.update_user_story_progress(user.id, story.id, %{percent_complete: 50.0})
    end

    for entry <- entries do
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
    end

    detail =
      Admin.get_user_detail(user.id, story_page: 2, word_page: 2, per_page: 2)

    assert detail.story_progress.page == 2
    assert detail.story_progress.total_count == 3
    assert detail.story_progress.total_pages == 2
    assert length(detail.story_progress.entries) == 1

    assert detail.words.page == 2
    assert detail.words.total_count == 3
    assert detail.words.total_pages == 2
    assert length(detail.words.entries) == 1

    assert detail.stats.stories_started == 3
    assert detail.stats.words_saved == 3
    assert detail.stats.words_learning == 3
  end
end
