defmodule LanguageAppWeb.ToneGuessLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Vocabulary

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/vocab/tone-guess")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture()}
    end

    test "shows the setup screen with HSK levels and the user's words option", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")

      assert has_element?(view, "#tone-guess-page")
      assert has_element?(view, "#tone-guess-setup")
      assert has_element?(view, "#tone-guess-back-link[href='/vocab']")

      for level <- 1..9 do
        assert has_element?(view, "#tone-guess-level-#{level}")
      end

      assert has_element?(view, "#tone-guess-my-words-button")
      assert view |> element("#tone-guess-my-words-count") |> render() =~ "No saved words"
      refute has_element?(view, "#tone-guess-arena")

      render_hook(view, "choose_level", %{"level" => "not-a-level"})
      assert has_element?(view, "#tone-guess-setup")
      refute has_element?(view, "#tone-guess-arena")
    end

    test "shows the empty state when the selected set has no tone pairs", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")

      view |> element("#tone-guess-level-1") |> render_click()

      assert has_element?(view, "#tone-guess-empty")
      assert view |> element("#tone-guess-empty") |> render() =~ "No tone pairs at HSK 1"
      assert has_element?(view, "#tone-guess-empty-change-set")
      assert has_element?(view, "#tone-guess-empty-back-link[href='/vocab']")
      refute has_element?(view, "#tone-guess-arena")

      view |> element("#tone-guess-empty-change-set") |> render_click()
      assert has_element?(view, "#tone-guess-setup")

      view |> element("#tone-guess-my-words-button") |> render_click()
      assert has_element?(view, "#tone-guess-empty")
      assert view |> element("#tone-guess-empty") |> render() =~ "No tone pairs in your words"
    end

    test "plays a tone pair, accepts a correct swipe, and shows the summary", %{
      conn: conn,
      user: user
    } do
      ma =
        dictionary_entry_fixture(%{
          simplified: "妈",
          pinyin: "mā",
          definitions: ["mother"],
          hsk_level: 1,
          audio_url: "seed/audio/words/ma1.mp3"
        })

      horse =
        dictionary_entry_fixture(%{
          simplified: "马",
          pinyin: "mǎ",
          definitions: ["horse"],
          hsk_level: 1,
          audio_url: "seed/audio/words/ma3.mp3"
        })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-level-1") |> render_click()

      assert has_element?(view, "#tone-guess-arena")
      assert has_element?(view, "#tone-guess-left")
      assert has_element?(view, "#tone-guess-right")
      assert has_element?(view, "#tone-guess-replay")
      assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")
      assert has_element?(view, "#tone-guess-selection-label", "HSK 1")
      assert has_element?(view, "#tone-guess-change-set")

      arena_html = view |> element("#tone-guess-arena") |> render()
      left_html = view |> element("#tone-guess-left") |> render()
      right_html = view |> element("#tone-guess-right") |> render()

      assert left_html =~ "mā" or left_html =~ "mǎ"
      assert right_html =~ "mā" or right_html =~ "mǎ"
      assert left_html =~ ma.simplified or left_html =~ horse.simplified
      assert arena_html =~ "data-audio-url"
      assert arena_html =~ "words/ma"

      target_word =
        if has_element?(view, "#tone-guess-arena[data-audio-text='妈']") do
          "妈"
        else
          "马"
        end

      target_side = if left_html =~ target_word, do: "left", else: "right"
      wrong_side = if target_side == "left", do: "right", else: "left"
      [_, question_id] = Regex.run(~r/data-question-id="([^"]+)"/, arena_html)

      # Advancing or answering with a stale id before answering is ignored.
      render_hook(view, "next", %{})
      render_hook(view, "answer", %{"side" => target_side, "question-id" => "stale"})
      refute has_element?(view, "#tone-guess-feedback")
      assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")

      view |> element("#tone-guess-#{target_side}") |> render_click()

      assert has_element?(view, "#tone-guess-feedback")
      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"
      assert has_element?(view, "#tone-guess-answer-word", target_word)
      assert has_element?(view, "#tone-guess-answer-pinyin")
      assert has_element?(view, "#tone-guess-next", "See results")
      assert has_element?(view, "#tone-guess-score", "1 correct / 1")

      # A duplicate/late answer after the question is answered does not change the score.
      render_hook(view, "answer", %{"side" => wrong_side, "question-id" => question_id})
      assert has_element?(view, "#tone-guess-score", "1 correct / 1")
      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"

      view |> element("#tone-guess-next") |> render_click()

      assert has_element?(view, "#tone-guess-summary")
      assert has_element?(view, "#tone-guess-summary-score", "1 of 1")
      assert has_element?(view, "#tone-guess-summary-selection", "HSK 1")
      assert has_element?(view, "#tone-guess-restart")
      assert has_element?(view, "#tone-guess-summary-change-set")
      refute has_element?(view, "#tone-guess-arena")

      view |> element("#tone-guess-restart") |> render_click()
      assert has_element?(view, "#tone-guess-arena")
      assert has_element?(view, "#tone-guess-selection-label", "HSK 1")

      view |> element("#tone-guess-change-set") |> render_click()
      assert has_element?(view, "#tone-guess-setup")
      refute has_element?(view, "#tone-guess-arena")
    end

    test "shows the correct word when the wrong card is chosen", %{conn: conn, user: user} do
      dictionary_entry_fixture(%{
        simplified: "妈",
        pinyin: "mā",
        definitions: ["mother"],
        hsk_level: 1
      })

      dictionary_entry_fixture(%{
        simplified: "马",
        pinyin: "mǎ",
        definitions: ["horse"],
        hsk_level: 1
      })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-level-1") |> render_click()

      left_html = view |> element("#tone-guess-left") |> render()
      arena_html = view |> element("#tone-guess-arena") |> render()

      target_word =
        if arena_html =~ "data-audio-text=\"妈\"" do
          "妈"
        else
          "马"
        end

      wrong_side = if left_html =~ target_word, do: "right", else: "left"

      view |> element("#tone-guess-#{wrong_side}") |> render_click()

      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Not quite"
      assert has_element?(view, "#tone-guess-answer-word", target_word)
      assert has_element?(view, "#tone-guess-score", "0 correct / 1")
      assert has_element?(view, "#tone-guess-next", "See results")
    end

    test "falls back to speech text when the target has no stored word audio", %{
      conn: conn,
      user: user
    } do
      dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ", hsk_level: 1})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-level-1") |> render_click()

      arena = view |> element("#tone-guess-arena") |> render()
      assert arena =~ "data-audio-url=\"\""
      assert arena =~ "data-audio-text="
    end

    test "filters rounds by the selected HSK level", %{conn: conn, user: user} do
      dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", hsk_level: 2})
      dictionary_entry_fixture(%{simplified: "树", pinyin: "shù", hsk_level: 2})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-level-1") |> render_click()

      cards = view |> element("#tone-guess-cards") |> render()
      assert cards =~ "妈"
      assert cards =~ "马"
      refute cards =~ "书"
      refute cards =~ "树"
      assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")

      view |> element("#tone-guess-change-set") |> render_click()
      view |> element("#tone-guess-level-2") |> render_click()

      cards = view |> element("#tone-guess-cards") |> render()
      assert cards =~ "书"
      assert cards =~ "树"
      refute cards =~ "妈"
      refute cards =~ "马"
      assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")
    end

    test "filters rounds to words in the user's vocabulary", %{conn: conn, user: user} do
      ma = dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā", hsk_level: 1})
      horse = dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", hsk_level: 1})
      dictionary_entry_fixture(%{simplified: "树", pinyin: "shù", hsk_level: 1})

      {:ok, _} = Vocabulary.mark_word(user.id, ma.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, horse.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")

      assert view |> element("#tone-guess-my-words-count") |> render() =~
               "2 words from your vocabulary"

      view |> element("#tone-guess-my-words-button") |> render_click()

      assert has_element?(view, "#tone-guess-selection-label", "My words")

      cards = view |> element("#tone-guess-cards") |> render()
      assert cards =~ "妈"
      assert cards =~ "马"
      refute cards =~ "书"
      refute cards =~ "树"
      assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")
    end

    test "shows an empty state when saved words do not form a tone pair", %{
      conn: conn,
      user: user
    } do
      ma = dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā", hsk_level: 1})
      book = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", hsk_level: 1})

      {:ok, _} = Vocabulary.mark_word(user.id, ma.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, book.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-my-words-button") |> render_click()

      assert has_element?(view, "#tone-guess-empty")
      assert view |> element("#tone-guess-empty") |> render() =~ "No tone pairs in your words"
    end

    test "advances through multiple rounds and accumulates the score", %{
      conn: conn,
      user: user
    } do
      for {a, b} <- [{"妈", "马"}, {"书", "树"}, {"猫", "毛"}] do
        pinyin_a = %{"妈" => "mā", "书" => "shū", "猫" => "māo"}[a]
        pinyin_b = %{"马" => "mǎ", "树" => "shù", "毛" => "máo"}[b]

        dictionary_entry_fixture(%{simplified: a, pinyin: pinyin_a, hsk_level: 1})
        dictionary_entry_fixture(%{simplified: b, pinyin: pinyin_b, hsk_level: 1})
      end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-level-1") |> render_click()

      for round <- 1..3 do
        assert has_element?(view, "#tone-guess-progress", "Question #{round} of 3")

        left_html = view |> element("#tone-guess-left") |> render()
        arena_html = view |> element("#tone-guess-arena") |> render()
        [_, target_word] = Regex.run(~r/data-audio-text="([^"]+)"/, arena_html)
        target_side = if left_html =~ target_word, do: "left", else: "right"

        view |> element("#tone-guess-#{target_side}") |> render_click()

        assert view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"
        assert has_element?(view, "#tone-guess-score", "#{round} correct / #{round}")
        view |> element("#tone-guess-next") |> render_click()
      end

      assert has_element?(view, "#tone-guess-summary")
      assert has_element?(view, "#tone-guess-summary-score", "3 of 3")
    end
  end
end
