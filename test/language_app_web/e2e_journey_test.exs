defmodule LanguageAppWeb.E2EJourneyTest do
  @moduledoc """
  End-to-end LiveView journey tests spanning the whole MVP:

    * register -> library HSK filters -> reader -> vocabulary -> flashcards ->
      settings -> account -> logout -> login again
    * guest browsing/reading with login prompts and no persisted progress

  Uses isolated fixtures (never the seeded dev database) so each run is
  deterministic. Seeded production-like data is smoke-tested separately against
  the dev database.
  """
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Accounts, Library, Repo, Settings, Storage, Vocabulary}
  alias LanguageApp.Library.UserStoryProgress
  alias LanguageApp.Settings.UserSettings

  @password "password1234"

  defp signed_url_prefix(url) do
    URI.parse(url).path <> "?"
  end

  # Builds a published level-1 story with two chapters, three sentences, four
  # dictionary entries, and real seeded audio keys under priv/static/uploads.
  defp journey_story do
    story =
      story_fixture(%{
        title_zh: "E2E 旅程故事",
        title_en: "E2E Journey Story",
        hsk_level: 1,
        status: "published",
        cover_image_url: "seed/covers/hsk1-1.svg"
      })

    chapter_audio_key_1 = "seed/audio/hsk1-1/chapter-1.mp3"
    chapter_audio_key_2 = "seed/audio/hsk1-1/chapter-2.mp3"

    chapter_one =
      chapter_fixture(story, %{
        title_zh: "第一章",
        title_en: "First Chapter",
        audio_url: chapter_audio_key_1,
        audio_duration_ms: 3500
      })

    chapter_two =
      chapter_fixture(story, %{
        title_zh: "第二章",
        title_en: "Second Chapter",
        audio_url: chapter_audio_key_2,
        audio_duration_ms: 1200
      })

    entry_hello =
      dictionary_entry_fixture(%{
        simplified: "你好",
        pinyin: "nǐ hǎo",
        definitions: ["hello", "hi"],
        hsk_level: 1
      })

    entry_world =
      dictionary_entry_fixture(%{
        simplified: "世界",
        pinyin: "shì jiè",
        definitions: ["world"],
        hsk_level: 2
      })

    entry_morning =
      dictionary_entry_fixture(%{
        simplified: "早上",
        pinyin: "zǎo shang",
        definitions: ["morning"],
        hsk_level: 1
      })

    entry_eat =
      dictionary_entry_fixture(%{
        simplified: "吃饭",
        pinyin: "chī fàn",
        definitions: ["to eat a meal"],
        hsk_level: 1
      })

    audio_key_1 = "seed/audio/hsk1-1/chapter-1/sentence-1.mp3"
    audio_key_2 = "seed/audio/hsk1-1/chapter-1/sentence-2.mp3"
    audio_key_3 = "seed/audio/hsk1-1/chapter-2/sentence-1.mp3"

    sentence_one =
      sentence_fixture(chapter_one, %{
        zh_text: "你好，世界！",
        pinyin: "nǐ hǎo, shì jiè!",
        en_text: "Hello, world!",
        audio_url: audio_key_1,
        audio_start_ms: 0,
        audio_end_ms: 2000
      })

    sentence_two =
      sentence_fixture(chapter_one, %{
        zh_text: "早上好。",
        pinyin: "zǎo shang hǎo.",
        en_text: "Good morning.",
        audio_url: audio_key_2,
        audio_start_ms: 2000,
        audio_end_ms: 3500
      })

    sentence_three =
      sentence_fixture(chapter_two, %{
        zh_text: "吃饭。",
        pinyin: "chī fàn.",
        en_text: "Eat a meal.",
        audio_url: audio_key_3,
        audio_start_ms: 0,
        audio_end_ms: 1200
      })

    token_hello =
      token_fixture(sentence_one, %{
        position: 0,
        surface: "你好",
        pinyin: "nǐ hǎo",
        dictionary_entry_id: entry_hello.id,
        hsk_level: 1,
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 400
      })

    token_world =
      token_fixture(sentence_one, %{
        position: 1,
        surface: "世界",
        pinyin: "shì jiè",
        dictionary_entry_id: entry_world.id,
        hsk_level: 2,
        char_start: 3,
        char_end: 5,
        start_ms: 400,
        end_ms: 1200
      })

    token_morning =
      token_fixture(sentence_two, %{
        position: 0,
        surface: "早上",
        pinyin: "zǎo shang",
        dictionary_entry_id: entry_morning.id,
        hsk_level: 1,
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 600
      })

    token_eat =
      token_fixture(sentence_three, %{
        position: 0,
        surface: "吃饭",
        pinyin: "chī fàn",
        dictionary_entry_id: entry_eat.id,
        hsk_level: 1,
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 500
      })

    %{
      story: story,
      chapter_one: chapter_one,
      chapter_two: chapter_two,
      entry_hello: entry_hello,
      entry_world: entry_world,
      entry_morning: entry_morning,
      entry_eat: entry_eat,
      sentence_one: sentence_one,
      sentence_two: sentence_two,
      sentence_three: sentence_three,
      token_hello: token_hello,
      token_world: token_world,
      token_morning: token_morning,
      token_eat: token_eat,
      audio_url_1: Storage.signed_get_url(chapter_audio_key_1),
      audio_url_2: Storage.signed_get_url(chapter_audio_key_2)
    }
  end

  # Creates one published story per discrete HSK level 1..9 so the library shows
  # every level filter. Level 1 is the full journey story.
  defp seed_level_filters do
    journey = journey_story()

    level_stories =
      for level <- 2..9 do
        story_fixture(%{
          title_zh: "HSK #{level} 故事",
          title_en: "HSK #{level} Story",
          hsk_level: level,
          status: "published"
        })
      end

    Map.put(journey, :level_stories, level_stories)
  end

  describe "registered learner full journey" do
    test "register -> library -> reader -> vocab -> flashcards -> settings -> account -> logout -> login",
         %{conn: conn} do
      %{
        story: story,
        chapter_one: chapter_one,
        chapter_two: chapter_two,
        entry_hello: entry_hello,
        entry_world: entry_world,
        sentence_one: sentence_one,
        sentence_two: sentence_two,
        sentence_three: sentence_three,
        token_hello: token_hello,
        token_world: token_world,
        token_morning: token_morning,
        token_eat: token_eat,
        audio_url_1: audio_url_1,
        audio_url_2: audio_url_2
      } = seed_level_filters()

      # --- Register a brand-new user through the HTTP form ---
      conn =
        post(conn, ~p"/users/register", %{
          "user" => %{
            "username" => "e2e_learner",
            "password" => @password,
            "password_confirmation" => @password
          }
        })

      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Welcome, e2e_learner!"

      token = get_session(conn, :user_token)
      assert is_binary(token)
      assert {user, _inserted_at} = Accounts.get_user_by_session_token(token)
      assert user.username == "e2e_learner"
      refute user.hashed_password == @password
      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: false})

      conn = recycle(conn)

      # --- Library: discrete HSK 1..9 filters, no HSK0 or bands ---
      {:ok, library, _html} = live(conn, ~p"/")

      assert has_element?(library, "#library-page")
      assert library |> element("#library-greeting") |> render() =~ "e2e_learner"
      assert has_element?(library, "#library-account-link[href='/account']")
      refute has_element?(library, "#library-sign-in")

      filters_html = library |> element("#hsk-filters") |> render()

      for level <- 1..9 do
        assert has_element?(library, "#filter-hsk-#{level}"), "missing HSK #{level} filter"
        assert has_element?(library, "#filter-hsk-#{level}", "HSK #{level}")
      end

      refute has_element?(library, "#filter-hsk-0")
      refute filters_html =~ ~r/HSK\s*0/i
      refute filters_html =~ ~r/HSK\s*1\s*[-–—]\s*[2-9]/
      refute filters_html =~ ~r/\b(band|beginner|intermediate|advanced)\b/i
      assert library |> element("#library-count") |> render() =~ "9 stories"

      # Filter by level 1 and back to all.
      library |> element("#filter-hsk-1") |> render_click()
      assert has_element?(library, "#filter-hsk-1[aria-pressed='true']")
      assert has_element?(library, "#story-card-#{story.id}")
      assert library |> element("#library-count") |> render() =~ "1 story"

      library |> element("#filter-hsk-2") |> render_click()
      refute has_element?(library, "#story-card-#{story.id}")
      assert has_element?(library, "#filter-hsk-2[aria-pressed='true']")

      library |> element("#filter-hsk-all") |> render_click()
      assert has_element?(library, "#story-card-#{story.id}")

      # Cover image resolves through Storage.signed_get_url/1.
      cover_url = Storage.signed_get_url("seed/covers/hsk1-1.svg")
      assert has_element?(library, "#story-cover-#{story.id}[src='#{cover_url}']")

      # Open the seeded story (level 1) via its link.
      assert has_element?(library, "#story-link-#{story.id}[href='/stories/#{story.id}']")

      {:ok, reader, _html} = live(conn, ~p"/stories/#{story.id}")

      # --- Reader: chapters, token spans, signed audio URLs ---
      assert has_element?(reader, "#reader-page")
      refute has_element?(reader, "#reader-story-title")
      refute has_element?(reader, "#reader-story-title-en")
      refute has_element?(reader, "#bottom-nav")
      refute has_element?(reader, "#site-footer")
      assert has_element?(reader, "#reader-back-link[href='/']")
      assert has_element?(reader, "#chapter-tabs")
      assert has_element?(reader, "#chapter-tab-#{chapter_one.id}[aria-selected='true']")
      assert has_element?(reader, "#chapter-tab-#{chapter_two.id}[aria-selected='false']")
      assert reader |> element("#reader-progress-label") |> render() =~ "1/2"
      assert reader |> element("#reader-chapter-position") |> render() =~ "Chapter 1 / 2"

      sentence_html = reader |> element("#sentence-#{sentence_one.id}") |> render()
      assert sentence_html =~ "你好"
      assert sentence_html =~ "世界"
      assert sentence_html =~ "，"
      assert sentence_html =~ "！"

      assert has_element?(
               reader,
               "#token-#{token_hello.id}[data-token-id='#{token_hello.id}'][data-start-ms='0'][data-end-ms='400'][data-tone='3']"
             )

      assert has_element?(
               reader,
               "#token-#{token_world.id}[data-token-id='#{token_world.id}'][data-start-ms='400'][data-end-ms='1200'][data-tone='4']"
             )

      assert has_element?(reader, "#sentence-#{sentence_two.id} #token-#{token_morning.id}")
      refute has_element?(reader, "#sentence-#{sentence_three.id}")

      # Audio controls expose chapter audio data attributes and signed storage URLs.
      assert has_element?(
               reader,
               "#audio-player[data-audio-url^='#{signed_url_prefix(audio_url_1)}'][data-chapter-id='#{chapter_one.id}'][data-chapter-index='0'][data-chapter-count='2'][data-has-audio='true'][data-playing='false'][data-seek-ms='0'][data-seek-request='0']"
             )

      assert has_element?(reader, "#reader-audio[src^='#{signed_url_prefix(audio_url_1)}']")
      assert has_element?(reader, "#audio-play-button")
      refute has_element?(reader, "#audio-prev-button[disabled]")
      refute has_element?(reader, "#audio-next-button[disabled]")
      assert has_element?(reader, "#audio-progress[aria-label='Seek by word']")
      assert has_element?(reader, "#audio-speed-button")
      refute has_element?(reader, "#audio-missing")
      assert reader |> element("#audio-word-current") |> render() =~ "1"
      assert reader |> element("#audio-word-total") |> render() =~ "3"

      audio_uri = URI.parse(audio_url_1)
      assert audio_uri.path == "/uploads/seed/audio/hsk1-1/chapter-1.mp3"
      assert audio_uri.query =~ "signature="

      # --- Reader: toggling display settings updates UI and persists ---
      assert has_element?(
               reader,
               "#reader-page[data-pinyin-mode='smart'][data-show-english='false'][data-tone-colors='true'][data-theme='light'][data-font-size='medium'][data-auto-scroll='true']"
             )

      # Smart pinyin shows pinyin for unknown words, English hidden, tone colors on.
      assert reader |> element("#token-#{token_hello.id}-pinyin") |> render() =~ "nǐ hǎo"
      assert reader |> element("#token-#{token_hello.id}") |> render() =~ "text-amber-600"
      refute has_element?(reader, "#sentence-#{sentence_one.id}-en")

      reader |> element("#reader-settings-button") |> render_click()
      assert has_element?(reader, "#reader-settings-sheet")

      reader |> element("#pinyin-mode-full") |> render_click()
      assert has_element?(reader, "#reader-page[data-pinyin-mode='full']")
      assert has_element?(reader, "#token-#{token_hello.id}-pinyin[aria-hidden='false']")
      assert Settings.get_user_settings(user.id).pinyin_mode == "full"

      reader |> element("#pinyin-mode-off") |> render_click()
      assert has_element?(reader, "#reader-page[data-pinyin-mode='off']")
      refute reader |> element("#token-#{token_hello.id}-pinyin") |> render() =~ "nǐ hǎo"
      assert has_element?(reader, "#token-#{token_hello.id}-pinyin[aria-hidden='true']")
      assert Settings.get_user_settings(user.id).pinyin_mode == "off"

      reader |> element("#show-english-toggle") |> render_click()
      assert has_element?(reader, "#reader-page[data-show-english='true']")
      assert reader |> element("#sentence-#{sentence_one.id}-en") |> render() =~ "Hello, world!"
      assert Settings.get_user_settings(user.id).show_english == true

      reader |> element("#tone-colors-toggle") |> render_click()
      assert has_element?(reader, "#reader-page[data-tone-colors='false']")
      refute reader |> element("#token-#{token_hello.id}") |> render() =~ "text-amber-600"
      assert Settings.get_user_settings(user.id).tone_colors == false

      reader |> element("#font-size-large") |> render_click()
      assert has_element?(reader, "#reader-page[data-font-size='large']")
      assert reader |> element("#sentence-#{sentence_one.id}") |> render() =~ "text-3xl"
      assert Settings.get_user_settings(user.id).font_size == "large"

      reader |> element("#auto-scroll-toggle") |> render_click()
      assert has_element?(reader, "#reader-page[data-auto-scroll='false']")
      assert has_element?(reader, "#audio-player[data-auto-scroll='false']")
      assert Settings.get_user_settings(user.id).auto_scroll == false

      reader |> element("#theme-warm") |> render_click()
      assert has_element?(reader, "#reader-page[data-theme='warm']")
      assert_push_event(reader, "set-theme", %{theme: "warm"})
      assert Settings.get_user_settings(user.id).theme == "warm"

      reader |> element("#reader-settings-close") |> render_click()
      refute has_element?(reader, "#reader-settings-sheet")

      # --- Reader: token word sheet, mark known/needs_practice persists in DB ---
      reader |> element("#token-#{token_hello.id}") |> render_click()
      assert has_element?(reader, "#word-sheet")
      assert reader |> element("#word-sheet-surface") |> render() =~ "你好"
      assert reader |> element("#word-sheet-pinyin") |> render() =~ "nǐ hǎo"
      assert reader |> element("#word-sheet-hsk") |> render() =~ "HSK 1"
      definitions_html = reader |> element("#word-sheet-definitions") |> render()
      assert definitions_html =~ "hello"
      assert definitions_html =~ "hi"
      assert reader |> element("#word-sheet-status") |> render() =~ "Not saved yet"

      reader |> element("#mark-known-button") |> render_click()
      assert has_element?(reader, "#flash-info")
      assert Vocabulary.get_user_progress(user.id, entry_hello.id).status == "known"
      assert has_element?(reader, "#token-#{token_hello.id}[data-status='known']")
      assert reader |> element("#word-sheet-status") |> render() =~ "Known"

      reader |> element("#mark-needs-practice-button") |> render_click()
      assert Vocabulary.get_user_progress(user.id, entry_hello.id).status == "needs_practice"
      assert has_element?(reader, "#token-#{token_hello.id}[data-status='needs_practice']")
      assert reader |> element("#word-sheet-status") |> render() =~ "Needs practice"
      assert has_element?(reader, "#mark-needs-practice-button[aria-pressed='true']")

      reader |> element("#word-sheet-close") |> render_click()
      refute has_element?(reader, "#word-sheet")

      reader |> element("#token-#{token_world.id}") |> render_click()
      assert reader |> element("#word-sheet-surface") |> render() =~ "世界"
      assert reader |> element("#word-sheet-hsk") |> render() =~ "HSK 2"
      assert reader |> element("#word-sheet-definitions") |> render() =~ "world"
      reader |> element("#mark-known-button") |> render_click()
      assert Vocabulary.get_user_progress(user.id, entry_world.id).status == "known"
      reader |> element("#word-sheet-close") |> render_click()

      # --- Reader: audio play, sentence seeking, and chapter auto-advance update progress ---
      reader |> element("#audio-play-button") |> render_click()
      assert has_element?(reader, "#audio-player[data-playing='true']")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_one.id
      assert progress.sentence_id == sentence_one.id
      assert progress.percent_complete == 33.3
      assert %DateTime{} = progress.last_read_at

      # Tapping a sentence seeks within the chapter audio and plays from there.
      reader |> element("#sentence-#{sentence_two.id}") |> render_click()

      assert has_element?(
               reader,
               "#audio-player[data-audio-url^='#{signed_url_prefix(audio_url_1)}'][data-playing='true'][data-seek-ms='2000'][data-seek-request='1']"
             )

      assert has_element?(reader, "#reader-audio[src^='#{signed_url_prefix(audio_url_1)}']")
      assert reader |> element("#audio-word-current") |> render() =~ "3"
      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.sentence_id == sentence_two.id
      assert progress.percent_complete == 66.7

      # Reaching the end of chapter audio auto-advances to chapter 2 and keeps playing.
      reader |> render_hook("audio_ended", %{"chapter_id" => to_string(chapter_one.id)})

      assert has_element?(
               reader,
               "#audio-player[data-audio-url^='#{signed_url_prefix(audio_url_2)}'][data-chapter-id='#{chapter_two.id}'][data-chapter-index='1'][data-playing='true'][data-seek-ms='0']"
             )

      assert has_element?(reader, "#reader-audio[src^='#{signed_url_prefix(audio_url_2)}']")
      assert has_element?(reader, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
      assert has_element?(reader, "#sentence-#{sentence_three.id} #token-#{token_eat.id}")
      assert reader |> element("#audio-word-total") |> render() =~ "1"

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_two.id
      assert progress.sentence_id == sentence_three.id
      assert progress.percent_complete == 100.0
      assert %DateTime{} = progress.completed_at

      # --- Reader: chapter navigation controls update content and reset playback ---
      reader |> element("#chapter-prev-button") |> render_click()

      assert has_element?(reader, "#chapter-tab-#{chapter_one.id}[aria-selected='true']")
      assert has_element?(reader, "#sentence-#{sentence_one.id}")
      refute has_element?(reader, "#sentence-#{sentence_three.id}")

      assert has_element?(
               reader,
               "#audio-player[data-audio-url^='#{signed_url_prefix(audio_url_1)}'][data-chapter-id='#{chapter_one.id}'][data-playing='false'][data-seek-ms='0']"
             )

      assert has_element?(reader, "#chapter-prev-button[disabled]")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_one.id
      assert progress.sentence_id == sentence_one.id

      reader |> element("#chapter-tab-#{chapter_two.id}") |> render_click()

      assert has_element?(reader, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
      assert reader |> element("#reader-progress-label") |> render() =~ "2/2"
      assert reader |> element("#reader-chapter-position") |> render() =~ "Chapter 2 / 2"
      assert has_element?(reader, "#sentence-#{sentence_three.id} #token-#{token_eat.id}")
      refute has_element?(reader, "#sentence-#{sentence_one.id}")

      assert has_element?(
               reader,
               "#audio-player[data-audio-url^='#{signed_url_prefix(audio_url_2)}'][data-chapter-id='#{chapter_two.id}'][data-playing='false'][data-seek-ms='0']"
             )

      assert has_element?(reader, "#reader-audio[src^='#{signed_url_prefix(audio_url_2)}']")
      assert has_element?(reader, "#chapter-next-button[disabled]")
      assert reader |> element("#audio-chapter-label") |> render() =~ "Chapter 2/2"
      assert reader |> element("#audio-word-total") |> render() =~ "1"
      assert reader |> element("#audio-word-current") |> render() =~ "1"

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_two.id
      assert progress.sentence_id == sentence_three.id
      assert progress.percent_complete == 100.0
      assert %DateTime{} = progress.completed_at

      # --- Library: Continue state reflects saved progress ---
      {:ok, library_after, _html} = live(conn, ~p"/")

      assert has_element?(library_after, "#story-continue-#{story.id}")
      assert has_element?(library_after, "#story-progress-#{story.id}[aria-valuenow='100']")
      assert library_after |> element("#story-meta-#{story.id}") |> render() =~ "Chapter 2 of 2"
      assert library_after |> element("#story-progress-label-#{story.id}") |> render() =~ "100%"

      # --- Vocabulary: saved words and statuses ---
      {:ok, vocab, _html} = live(conn, ~p"/vocab")

      assert has_element?(vocab, "#vocab-page")
      assert has_element?(vocab, "#due-count", "1")
      assert has_element?(vocab, "#saved-count", "2")
      assert has_element?(vocab, "#learning-count", "0")
      assert has_element?(vocab, "#known-count", "1")
      assert has_element?(vocab, "#start-review-link[href='/vocab/review']")

      hello_card = vocab |> element("#vocab-word-#{entry_hello.id}") |> render()
      assert hello_card =~ "你好"
      assert hello_card =~ "nǐ hǎo"
      assert hello_card =~ "HSK 1"
      assert hello_card =~ "hello"
      assert hello_card =~ "Needs practice"

      world_card = vocab |> element("#vocab-word-#{entry_world.id}") |> render()
      assert world_card =~ "世界"
      assert world_card =~ "HSK 2"
      assert world_card =~ "Known"

      vocab |> element("#vocab-filter-needs_practice") |> render_click()
      refute has_element?(vocab, "#vocab-word-#{entry_world.id}")
      assert has_element?(vocab, "#vocab-word-#{entry_hello.id}")

      vocab |> element("#vocab-filter-all") |> render_click()
      assert has_element?(vocab, "#vocab-word-#{entry_world.id}")

      # --- Flashcards: reveal, rate, advance SRS/due ---
      {:ok, review, _html} = live(conn, ~p"/vocab/review")

      assert has_element?(review, "#flashcards-page")
      assert has_element?(review, "#flashcard")
      assert review |> element("#flashcard") |> render() =~ "你好"
      assert review |> element("#flashcard-progress") |> render() =~ "0 of 1"
      assert has_element?(review, "#show-answer-button")
      refute has_element?(review, "#rate-good")

      review |> element("#show-answer-button") |> render_click()
      card_html = review |> element("#flashcard") |> render()
      assert card_html =~ "nǐ hǎo"
      assert card_html =~ "hello"
      assert has_element?(review, "#rate-good")
      assert has_element?(review, "#rate-again")

      review |> element("#rate-good") |> render_click()

      reviewed = Vocabulary.get_user_progress(user.id, entry_hello.id)
      assert reviewed.status == "learning"
      assert reviewed.reps == 1
      assert reviewed.interval_days == 1.0
      assert reviewed.ease_factor == 2.5
      assert DateTime.compare(reviewed.due_at, DateTime.utc_now()) == :gt
      assert Vocabulary.due_words(user.id) == []

      assert has_element?(review, "#flashcard-summary")
      assert has_element?(review, "#summary-good-count", "1")
      assert has_element?(review, "#flashcards-summary-back-link[href='/vocab']")
      refute has_element?(review, "#flashcard")

      {:ok, vocab_after, _html} = live(conn, ~p"/vocab")

      assert has_element?(vocab_after, "#due-count", "0")
      assert has_element?(vocab_after, "#saved-count", "2")
      assert has_element?(vocab_after, "#learning-count", "1")
      assert has_element?(vocab_after, "#known-count", "1")
      assert has_element?(vocab_after, "#start-review-link[disabled]")
      assert vocab_after |> element("#vocab-word-#{entry_hello.id}") |> render() =~ "Learning"
      assert vocab_after |> element("#vocab-word-#{entry_world.id}") |> render() =~ "Known"

      # --- Settings: persisted values from reader render, update, save, reload ---
      {:ok, settings_view, _html} = live(conn, ~p"/settings")

      assert has_element?(settings_view, "#settings-page")
      assert has_element?(settings_view, "#pinyin-mode-off[aria-pressed='true']")
      assert has_element?(settings_view, "#theme-warm[aria-pressed='true']")
      assert has_element?(settings_view, "#font-size-large[aria-pressed='true']")
      refute has_element?(settings_view, "#tone-colors-input[checked]")
      assert has_element?(settings_view, "#show-english-input[checked]")
      refute has_element?(settings_view, "#auto-scroll-input[checked]")

      settings_view |> element("#pinyin-mode-full") |> render_click()
      assert has_element?(settings_view, "#pinyin-mode-full[aria-pressed='true']")

      settings_view |> element("#theme-light") |> render_click()
      assert_push_event(settings_view, "set-theme", %{theme: "light"})
      assert has_element?(settings_view, "#theme-light[aria-pressed='true']")

      settings_view |> element("#font-size-xlarge") |> render_click()
      assert has_element?(settings_view, "#font-size-xlarge[aria-pressed='true']")

      settings_view |> element("#playback-speed-preset-1-25") |> render_click()
      assert has_element?(settings_view, "#playback-speed[value='1.25']")

      settings_view
      |> form("#settings-form",
        user_settings: %{
          "tone_colors" => "true",
          "show_english" => "false",
          "auto_scroll" => "true"
        }
      )
      |> render_change()

      assert has_element?(settings_view, "#tone-colors-input[checked]")
      refute has_element?(settings_view, "#show-english-input[checked]")

      settings_view |> form("#settings-form") |> render_submit()

      assert has_element?(settings_view, "#flash-info")
      assert_push_event(settings_view, "set-theme", %{theme: "light"})

      saved_settings = Settings.get_user_settings(user.id)
      assert saved_settings.pinyin_mode == "full"
      assert saved_settings.theme == "light"
      assert saved_settings.font_size == "xlarge"
      assert saved_settings.playback_speed == 1.25
      assert saved_settings.tone_colors == true
      assert saved_settings.show_english == false
      assert saved_settings.auto_scroll == true

      {:ok, settings_reloaded, _html} = live(conn, ~p"/settings")

      assert has_element?(settings_reloaded, "#pinyin-mode-full[aria-pressed='true']")
      assert has_element?(settings_reloaded, "#theme-light[aria-pressed='true']")
      assert has_element?(settings_reloaded, "#font-size-xlarge[aria-pressed='true']")
      assert has_element?(settings_reloaded, "#playback-speed[value='1.25']")
      assert has_element?(settings_reloaded, "#tone-colors-input[checked]")
      assert has_element?(settings_reloaded, "#auto-scroll-input[checked]")
      refute has_element?(settings_reloaded, "#show-english-input[checked]")

      # Reader reload: settings persisted across pages and resumes saved progress.
      {:ok, reader_again, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(
               reader_again,
               "#reader-page[data-pinyin-mode='full'][data-show-english='false'][data-tone-colors='true'][data-theme='light'][data-font-size='xlarge'][data-playback-speed='1.25'][data-auto-scroll='true']"
             )

      assert has_element?(reader_again, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
      assert has_element?(reader_again, "#sentence-#{sentence_three.id}")
      assert reader_again |> element("#token-#{token_eat.id}-pinyin") |> render() =~ "chī fàn"
      assert reader_again |> element("#token-#{token_eat.id}") |> render() =~ "text-sky-600"
      refute has_element?(reader_again, "#sentence-#{sentence_three.id}-en")
      assert reader_again |> element("#audio-speed-button") |> render() =~ "1.25×"

      # --- Account: stats and logout form ---
      {:ok, account, _html} = live(conn, ~p"/account")

      assert has_element?(account, "#account-page")
      assert account |> element("#account-username") |> render() =~ "e2e_learner"
      assert account |> element("#account-words-saved") |> render() =~ "2"
      assert account |> element("#account-words-known") |> render() =~ "1"
      assert account |> element("#account-stories-completed") |> render() =~ "1"
      assert account |> element("#account-stories-in-progress") |> render() =~ "0"
      assert has_element?(account, "#logout-form[action='/users/log-out']")
      assert has_element?(account, "#logout-button")

      # --- Logout revokes the session and protects pages again ---
      conn = delete(conn, ~p"/users/log-out")
      assert redirected_to(conn) == "/"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) == "Logged out successfully."
      refute get_session(conn, :user_token)
      assert Accounts.get_user_by_session_token(token) == nil

      for path <- ["/vocab", "/vocab/review", "/settings", "/account"] do
        guest_conn = get(build_conn(), path)

        assert redirected_to(guest_conn) == "/users/log-in",
               "expected #{path} to redirect guests to login"

        assert get_session(guest_conn, :user_return_to) == path
        assert Phoenix.Flash.get(guest_conn.assigns.flash, :error) =~ "must log in"
      end

      # --- Login again: progress and settings remain persisted ---
      login_conn = build_conn()

      login_conn =
        post(login_conn, ~p"/users/log-in", %{
          "user" => %{"username" => "e2e_learner", "password" => @password}
        })

      assert redirected_to(login_conn) == "/"
      assert Phoenix.Flash.get(login_conn.assigns.flash, :info) == "Welcome back, e2e_learner!"
      login_conn = recycle(login_conn)

      {:ok, vocab_login, _html} = live(login_conn, ~p"/vocab")
      assert has_element?(vocab_login, "#vocab-page")
      assert has_element?(vocab_login, "#vocab-word-#{entry_hello.id}")
      assert has_element?(vocab_login, "#vocab-word-#{entry_world.id}")
      assert has_element?(vocab_login, "#saved-count", "2")
      assert has_element?(vocab_login, "#due-count", "0")

      {:ok, settings_login, _html} = live(login_conn, ~p"/settings")
      assert has_element?(settings_login, "#theme-light[aria-pressed='true']")
      assert has_element?(settings_login, "#font-size-xlarge[aria-pressed='true']")
      assert has_element?(settings_login, "#pinyin-mode-full[aria-pressed='true']")
    end
  end

  describe "guest reader journey" do
    test "guests can browse, read, switch chapters, and see login prompts without persisting data",
         %{conn: conn} do
      %{
        story: story,
        chapter_one: chapter_one,
        chapter_two: chapter_two,
        sentence_one: sentence_one,
        sentence_two: sentence_two,
        sentence_three: sentence_three,
        token_hello: token_hello,
        token_eat: token_eat,
        audio_url_1: audio_url_1,
        audio_url_2: audio_url_2
      } = journey_story()

      # Guest library: stories visible, sign-in prompt, no Continue badge.
      {:ok, library, _html} = live(conn, ~p"/")

      assert has_element?(library, "#library-page")
      assert has_element?(library, "#library-sign-in[href='/users/log-in']")
      refute has_element?(library, "#library-account-link")
      assert has_element?(library, "#story-card-#{story.id}")
      assert has_element?(library, "#filter-hsk-1")
      refute has_element?(library, "#filter-hsk-0")
      refute has_element?(library, "#story-continue-#{story.id}")

      # Guest reader: can read tokens, chapters, audio controls with signed URLs.
      {:ok, reader, _html} = live(conn, ~p"/stories/#{story.id}")

      reader |> element("#reader-settings-button") |> render_click()
      reader |> element("#continuous-reading-toggle") |> render_click()
      reader |> element("#reader-settings-close") |> render_click()

      assert has_element?(reader, "#reader-page")
      assert has_element?(reader, "#chapter-tab-#{chapter_one.id}[aria-selected='true']")
      assert has_element?(reader, "#token-#{token_hello.id}")
      assert has_element?(reader, "#sentence-#{sentence_one.id}")
      assert has_element?(reader, "#sentence-#{sentence_two.id}")

      assert has_element?(
               reader,
               "#audio-player[data-audio-url^='#{signed_url_prefix(audio_url_1)}'][data-has-audio='true'][data-playing='false']"
             )

      assert has_element?(reader, "#reader-audio[src^='#{signed_url_prefix(audio_url_1)}']")

      # Guest settings are session-only with a sign-in note.
      reader |> element("#reader-settings-button") |> render_click()
      assert has_element?(reader, "#reader-settings-guest-note")

      reader |> element("#pinyin-mode-full") |> render_click()
      assert has_element?(reader, "#reader-page[data-pinyin-mode='full']")
      assert has_element?(reader, "#token-#{token_hello.id}-pinyin[aria-hidden='false']")

      reader |> element("#show-english-toggle") |> render_click()
      assert has_element?(reader, "#reader-page[data-show-english='true']")
      assert reader |> element("#sentence-#{sentence_one.id}-en") |> render() =~ "Hello, world!"

      reader |> element("#theme-light") |> render_click()
      assert has_element?(reader, "#reader-page[data-theme='light']")
      assert_push_event(reader, "set-theme", %{theme: "light"})
      reader |> element("#reader-settings-close") |> render_click()

      # Guest token tap shows definitions plus a sign-in prompt, no save actions.
      reader |> element("#token-#{token_hello.id}") |> render_click()
      assert has_element?(reader, "#word-sheet")
      assert reader |> element("#word-sheet-surface") |> render() =~ "你好"
      assert reader |> element("#word-sheet-definitions") |> render() =~ "hello"
      assert has_element?(reader, "#word-sheet-sign-in")
      assert has_element?(reader, "#word-sheet-sign-in-link[href='/users/log-in']")
      refute has_element?(reader, "#mark-known-button")
      refute has_element?(reader, "#mark-learning-button")
      refute has_element?(reader, "#mark-needs-practice-button")
      reader |> element("#word-sheet-close") |> render_click()

      # Guest audio playback and sentence seeking update UI only.
      reader |> element("#audio-play-button") |> render_click()
      assert has_element?(reader, "#audio-player[data-playing='true']")
      reader |> element("#sentence-#{sentence_two.id}") |> render_click()

      assert has_element?(
               reader,
               "#audio-player[data-audio-url^='#{signed_url_prefix(audio_url_1)}'][data-playing='true'][data-seek-ms='2000'][data-seek-request='1']"
             )

      assert has_element?(reader, "#sentence-#{sentence_two.id}[data-current='true']")

      # Guest chapter navigation works.
      reader |> element("#chapter-tab-#{chapter_two.id}") |> render_click()
      assert has_element?(reader, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
      assert has_element?(reader, "#sentence-#{sentence_three.id} #token-#{token_eat.id}")
      refute has_element?(reader, "#sentence-#{sentence_one.id}")

      assert has_element?(
               reader,
               "#audio-player[data-audio-url^='#{signed_url_prefix(audio_url_2)}'][data-chapter-id='#{chapter_two.id}'][data-playing='false']"
             )

      # Nothing persisted for guests.
      assert Repo.aggregate(UserStoryProgress, :count, :id) == 0
      assert Repo.aggregate(UserSettings, :count, :id) == 0
      assert Repo.aggregate(LanguageApp.Vocabulary.UserWordProgress, :count, :id) == 0

      # Protected pages redirect guests and remember the return path.
      for path <- ["/vocab", "/vocab/review", "/settings", "/account"] do
        guest_conn = get(build_conn(), path)

        assert redirected_to(guest_conn) == "/users/log-in"
        assert get_session(guest_conn, :user_return_to) == path
        assert Phoenix.Flash.get(guest_conn.assigns.flash, :error) =~ "must log in"
      end
    end
  end
end
