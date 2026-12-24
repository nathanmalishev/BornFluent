defmodule LanguageApp.DevSeed do
  @moduledoc """
  Idempotent local-development seed data for fresh worktrees.

  The offline content seed (`priv/repo/seeds.exs`) already populates the HSK
  dictionary and all published stories, but it intentionally creates no
  users. This module adds deterministic accounts and sample learner state for
  manual testing / browser verification without touching production.

  Accounts created (all use password `password1234`):

    * `learner` - fresh, empty account (defaults, 150 credits)
    * `learner_active` - populated account with accepted custom-story terms,
      mixed vocabulary statuses (including due words), one story in progress,
      one completed story, and non-default settings.
    * `demo` - mobile-API/contract demo account with default settings (no
      settings row), accepted terms, 150 credits, the six sample word statuses
      with deterministic due timestamps, and reading progress for manifest
      stories 1 (`seed/covers/authored-hsk1-01.svg`) and 2
      (`seed/covers/authored-hsk1-02.svg`).
    * `demo_writer` - author of the seeded published community story (a
      complete custom story/request tree referencing committed seed media).

  Re-running is safe and preserves manual changes: existing accounts keep
  their password (reported as `:unchanged`), existing settings/progress rows
  are left untouched, and only missing seed rows are inserted. Seeding is
  allowed only in dev/test (the module itself refuses to run in production in
  addition to `mix dev.seed`).
  """

  import Ecto.Query

  alias LanguageApp.{Accounts, CustomStories, Library, Release, Settings, Terms, Vocabulary}
  alias LanguageApp.Content.Speech
  alias LanguageApp.Library.Story
  alias LanguageApp.Repo
  alias LanguageApp.Settings.UserSettings
  alias LanguageApp.Vocabulary.{DictionaryEntry, UserWordProgress}

  @password "password1234"

  @fresh_username "learner"
  @active_username "learner_active"
  @demo_username "demo"
  @writer_username "demo_writer"

  @active_settings %{
    pinyin_mode: "full",
    show_english: true,
    tone_colors: true,
    theme: "warm",
    font_size: "large",
    playback_speed: 1.25,
    auto_scroll: false,
    continuous_reading: true,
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

  @demo_story1_cover "seed/covers/authored-hsk1-01.svg"
  @demo_story2_cover "seed/covers/authored-hsk1-02.svg"

  @community_title_zh "谢谢老师"
  @community_title_en "Thank You, Teacher"
  @community_cover "seed/covers/authored-hsk1-01.svg"
  @community_chapter_audio "seed/audio/authored-hsk1-01/chapter-1.mp3"
  @community_sentence_audio "seed/audio/authored-hsk1-01/chapter-1/sentence-1.mp3"
  @community_sentence_en_audio "seed/audio/authored-hsk1-01/chapter-1/sentence-1-en.mp3"

  @doc "Password used for the seeded development accounts."
  @spec default_password() :: String.t()
  def default_password, do: @password

  @doc "Usernames of the seeded development accounts."
  @spec usernames() :: [String.t()]
  def usernames, do: [@fresh_username, @active_username, @demo_username, @writer_username]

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
    if not dev_or_test?() do
      raise "DevSeed.seed!/1 is for local development/test only and refuses to run in production"
    end

    if Keyword.get(opts, :ensure_content, true) do
      Release.sync()
    end

    accounts = [
      seed_account(@fresh_username, :fresh),
      seed_account(@active_username, :active),
      seed_account(@demo_username, :demo),
      seed_account(@writer_username, :writer)
    ]

    community_seeded = maybe_seed_community_story()

    accounts =
      Enum.map(accounts, fn
        %{username: @writer_username} = account ->
          Map.put(account, :community_story_seeded, community_seeded)

        account ->
          account
      end)

    %{accounts: accounts, community_story_seeded: community_seeded}
  end

  defp dev_or_test? do
    Code.ensure_loaded?(Mix) and function_exported?(Mix, :env, 0) and
      Mix.env() in [:dev, :test]
  end

  defp seed_account(username, kind) do
    {user, status} = ensure_user(username)

    stats =
      case kind do
        :fresh ->
          %{}

        :active ->
          seed_active_state(user)

        :demo ->
          seed_demo_state(user)

        :writer ->
          seed_writer_state(user)
      end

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
    word_stats = seed_vocabulary(user, past_due: false)
    progress_stats = seed_active_story_progress(user)

    Map.merge(
      %{terms_accepted: true, settings_seeded: settings_inserted?},
      Map.merge(word_stats, progress_stats)
    )
  end

  defp seed_demo_state(user) do
    user = maybe_accept_terms(user)
    word_stats = seed_vocabulary(user, past_due: true)
    progress_stats = seed_demo_story_progress(user)

    Map.merge(
      %{terms_accepted: true, settings_seeded: false},
      Map.merge(word_stats, progress_stats)
    )
  end

  defp seed_writer_state(user) do
    _ = maybe_accept_terms(user)
    %{terms_accepted: true}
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
    if Repo.get_by(UserSettings, user_id: user.id) do
      false
    else
      case Settings.update_user_settings(user.id, @active_settings) do
        {:ok, _settings} -> true
        {:error, changeset} -> raise "could not seed settings: #{inspect(changeset.errors)}"
      end
    end
  end

  defp seed_vocabulary(user, opts) do
    past_due? = Keyword.get(opts, :past_due, false)
    past = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(-3600, :second)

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
                {:ok, progress} ->
                  maybe_backdate_due(progress, status, past_due?, past)
                  {seeded + 1, skipped}

                {:error, changeset} ->
                  raise "could not seed word #{simplified}: #{inspect(changeset.errors)}"
              end
            end
        end
      end)

    %{words_seeded: seeded, words_skipped: skipped}
  end

  defp maybe_backdate_due(progress, status, true, past)
       when status in ["learning", "needs_practice"] do
    Repo.update_all(
      from(p in UserWordProgress, where: p.id == ^progress.id),
      set: [due_at: past]
    )
  end

  defp maybe_backdate_due(_progress, _status, _past_due?, _past), do: :ok

  ## Story progress (learner_active keeps query-order fallback; demo targets manifest stories 1/2)

  defp seed_active_story_progress(user) do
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

  defp seed_demo_story_progress(user) do
    story1 = find_seed_story_by_cover(@demo_story1_cover)
    story2 = find_seed_story_by_cover(@demo_story2_cover)

    in_progress_count = if story1, do: maybe_seed_demo_in_progress(user, story1), else: 0
    completed_count = if story2, do: maybe_seed_demo_completed(user, story2), else: 0

    %{stories_scheduled: in_progress_count + completed_count}
  end

  defp find_seed_story_by_cover(cover_key) do
    Repo.get_by(Story, source: "seed", cover_image_url: cover_key, status: "published")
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

  defp maybe_seed_demo_in_progress(user, story) do
    if Library.get_user_story_progress(user.id, story.id) do
      0
    else
      case Library.get_story_with_content(story.id) do
        nil ->
          0

        %{chapters: []} ->
          0

        full ->
          chapter = Enum.at(full.chapters, min(1, length(full.chapters) - 1)) || hd(full.chapters)
          sentence = chapter.sentences |> List.first()

          last_read_at =
            DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(-2 * 3600, :second)

          attrs = %{
            chapter_id: chapter.id,
            sentence_id: sentence && sentence.id,
            percent_complete: 35.0,
            last_read_at: last_read_at,
            completed_at: nil
          }

          case Library.update_user_story_progress(user.id, story.id, attrs) do
            {:ok, _progress} ->
              1

            {:error, changeset} ->
              raise "could not seed demo story progress: #{inspect(changeset.errors)}"
          end
      end
    end
  end

  defp maybe_seed_demo_completed(user, story) do
    if Library.get_user_story_progress(user.id, story.id) do
      0
    else
      case Library.get_story_with_content(story.id) do
        nil ->
          0

        %{chapters: []} ->
          0

        full ->
          chapter = List.last(full.chapters)
          sentence = chapter && List.last(chapter.sentences)

          yesterday =
            DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(-86_400, :second)

          attrs = %{
            chapter_id: chapter && chapter.id,
            sentence_id: sentence && sentence.id,
            percent_complete: 100.0,
            completed_at: yesterday,
            last_read_at: yesterday
          }

          case Library.update_user_story_progress(user.id, story.id, attrs) do
            {:ok, _progress} ->
              1

            {:error, changeset} ->
              raise "could not seed demo completed story: #{inspect(changeset.errors)}"
          end
      end
    end
  end

  ## Community story

  defp maybe_seed_community_story do
    with %{} = writer <- Accounts.get_user_by_username(@writer_username) do
      existing =
        Repo.get_by(Story,
          source: "custom",
          author_id: writer.id,
          title_zh: @community_title_zh
        )

      case existing do
        %Story{} ->
          0

        nil ->
          create_community_story(writer)
      end
    else
      _ -> 0
    end
  end

  defp create_community_story(writer) do
    writer = maybe_accept_terms(writer)

    entry_xie =
      Vocabulary.get_dictionary_entry_by_simplified("谢谢", "xièxie") ||
        Vocabulary.get_dictionary_entry_by_simplified("谢谢")

    entry_lao =
      Vocabulary.get_dictionary_entry_by_simplified("老师", "lǎoshī") ||
        Vocabulary.get_dictionary_entry_by_simplified("老师")

    if is_nil(entry_xie) or is_nil(entry_lao) do
      0
    else
      {:ok, request} =
        CustomStories.create_request(
          writer.id,
          %{
            "kind" => "word_list",
            "format" => "story",
            "title" => @community_title_zh,
            "word_list" => "谢谢 老师",
            "hsk_level" => 1,
            "vocab_preference" => "level",
            "voice" => Speech.default_voice(),
            "max_story_tokens" => 90
          },
          enqueue_fun: fn _request -> :ok end
        )

      {:ok, story} =
        Library.system_create_story(%{
          title_zh: @community_title_zh,
          title_en: @community_title_en,
          description: "A short community story for mobile app demos.",
          hsk_level: 1,
          cover_image_url: @community_cover,
          status: "draft",
          source: "custom",
          verification_status: "passed",
          author_id: writer.id,
          cast: %{
            "characters" => ["老师", "学生"],
            "genders" => %{"narrator" => "female"},
            "voices" => %{"narrator" => Speech.default_voice()}
          }
        })

      {:ok, chapter} =
        Library.create_chapter(story.id, %{
          position: 0,
          title_zh: "谢谢老师",
          title_en: "Thank You, Teacher",
          audio_url: @community_chapter_audio,
          audio_duration_ms: 36_144
        })

      {:ok, sentence} =
        Library.create_sentence(chapter.id, %{
          position: 0,
          hsk_level: 1,
          zh_text: "谢谢老师！",
          pinyin: "Xièxie lǎoshī!",
          en_text: "Thank you, teacher!",
          speaker: "narrator",
          audio_url: @community_sentence_audio,
          english_audio_url: @community_sentence_en_audio,
          audio_start_ms: 0,
          audio_end_ms: 1872
        })

      {:ok, _token1} =
        Library.create_token(sentence.id, %{
          position: 0,
          surface: "谢谢",
          pinyin: "xièxie",
          hsk_level: 1,
          dictionary_entry_id: entry_xie.id,
          char_start: 0,
          char_end: 2,
          start_ms: 40,
          end_ms: 500
        })

      {:ok, _token2} =
        Library.create_token(sentence.id, %{
          position: 1,
          surface: "老师",
          pinyin: "lǎoshī",
          hsk_level: 1,
          dictionary_entry_id: entry_lao.id,
          char_start: 2,
          char_end: 4,
          start_ms: 520,
          end_ms: 1000
        })

      {:ok, story} = Library.publish_story(story)
      {:ok, _request} = CustomStories.attach_story(request, story.id)
      CustomStories.mark_published_for_story(story)
      1
    end
  end
end
