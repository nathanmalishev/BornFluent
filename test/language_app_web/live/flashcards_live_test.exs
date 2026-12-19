defmodule LanguageAppWeb.FlashcardsLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Settings, Vocabulary}

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/vocab/review")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture()}
    end

    test "shows the empty state when there are no due words", %{conn: conn, user: user} do
      known = dictionary_entry_fixture(%{simplified: "知道"})
      {:ok, _} = Vocabulary.mark_word(user.id, known.id, "known")

      not_due = dictionary_entry_fixture(%{simplified: "学习"})
      {:ok, _} = Vocabulary.review_word(user.id, not_due.id, :good)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      assert has_element?(view, "#flashcards-page")
      assert has_element?(view, "#flashcard-empty")
      assert has_element?(view, "#flashcards-empty-back-link[href='/vocab']")
      assert has_element?(view, "#flashcards-back-link[href='/vocab']")
      refute has_element?(view, "#flashcard")
    end

    test "reviews due words, updates SRS, and advances through the queue", %{
      conn: conn,
      user: user
    } do
      first =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"],
          hsk_level: 1
        })

      second =
        dictionary_entry_fixture(%{
          simplified: "书",
          pinyin: "shū",
          definitions: ["book"],
          hsk_level: 2
        })

      {:ok, _} = Vocabulary.mark_word(user.id, first.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, second.id, "learning")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      assert has_element?(view, "#flashcards-page")
      assert has_element?(view, "#flashcard")
      assert view |> element("#flashcard") |> render() =~ "苹果"
      assert view |> element("#flashcard") |> render() =~ "HSK 1"
      assert has_element?(view, "#show-answer-button")
      refute has_element?(view, "#rate-good")
      refute has_element?(view, "#rate-again")
      assert view |> element("#flashcard-progress") |> render() =~ "0 of 2"

      view |> element("#show-answer-button") |> render_click()

      card_html = view |> element("#flashcard") |> render()
      assert card_html =~ "píng guǒ"
      assert card_html =~ "apple"
      assert has_element?(view, "#rate-again")
      assert has_element?(view, "#rate-hard")
      assert has_element?(view, "#rate-good")
      assert has_element?(view, "#rate-easy")
      refute has_element?(view, "#show-answer-button")

      view |> element("#rate-good") |> render_click()

      progress = Vocabulary.get_user_progress(user.id, first.id)
      assert progress.status == "learning"
      assert progress.reps == 1
      assert progress.interval_days == 1.0
      assert progress.ease_factor == 2.5
      assert DateTime.compare(progress.due_at, DateTime.utc_now()) == :gt

      # Advanced to the second card, answer hidden again.
      assert view |> element("#flashcard") |> render() =~ "书"
      assert has_element?(view, "#show-answer-button")
      refute has_element?(view, "#rate-good")
      assert view |> element("#flashcard-progress") |> render() =~ "1 of 2"

      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-again") |> render_click()

      progress2 = Vocabulary.get_user_progress(user.id, second.id)
      assert progress2.status == "needs_practice"
      assert progress2.lapses == 1
      assert progress2.reps == 0
      assert progress2.interval_days < 0.01
      assert DateTime.compare(progress2.due_at, DateTime.utc_now()) == :gt

      assert has_element?(view, "#flashcard-summary")
      assert has_element?(view, "#flashcards-summary-back-link[href='/vocab']")
      refute has_element?(view, "#flashcard")
      assert has_element?(view, "#summary-good-count", "1")
      assert has_element?(view, "#summary-again-count", "1")
    end

    test "ignores ratings before reveal and stale double-tap ratings for the next card", %{
      conn: conn,
      user: user
    } do
      first =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"],
          hsk_level: 1
        })

      second =
        dictionary_entry_fixture(%{
          simplified: "书",
          pinyin: "shū",
          definitions: ["book"],
          hsk_level: 2
        })

      {:ok, _} = Vocabulary.mark_word(user.id, first.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, second.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      # Rating an unrevealed card is ignored even with a matching entry id.
      render_hook(view, "rate", %{
        "rating" => "good",
        "entry-id" => to_string(first.id)
      })

      first_progress = Vocabulary.get_user_progress(user.id, first.id)
      assert first_progress.status == "needs_practice"
      assert first_progress.reps == 0
      assert has_element?(view, "#show-answer-button")

      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-good") |> render_click()

      # Simulate a second tap event from the previous card arriving after the
      # queue advanced to the next (unrevealed) card.
      render_hook(view, "rate", %{
        "rating" => "good",
        "entry-id" => to_string(first.id)
      })

      second_progress = Vocabulary.get_user_progress(user.id, second.id)
      assert second_progress.status == "needs_practice"
      assert second_progress.reps == 0
      assert second_progress.lapses == 0
      assert DateTime.compare(second_progress.due_at, DateTime.utc_now()) != :gt

      # Still showing the unrevealed second card; progress was not advanced.
      assert view |> element("#flashcard") |> render() =~ "书"
      assert has_element?(view, "#show-answer-button")
      refute has_element?(view, "#rate-good")
      assert view |> element("#flashcard-progress") |> render() =~ "1 of 2"

      # A second stale event for the same card id is also ignored after reveal.
      view |> element("#show-answer-button") |> render_click()

      render_hook(view, "rate", %{
        "rating" => "easy",
        "entry-id" => to_string(first.id)
      })

      second_still = Vocabulary.get_user_progress(user.id, second.id)
      assert second_still.status == "needs_practice"
      assert second_still.reps == 0
      assert has_element?(view, "#rate-easy")
    end

    test "switches between reading, listening, and both modes and persists the preference", %{
      conn: conn,
      user: user
    } do
      entry =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"],
          hsk_level: 1
        })

      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      assert has_element?(view, "#flashcard-mode-read[aria-pressed='true']")
      assert has_element?(view, "#flashcard-mode-listen[aria-pressed='false']")
      assert has_element?(view, "#flashcard-mode-both[aria-pressed='false']")
      assert has_element?(view, "#flashcard-hanzi", "苹果")
      refute has_element?(view, "#flashcard-play-audio")
      refute has_element?(view, "#flashcard-pinyin")

      view |> element("#flashcard-mode-listen") |> render_click()

      assert has_element?(view, "#flashcard-mode-listen[aria-pressed='true']")
      assert Settings.get_user_settings(user.id).flashcard_mode == "listen"
      refute has_element?(view, "#flashcard-hanzi")
      refute view |> element("#flashcard") |> render() =~ "苹果"
      assert has_element?(view, "#flashcard-play-audio")
      assert has_element?(view, "#flashcard-study[data-mode='listen'][data-text='苹果']")
      assert has_element?(view, "#flashcard-study[data-audio-url='']")
      refute has_element?(view, "#flashcard-pinyin")

      view |> element("#show-answer-button") |> render_click()

      assert has_element?(view, "#flashcard-hanzi", "苹果")
      assert has_element?(view, "#flashcard-pinyin", "píng guǒ")
      assert has_element?(view, "#flashcard-play-audio")
      assert view |> element("#flashcard") |> render() =~ "apple"

      view |> element("#flashcard-mode-both") |> render_click()

      assert has_element?(view, "#flashcard-mode-both[aria-pressed='true']")
      assert Settings.get_user_settings(user.id).flashcard_mode == "both"
      assert has_element?(view, "#flashcard-hanzi", "苹果")
      assert has_element?(view, "#flashcard-play-audio")
      assert has_element?(view, "#flashcard-study[data-mode='both']")
    end

    test "restores the saved mode and exposes stored word clip timing metadata", %{
      conn: conn,
      user: user
    } do
      entry =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"],
          hsk_level: 1
        })

      story = story_fixture(%{status: "published"})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "我吃苹果。",
          audio_url: "seed/audio/hsk1-1/chapter-1/sentence-1.mp3"
        })

      token_fixture(sentence, %{
        surface: "苹果",
        pinyin: "píng guǒ",
        dictionary_entry_id: entry.id,
        hsk_level: 1,
        start_ms: 50,
        end_ms: 188
      })

      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
      {:ok, _} = Settings.update_user_settings(user.id, %{flashcard_mode: "both"})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      assert has_element?(view, "#flashcard-mode-both[aria-pressed='true']")
      assert has_element?(view, "#flashcard-hanzi", "苹果")
      assert has_element?(view, "#flashcard-play-audio")

      assert has_element?(
               view,
               "#flashcard-study[data-mode='both'][data-text='苹果'][data-audio-start-ms='50'][data-audio-end-ms='188']"
             )

      assert has_element?(view, "#flashcard-study[data-audio-url*='sentence-1.mp3']")
    end

    test "plays the standalone word clip and the original reference sentence", %{
      conn: conn,
      user: user
    } do
      entry =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"],
          hsk_level: 1,
          audio_url: "seed/audio/words/apple.mp3"
        })

      story = story_fixture(%{status: "published"})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "我吃苹果。",
          audio_url: "seed/audio/hsk1-1/chapter-1/sentence-1.mp3"
        })

      token_fixture(sentence, %{
        surface: "苹果",
        pinyin: "píng guǒ",
        dictionary_entry_id: entry.id,
        hsk_level: 1,
        start_ms: 50,
        end_ms: 188
      })

      {:ok, _} =
        Vocabulary.mark_word(user.id, entry.id, "needs_practice",
          reference_sentence_id: sentence.id
        )

      {:ok, _} = Settings.update_user_settings(user.id, %{flashcard_mode: "both"})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      assert has_element?(
               view,
               "#flashcard-study[data-audio-url*='words/apple.mp3'][data-audio-start-ms='0'][data-audio-end-ms='0']"
             )

      assert has_element?(view, "#flashcard-sentence")
      assert has_element?(view, "#flashcard-play-sentence")
      refute has_element?(view, "#flashcard-sentence-text")

      assert has_element?(
               view,
               "#flashcard-study[data-sentence-audio-url*='sentence-1.mp3'][data-sentence-audio-start-ms='0'][data-sentence-audio-end-ms='0']"
             )

      view |> element("#show-answer-button") |> render_click()
      assert has_element?(view, "#flashcard-sentence-text", "我吃苹果。")
    end

    test "hides sentence playback when the word has no reference sentence", %{
      conn: conn,
      user: user
    } do
      entry =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"],
          hsk_level: 1,
          audio_url: "seed/audio/words/apple.mp3"
        })

      {:ok, _report} = Vocabulary.import_words(user.id, "苹果", status: "learning")
      {:ok, _} = Settings.update_user_settings(user.id, %{flashcard_mode: "both"})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      assert has_element?(view, "#flashcard-play-audio")
      refute has_element?(view, "#flashcard-sentence")
      refute has_element?(view, "#flashcard-play-sentence")
      assert has_element?(view, "#flashcard-study[data-sentence-audio-url='']")
      assert Vocabulary.get_user_progress(user.id, entry.id).reference_sentence_id == nil
    end

    test "hard and easy ratings persist their SRS scheduling", %{conn: conn, user: user} do
      first = dictionary_entry_fixture(%{simplified: "茶", pinyin: "chá", definitions: ["tea"]})

      second =
        dictionary_entry_fixture(%{simplified: "水", pinyin: "shuǐ", definitions: ["water"]})

      {:ok, _} = Vocabulary.mark_word(user.id, first.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, second.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      # Tapping the card itself reveals the answer too.
      view |> element("#flashcard") |> render_click()
      assert view |> element("#flashcard") |> render() =~ "chá"
      view |> element("#rate-hard") |> render_click()

      hard = Vocabulary.get_user_progress(user.id, first.id)
      assert hard.status == "learning"
      assert hard.reps == 1
      assert hard.interval_days == 0.5
      assert hard.ease_factor == 2.35

      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-easy") |> render_click()

      easy = Vocabulary.get_user_progress(user.id, second.id)
      assert easy.status == "learning"
      assert easy.reps == 1
      assert easy.interval_days == 4.0
      assert easy.ease_factor == 2.65

      assert has_element?(view, "#flashcard-summary")
      assert has_element?(view, "#summary-hard-count", "1")
      assert has_element?(view, "#summary-easy-count", "1")
    end
  end
end
