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

    rows = Admin.list_users_with_stats()
    row = Enum.find(rows, &(&1.id == user.id))
    other_row = Enum.find(rows, &(&1.id == other.id))

    assert row.stories_started == 1
    assert row.stories_completed == 1
    assert row.words_saved == 1
    assert row.words_known == 1
    assert other_row.stories_started == 0
    assert other_row.words_saved == 0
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
    assert [%{id: progress_id}] = detail.story_progress
    assert progress_id == progress.id
    assert [%{id: word_id}] = detail.words
    assert word_id == word.id
    assert detail.settings.theme == "dark"

    assert Admin.get_user_detail(-1) == nil
  end

  test "list_oban_jobs filters by state and queue and supports retry/cancel" do
    assert {:ok, job} = %{"value" => 7} |> TestWorker.new() |> Oban.insert()

    assert [%{id: id}] = Admin.list_oban_jobs(state: "available", queue: "default")
    assert id == job.id
    assert Admin.list_oban_jobs(state: "completed") == []
    assert Admin.list_oban_jobs(queue: "content") == []
    assert Admin.list_oban_jobs(state: "bogus") |> Enum.map(& &1.id) == [job.id]

    assert :ok = Admin.cancel_oban_job(job.id)
    assert [%{state: "cancelled"}] = Admin.list_oban_jobs(state: "cancelled")

    assert :ok = Admin.retry_oban_job(job.id)
    assert [%{state: "available"}] = Admin.list_oban_jobs(state: "available")
  end
end
