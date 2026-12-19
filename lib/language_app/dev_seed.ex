defmodule LanguageApp.DevSeed do
  @moduledoc """
  Idempotent local-development seed data for fresh worktrees.

  The offline content seed (`priv/repo/seeds.exs`) already populates the HSK
  dictionary and all 18 published stories, but it intentionally creates no
  users. This module adds deterministic accounts and sample learner state for
  manual testing / browser verification without touching production.

  Accounts created:

    * `learner` / `password1234` - fresh, empty account (defaults, 150 credits)
    * `learner_active` / `password1234` - populated account with accepted
      custom-story terms, mixed vocabulary statuses (including due words),
      one story in progress, one completed story, and non-default settings.

  Re-running is safe and preserves manual changes: existing accounts keep
  their password (reported as `:unchanged`), existing settings/progress rows
  are left untouched, and only missing seed rows are inserted. Run through
  `mix dev.seed`, which refuses to run in production.
  """

  alias LanguageApp.{Accounts, Library, Release, Settings, Terms, Vocabulary}
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @password "password1234"

  @fresh_username "learner"
  @active_username "learner_active"

  @active_settings %{
    pinyin_mode: "full",
    show_english: true,
    tone_colors: true,
    theme: "warm",
    font_size: "large",
    playback_speed: 1.25,
    auto_scroll: false,
    continuous_reading: false,
    flashcard_mode: "both",
    shadow_reading: true,
    shadow_pause_seconds: 5.0
  }

  # Deterministic sample vocabulary. The first matching dictionary entry for
  # each simplified form is used; missing words are skipped gracefully.
  @vocabulary [
    {"谢谢", "known"},
    {"我们", "learning"},
    {"今天", "needs_practice"},
    {"学校", "known"},
    {"朋友", :review_good},
    {"老师", "saved"}
  ]

  @doc "Password used for the seeded development accounts."
  @spec default_password() :: String.t()
  def default_password, do: @password

  @doc "Usernames of the seeded development accounts."
  @spec usernames() :: [String.t()]
  def usernames, do: [@fresh_username, @active_username]

  @doc """
  Seeds development accounts and sample learner data.

  Options:

    * `:ensure_content` - when true (default), run `LanguageApp.Release.sync/0`
      first so the HSK dictionary and missing seed stories exist. Tests and
      callers that already created fixtures can pass `false`.

  Returns a summary map with `:accounts` (one map per account including
  `:username`, `:password`, `:status` `:created | :existing`, and seeded
  counts).
  """
  @spec seed!(keyword()) :: map()
  def seed!(opts \\ []) do
    if Keyword.get(opts, :ensure_content, true) do
      Release.sync()
    end

    accounts = [
      seed_account(@fresh_username, false),
      seed_account(@active_username, true)
    ]

    %{accounts: accounts}
  end

  defp seed_account(username, active?) do
    {user, status} = ensure_user(username)
    stats = if active?, do: seed_active_state(user), else: %{}
    password = if status == :created, do: @password, else: :unchanged

    Map.merge(%{username: user.username, password: password, status: status}, stats)
  end

  defp ensure_user(username) do
    case Accounts.get_user_by_username(username) do
      nil ->
        case Accounts.register_user(%{username: username, password: @password}) do
          {:ok, user} ->
            {user, :created}

          {:error, changeset} ->
            raise "could not create dev seed user #{username}: #{inspect(changeset.errors)}"
        end

      %{} = user ->
        {user, :existing}
    end
  end

  defp seed_active_state(user) do
    user = maybe_accept_terms(user)
    settings_inserted? = maybe_seed_settings(user)
    word_stats = seed_vocabulary(user)
    progress_stats = seed_story_progress(user)

    Map.merge(
      %{terms_accepted: true, settings_seeded: settings_inserted?},
      Map.merge(word_stats, progress_stats)
    )
  end

  defp maybe_accept_terms(user) do
    if Terms.user_accepted?(user) do
      user
    else
      case Accounts.accept_terms(user, Terms.current_version()) do
        {:ok, updated} -> updated
        {:error, changeset} -> raise "could not accept terms: #{inspect(changeset.errors)}"
      end
    end
  end

  defp maybe_seed_settings(user) do
    if Repo.get_by(LanguageApp.Settings.UserSettings, user_id: user.id) do
      false
    else
      case Settings.update_user_settings(user.id, @active_settings) do
        {:ok, _settings} -> true
        {:error, changeset} -> raise "could not seed settings: #{inspect(changeset.errors)}"
      end
    end
  end

  defp seed_vocabulary(user) do
    {seeded, skipped} =
      Enum.reduce(@vocabulary, {0, 0}, fn {simplified, status}, {seeded, skipped} ->
        case Vocabulary.get_dictionary_entry_by_simplified(simplified) do
          nil ->
            {seeded, skipped + 1}

          %DictionaryEntry{} = entry ->
            if Vocabulary.get_user_progress(user.id, entry.id) do
              {seeded, skipped}
            else
              result =
                case status do
                  :review_good -> Vocabulary.review_word(user.id, entry.id, :good)
                  status -> Vocabulary.mark_word(user.id, entry.id, status)
                end

              case result do
                {:ok, _progress} ->
                  {seeded + 1, skipped}

                {:error, changeset} ->
                  raise "could not seed word #{simplified}: #{inspect(changeset.errors)}"
              end
            end
        end
      end)

    %{words_seeded: seeded, words_skipped: skipped}
  end

  defp seed_story_progress(user) do
    stories =
      Library.list_published_stories()
      |> Enum.filter(&(length(&1.chapters) > 0))

    case stories do
      [] ->
        %{stories_scheduled: 0}

      [first | rest] ->
        in_progress_count = maybe_seed_in_progress(user, first)
        completed_count = maybe_seed_completed(user, List.first(rest) || first)
        %{stories_scheduled: in_progress_count + completed_count}
    end
  end

  defp maybe_seed_in_progress(user, story) do
    if Library.get_user_story_progress(user.id, story.id) do
      0
    else
      full = Library.get_story_with_content(story.id)
      chapter = Enum.at(full.chapters, min(1, length(full.chapters) - 1)) || hd(full.chapters)
      sentence = chapter.sentences |> List.first()

      attrs = %{
        chapter_id: chapter.id,
        sentence_id: sentence && sentence.id,
        percent_complete: 35.0
      }

      case Library.update_user_story_progress(user.id, story.id, attrs) do
        {:ok, _progress} -> 1
        {:error, changeset} -> raise "could not seed story progress: #{inspect(changeset.errors)}"
      end
    end
  end

  defp maybe_seed_completed(user, story) do
    if Library.get_user_story_progress(user.id, story.id) do
      0
    else
      full = Library.get_story_with_content(story.id)
      chapter = List.last(full.chapters)
      sentence = chapter && List.last(chapter.sentences)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      attrs = %{
        chapter_id: chapter && chapter.id,
        sentence_id: sentence && sentence.id,
        percent_complete: 100.0,
        completed_at: now,
        last_read_at: now
      }

      case Library.update_user_story_progress(user.id, story.id, attrs) do
        {:ok, _progress} ->
          1

        {:error, changeset} ->
          raise "could not seed completed story: #{inspect(changeset.errors)}"
      end
    end
  end
end
