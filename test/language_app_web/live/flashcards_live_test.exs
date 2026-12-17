defmodule LanguageAppWeb.FlashcardsLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Vocabulary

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
