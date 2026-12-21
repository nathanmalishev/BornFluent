defmodule LanguageAppWeb.ToneGuessLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.{SentenceRounds, TonePairs, TonePools}

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/vocab/tone-guess")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture()}
    end

    test "shows the setup screen with difficulty pools and the user's words option", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")

      assert has_element?(view, "#tone-guess-page")
      assert has_element?(view, "#tone-guess-setup")
      assert has_element?(view, "#tone-guess-back-link[href='/vocab']")
      assert has_element?(view, "#tone-guess-difficulties")

      for {difficulty, label} <- [
            {:easy, "Easy"},
            {:medium, "Medium"},
            {:hard, "Hard"},
            {:expert, "Expert"}
          ] do
        assert has_element?(view, "#tone-guess-difficulty-#{difficulty}")
        button_html = view |> element("#tone-guess-difficulty-#{difficulty}") |> render()
        assert button_html =~ label
        assert button_html =~ "100 words"
      end

      for level <- 1..9 do
        assert has_element?(view, "#tone-guess-sentence-level-#{level}")
      end

      assert has_element?(view, "#tone-guess-my-words-button")
      assert view |> element("#tone-guess-my-words-count") |> render() =~ "No saved words"
      refute has_element?(view, "#tone-guess-arena")

      render_hook(view, "choose_difficulty", %{"difficulty" => "not-a-level"})
      assert has_element?(view, "#tone-guess-setup")
      refute has_element?(view, "#tone-guess-arena")
    end

    test "shows the empty state when the selected set has no tone pairs", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")

      view |> element("#tone-guess-difficulty-easy") |> render_click()

      assert has_element?(view, "#tone-guess-empty")
      assert view |> element("#tone-guess-empty") |> render() =~ "No Easy tone pairs yet"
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
      pair =
        create_pool_pair(:easy, 0, %{
          audio_urls: ["seed/audio/words/pool-left.mp3", "seed/audio/words/pool-right.mp3"]
        })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-difficulty-easy") |> render_click()

      assert has_element?(view, "#tone-guess-arena")
      assert has_element?(view, "#tone-guess-left")
      assert has_element?(view, "#tone-guess-right")
      assert has_element?(view, "#tone-guess-replay")
      assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")
      assert has_element?(view, "#tone-guess-selection-label", "Easy")
      assert has_element?(view, "#tone-guess-change-set")

      arena_html = view |> element("#tone-guess-arena") |> render()
      left_html = view |> element("#tone-guess-left") |> render()
      right_html = view |> element("#tone-guess-right") |> render()

      assert left_html =~ pair.left.pinyin or left_html =~ pair.right.pinyin
      assert right_html =~ pair.left.pinyin or right_html =~ pair.right.pinyin
      assert left_html =~ pair.left.simplified or left_html =~ pair.right.simplified
      assert arena_html =~ "data-audio-url"
      assert arena_html =~ "words/pool"

      [_, target_word] = Regex.run(~r/data-audio-text="([^"]+)"/, arena_html)

      target_side = if left_html =~ target_word, do: "left", else: "right"
      wrong_side = if target_side == "left", do: "right", else: "left"
      [_, question_id] = Regex.run(~r/data-question-id="([^"]+)"/, arena_html)

      # Advancing or answering with a stale id before answering is ignored.
      render_hook(view, "next", %{})
      render_hook(view, "answer", %{"side" => target_side, "question-id" => "stale"})
      refute has_element?(view, "#tone-guess-feedback")
      refute has_element?(view, "#tone-guess-compare")
      refute has_element?(view, "#tone-guess-chart-left")
      refute has_element?(view, "#tone-guess-chart-right")
      assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")

      view |> element("#tone-guess-#{target_side}") |> render_click()

      assert has_element?(view, "#tone-guess-feedback")
      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"
      assert has_element?(view, "#tone-guess-answer-word", target_word)
      assert has_element?(view, "#tone-guess-answer-pinyin")
      assert has_element?(view, "#tone-guess-next", "See results")
      assert has_element?(view, "#tone-guess-score", "1 correct / 1")

      assert has_element?(view, "#tone-guess-compare")
      assert has_element?(view, "#tone-guess-compare-left")
      assert has_element?(view, "#tone-guess-compare-right")

      compare_left_html = view |> element("#tone-guess-compare-left") |> render()
      compare_right_html = view |> element("#tone-guess-compare-right") |> render()
      assert compare_left_html =~ "data-word-play"
      assert compare_right_html =~ "data-word-play"
      assert compare_left_html =~ "words/pool"
      assert compare_right_html =~ "words/pool"

      compare_html = view |> element("#tone-guess-compare") |> render()
      assert compare_html =~ pair.left.simplified
      assert compare_html =~ pair.right.simplified
      assert compare_html =~ "meaning of #{pair.left.simplified}"
      assert compare_html =~ "meaning of #{pair.right.simplified}"
      assert has_element?(view, "#tone-guess-compare-left-definition")
      assert has_element?(view, "#tone-guess-compare-right-definition")

      assert has_element?(view, "#tone-guess-chart-left[phx-hook='ToneGuessChart']")
      assert has_element?(view, "#tone-guess-chart-right[phx-hook='ToneGuessChart']")

      chart_left_html = view |> element("#tone-guess-chart-left") |> render()
      chart_right_html = view |> element("#tone-guess-chart-right") |> render()
      assert chart_left_html =~ "data-audio-url"
      assert chart_right_html =~ "data-audio-url"
      assert chart_left_html =~ "words/pool"
      assert chart_right_html =~ "words/pool"
      assert chart_left_html =~ "data-word-text="
      assert chart_right_html =~ "data-word-text="
      assert chart_left_html =~ "data-pinyin="
      assert chart_right_html =~ "data-pinyin="

      # A duplicate/late answer after the question is answered does not change the score.
      render_hook(view, "answer", %{"side" => wrong_side, "question-id" => question_id})
      assert has_element?(view, "#tone-guess-score", "1 correct / 1")
      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"

      view |> element("#tone-guess-next") |> render_click()

      assert has_element?(view, "#tone-guess-summary")
      assert has_element?(view, "#tone-guess-summary-score", "1 of 1")
      assert has_element?(view, "#tone-guess-summary-selection", "Easy")
      assert has_element?(view, "#tone-guess-restart")
      assert has_element?(view, "#tone-guess-summary-change-set")
      refute has_element?(view, "#tone-guess-arena")

      view |> element("#tone-guess-restart") |> render_click()
      assert has_element?(view, "#tone-guess-arena")
      assert has_element?(view, "#tone-guess-selection-label", "Easy")

      view |> element("#tone-guess-change-set") |> render_click()
      assert has_element?(view, "#tone-guess-setup")
      refute has_element?(view, "#tone-guess-arena")
    end

    test "shows the correct word when the wrong card is chosen", %{conn: conn, user: user} do
      create_pool_pair(:easy)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-difficulty-easy") |> render_click()

      left_html = view |> element("#tone-guess-left") |> render()
      arena_html = view |> element("#tone-guess-arena") |> render()
      [_, target_word] = Regex.run(~r/data-audio-text="([^"]+)"/, arena_html)

      wrong_side = if left_html =~ target_word, do: "right", else: "left"

      view |> element("#tone-guess-#{wrong_side}") |> render_click()

      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Not quite"
      assert has_element?(view, "#tone-guess-answer-word", target_word)
      assert has_element?(view, "#tone-guess-score", "0 correct / 1")
      assert has_element?(view, "#tone-guess-next", "See results")
      assert has_element?(view, "#tone-guess-compare-left")
      assert has_element?(view, "#tone-guess-compare-right")
      assert has_element?(view, "#tone-guess-compare-left-definition")
      assert has_element?(view, "#tone-guess-compare-right-definition")
      assert has_element?(view, "#tone-guess-chart-left[phx-hook='ToneGuessChart']")
      assert has_element?(view, "#tone-guess-chart-right[phx-hook='ToneGuessChart']")
    end

    test "falls back to speech text when the target has no stored word audio", %{
      conn: conn,
      user: user
    } do
      create_pool_pair(:easy)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-difficulty-easy") |> render_click()

      arena = view |> element("#tone-guess-arena") |> render()
      assert arena =~ "data-audio-url=\"\""
      assert arena =~ "data-audio-text="

      left_html = view |> element("#tone-guess-left") |> render()
      [_, target_word] = Regex.run(~r/data-audio-text="([^"]+)"/, arena)
      target_side = if left_html =~ target_word, do: "left", else: "right"

      view |> element("#tone-guess-#{target_side}") |> render_click()

      compare_left_html = view |> element("#tone-guess-compare-left") |> render()
      compare_right_html = view |> element("#tone-guess-compare-right") |> render()
      assert compare_left_html =~ ~s(data-audio-url="")
      assert compare_right_html =~ ~s(data-audio-url="")
      assert compare_left_html =~ ~s(data-audio-text=")
      assert compare_right_html =~ ~s(data-audio-text=")

      chart_left_html = view |> element("#tone-guess-chart-left") |> render()
      chart_right_html = view |> element("#tone-guess-chart-right") |> render()
      assert chart_left_html =~ ~s(data-audio-url="")
      assert chart_right_html =~ ~s(data-audio-url="")
      assert chart_left_html =~ ~s(data-word-text=")
      assert chart_right_html =~ ~s(data-word-text=")
    end

    test "filters rounds by the selected difficulty pool", %{conn: conn, user: user} do
      pairs = %{
        easy: create_pool_pair(:easy),
        medium: create_pool_pair(:medium),
        hard: create_pool_pair(:hard),
        expert: create_pool_pair(:expert)
      }

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")

      for {difficulty, label} <- [
            {:easy, "Easy"},
            {:medium, "Medium"},
            {:hard, "Hard"},
            {:expert, "Expert"}
          ] do
        if has_element?(view, "#tone-guess-change-set") do
          view |> element("#tone-guess-change-set") |> render_click()
        end

        view |> element("#tone-guess-difficulty-#{difficulty}") |> render_click()
        pair = Map.fetch!(pairs, difficulty)

        cards = view |> element("#tone-guess-cards") |> render()
        assert cards =~ pair.left.simplified
        assert cards =~ pair.right.simplified

        for {other_difficulty, other_pair} <- pairs, other_difficulty != difficulty do
          refute cards =~ other_pair.left.simplified
          refute cards =~ other_pair.right.simplified
        end

        assert has_element?(view, "#tone-guess-selection-label", label)
        assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")
      end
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
      my_words_path = assert_patch(view)
      query = my_words_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert query["set"] == "my"

      assert has_element?(view, "#tone-guess-selection-label", "My words")

      cards = view |> element("#tone-guess-cards") |> render()
      assert cards =~ "妈"
      assert cards =~ "马"
      refute cards =~ "书"
      refute cards =~ "树"
      assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(my_words_path)
      assert has_element?(reloaded, "#tone-guess-selection-label", "My words")
      reloaded_cards = reloaded |> element("#tone-guess-cards") |> render()
      assert reloaded_cards =~ "妈"
      assert reloaded_cards =~ "马"
    end

    test "keeps a My words session stable when saved vocabulary changes mid-session", %{
      conn: conn,
      user: user
    } do
      ma = dictionary_entry_fixture(%{simplified: "妈", pinyin: "mā", hsk_level: 1})
      horse = dictionary_entry_fixture(%{simplified: "马", pinyin: "mǎ", hsk_level: 1})
      book = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", hsk_level: 1})
      tree = dictionary_entry_fixture(%{simplified: "树", pinyin: "shù", hsk_level: 1})

      {:ok, _} = Vocabulary.mark_word(user.id, ma.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, horse.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-my-words-button") |> render_click()
      session_path = assert_patch(view)
      session_query = session_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()

      assert session_query["words"] ==
               ma.id |> then(&Enum.sort([&1, horse.id])) |> Enum.join(",")

      arena = view |> element("#tone-guess-arena") |> render()
      left = view |> element("#tone-guess-left") |> render()
      [_, target_word] = Regex.run(~r/data-audio-text="([^"]+)"/, arena)
      target_side = if left =~ target_word, do: "left", else: "right"

      view |> element("#tone-guess-#{target_side}") |> render_click()
      assert_patch(view)
      view |> element("#tone-guess-next") |> render_click()
      summary_path = assert_patch(view)

      # Saving a new tone pair changes the user's vocabulary, but the existing
      # session URL keeps the original entry snapshot.
      {:ok, _} = Vocabulary.mark_word(user.id, book.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, tree.id, "known")

      {:ok, restored, _html} = conn |> log_in_user(user) |> live(summary_path)
      assert has_element?(restored, "#tone-guess-summary")
      assert has_element?(restored, "#tone-guess-summary-score", "1 of 1")
      refute has_element?(restored, "#tone-guess-arena")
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

    test "stores session state in URL params and restores it after reload", %{
      conn: conn,
      user: user
    } do
      create_pool_pair(:easy)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-difficulty-easy") |> render_click()

      session_path = assert_patch(view)
      query = session_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert query["set"] == "difficulty"
      assert query["level"] == "easy"
      assert query["q"] == "0"
      assert is_binary(query["seed"])

      arena = view |> element("#tone-guess-arena") |> render()
      left = view |> element("#tone-guess-left") |> render()
      [_, target_word] = Regex.run(~r/data-audio-text="([^"]+)"/, arena)
      [_, question_id] = Regex.run(~r/data-question-id="([^"]+)"/, arena)
      target_side = if left =~ target_word, do: "left", else: "right"

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(session_path)
      reloaded_arena = reloaded |> element("#tone-guess-arena") |> render()
      assert reloaded_arena =~ ~s(data-question-id="#{question_id}")
      assert reloaded_arena =~ ~s(data-audio-text="#{target_word}")

      reloaded |> element("#tone-guess-#{target_side}") |> render_click()
      answered_path = assert_patch(reloaded)
      answered_query = answered_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert answered_query["q"] == "0"
      assert answered_query["picked"] == target_side
      assert answered_query["c"] == "1"

      {:ok, answered_view, _html} = conn |> log_in_user(user) |> live(answered_path)
      assert answered_view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"
      assert has_element?(answered_view, "#tone-guess-score", "1 correct / 1")
      assert has_element?(answered_view, "#tone-guess-progress", "Question 1 of 1")
      assert has_element?(answered_view, "#tone-guess-compare-left")
      assert has_element?(answered_view, "#tone-guess-compare-right")
      assert has_element?(answered_view, "#tone-guess-compare-left-definition")
      assert has_element?(answered_view, "#tone-guess-compare-right-definition")
      assert has_element?(answered_view, "#tone-guess-chart-left")
      assert has_element?(answered_view, "#tone-guess-chart-right")

      answered_view |> element("#tone-guess-next") |> render_click()
      summary_path = assert_patch(answered_view)
      summary_query = summary_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert summary_query["q"] == "1"
      assert summary_query["c"] == "1"
      refute Map.has_key?(summary_query, "picked")

      {:ok, summary_view, _html} = conn |> log_in_user(user) |> live(summary_path)
      assert has_element?(summary_view, "#tone-guess-summary")
      assert has_element?(summary_view, "#tone-guess-summary-score", "1 of 1")

      summary_view |> element("#tone-guess-restart") |> render_click()
      restarted_path = assert_patch(summary_view)
      restarted_query = restarted_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert restarted_query["q"] == "0"
      refute Map.has_key?(restarted_query, "picked")
      refute Map.has_key?(restarted_query, "c")

      {:ok, restarted_view, _html} = conn |> log_in_user(user) |> live(restarted_path)
      assert has_element?(restarted_view, "#tone-guess-arena")
      refute has_element?(restarted_view, "#tone-guess-feedback")
    end

    test "canonicalizes invalid tone guess params back to the setup screen", %{
      conn: conn,
      user: user
    } do
      conn = log_in_user(conn, user)

      assert {:error, {:live_redirect, %{to: "/vocab/tone-guess"}}} =
               live(conn, "/vocab/tone-guess?set=hsk&level=99&q=5&picked=left&c=99")

      assert {:error, {:live_redirect, %{to: "/vocab/tone-guess"}}} =
               live(conn, "/vocab/tone-guess?set=difficulty&level=impossible&q=0")

      assert {:error, {:live_redirect, %{to: "/vocab/tone-guess"}}} =
               live(conn, "/vocab/tone-guess?set=sentence&level=99&q=0")

      {:ok, view, _html} = live(conn, ~p"/vocab/tone-guess")
      assert has_element?(view, "#tone-guess-setup")
    end

    test "canonicalizes legacy HSK URLs to the matching difficulty level", %{
      conn: conn,
      user: user
    } do
      conn = log_in_user(conn, user)

      assert {:error, {:live_redirect, %{to: to}}} =
               live(conn, "/vocab/tone-guess?set=hsk&level=1&seed=42&q=0")

      query = to |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert query["set"] == "difficulty"
      assert query["level"] == "easy"
      assert query["seed"] == "42"
      assert query["q"] == "0"
    end

    test "advances through multiple rounds and accumulates the score", %{
      conn: conn,
      user: user
    } do
      for index <- 0..2 do
        create_pool_pair(:easy, index)
      end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-difficulty-easy") |> render_click()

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

    test "shows sentence mode HSK level options on setup", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")

      assert has_element?(view, "#tone-guess-sentence-levels")

      for level <- 1..9 do
        assert has_element?(view, "#tone-guess-sentence-level-#{level}")
      end

      render_hook(view, "choose_sentence_level", %{"level" => "99"})
      assert has_element?(view, "#tone-guess-setup")
    end

    test "shows the empty state when an HSK level has no sentence questions", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")

      view |> element("#tone-guess-sentence-level-1") |> render_click()

      assert has_element?(view, "#tone-guess-empty")
      assert view |> element("#tone-guess-empty") |> render() =~ "No sentence questions at HSK 1"

      view |> element("#tone-guess-empty-change-set") |> render_click()
      assert has_element?(view, "#tone-guess-setup")
    end

    test "plays a one-blank sentence, accepts a correct answer, and restores it from URL", %{
      conn: conn,
      user: user
    } do
      fixture =
        create_sentence_question(%{audio_url: "seed/audio/test/sentence-1.mp3"})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-sentence-level-1") |> render_click()

      session_path = assert_patch(view)
      query = session_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert query["set"] == "sentence"
      assert query["level"] == "1"
      assert query["q"] == "0"
      assert is_binary(query["seed"])

      assert has_element?(view, "#tone-guess-sentence-arena")
      assert has_element?(view, "#tone-guess-selection-label", "HSK 1 sentences")
      assert has_element?(view, "#tone-guess-progress", "Question 1 of 1")
      assert has_element?(view, "#tone-guess-blank-0", "＿＿")
      assert has_element?(view, "#tone-guess-blank-0-option-#{fixture.book.id}")
      assert has_element?(view, "#tone-guess-blank-0-option-#{fixture.tree.id}")

      sentence_html = view |> element("#tone-guess-sentence-text") |> render()
      refute sentence_html =~ "书"

      arena_html = view |> element("#tone-guess-sentence-arena") |> render()
      assert arena_html =~ "data-audio-url"
      assert arena_html =~ "/uploads/"
      assert arena_html =~ ~s(data-audio-text="书。")
      [_, question_id] = Regex.run(~r/data-question-id="([^"]+)"/, arena_html)

      render_hook(view, "answer_sentence", %{
        "blank" => "0",
        "entry-id" => "999999",
        "question-id" => question_id
      })

      render_hook(view, "answer_sentence", %{
        "blank" => "5",
        "entry-id" => Integer.to_string(fixture.book.id),
        "question-id" => question_id
      })

      render_hook(view, "answer_sentence", %{
        "blank" => "0",
        "entry-id" => Integer.to_string(fixture.book.id),
        "question-id" => "stale"
      })

      refute has_element?(view, "#tone-guess-feedback")
      assert has_element?(view, "#tone-guess-blank-0", "＿＿")

      view |> element("#tone-guess-blank-0-option-#{fixture.book.id}") |> render_click()
      answered_path = assert_patch(view)
      answered_query = answered_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert answered_query["q"] == "0"
      assert answered_query["ans"] == Integer.to_string(fixture.book.id)
      assert answered_query["c"] == "1"

      assert has_element?(view, "#tone-guess-feedback")
      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"
      assert has_element?(view, "#tone-guess-blank-0", "书")
      assert has_element?(view, "#tone-guess-sentence-answer-0", "书")
      assert has_element?(view, "#tone-guess-score", "1 correct / 1")

      render_hook(view, "answer_sentence", %{
        "blank" => "0",
        "entry-id" => Integer.to_string(fixture.tree.id),
        "question-id" => question_id
      })

      assert has_element?(view, "#tone-guess-score", "1 correct / 1")
      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(answered_path)
      assert reloaded |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"
      assert has_element?(reloaded, "#tone-guess-blank-0", "书")
      assert has_element?(reloaded, "#tone-guess-score", "1 correct / 1")

      reloaded |> element("#tone-guess-next") |> render_click()
      summary_path = assert_patch(reloaded)
      summary_query = summary_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert summary_query["q"] == "1"
      refute Map.has_key?(summary_query, "ans")

      {:ok, summary_view, _html} = conn |> log_in_user(user) |> live(summary_path)
      assert has_element?(summary_view, "#tone-guess-summary")
      assert has_element?(summary_view, "#tone-guess-summary-score", "1 of 1")
      assert has_element?(summary_view, "#tone-guess-summary-selection", "HSK 1 sentences")

      summary_view |> element("#tone-guess-restart") |> render_click()
      restarted_path = assert_patch(summary_view)
      restarted_query = restarted_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert restarted_query["set"] == "sentence"
      assert restarted_query["level"] == "1"
      assert restarted_query["q"] == "0"

      {:ok, restarted_view, _html} = conn |> log_in_user(user) |> live(restarted_path)
      assert has_element?(restarted_view, "#tone-guess-sentence-arena")
    end

    test "marks a wrong sentence word and falls back to speech text without audio", %{
      conn: conn,
      user: user
    } do
      fixture = create_sentence_question()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/tone-guess")
      view |> element("#tone-guess-sentence-level-1") |> render_click()
      assert_patch(view)

      arena_html = view |> element("#tone-guess-sentence-arena") |> render()
      assert arena_html =~ ~s(data-audio-url="")
      assert arena_html =~ ~s(data-audio-text="书。")

      view |> element("#tone-guess-blank-0-option-#{fixture.tree.id}") |> render_click()

      answered_path = assert_patch(view)
      answered_query = answered_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert answered_query["ans"] == Integer.to_string(fixture.tree.id)
      assert answered_query["c"] == nil

      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Not quite"
      assert has_element?(view, "#tone-guess-blank-0", "树")
      assert has_element?(view, "#tone-guess-sentence-answer-0", "书")
      assert has_element?(view, "#tone-guess-score", "0 correct / 1")

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(answered_path)
      assert reloaded |> element("#tone-guess-feedback-title") |> render() =~ "Not quite"
      assert has_element?(reloaded, "#tone-guess-blank-0", "树")
      assert has_element?(reloaded, "#tone-guess-score", "0 correct / 1")
    end

    test "requires both missing sentence words to be correct", %{conn: conn, user: user} do
      fixture = create_two_blank_question()
      seed = find_two_blank_seed()
      path = "/vocab/tone-guess?set=sentence&level=1&seed=#{seed}&q=0"

      {:ok, view, _html} = conn |> log_in_user(user) |> live(path)

      view |> element("#tone-guess-blank-0-option-#{fixture.book.id}") |> render_click()
      assert_patch(view)

      view |> element("#tone-guess-blank-1-option-#{fixture.horse.id}") |> render_click()
      answered_path = assert_patch(view)

      answered_query = answered_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert answered_query["ans"] == "#{fixture.book.id},#{fixture.horse.id}"
      assert answered_query["c"] == nil

      assert view |> element("#tone-guess-feedback-title") |> render() =~ "Not quite"
      assert has_element?(view, "#tone-guess-blank-0", "书")
      assert has_element?(view, "#tone-guess-blank-1", "马")
      assert has_element?(view, "#tone-guess-sentence-answer-0", "书")
      assert has_element?(view, "#tone-guess-sentence-answer-1", "妈")
      assert has_element?(view, "#tone-guess-score", "0 correct / 1")

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(answered_path)
      assert reloaded |> element("#tone-guess-feedback-title") |> render() =~ "Not quite"
      assert has_element?(reloaded, "#tone-guess-blank-1", "马")
      assert has_element?(reloaded, "#tone-guess-score", "0 correct / 1")
    end

    test "handles two missing words and persists partial selections in the URL", %{
      conn: conn,
      user: user
    } do
      fixture = create_two_blank_question()
      seed = find_two_blank_seed()

      path = "/vocab/tone-guess?set=sentence&level=1&seed=#{seed}&q=0"
      {:ok, view, _html} = conn |> log_in_user(user) |> live(path)

      assert has_element?(view, "#tone-guess-blank-options-0")
      assert has_element?(view, "#tone-guess-blank-options-1")
      assert has_element?(view, "#tone-guess-blank-0", "＿＿")
      assert has_element?(view, "#tone-guess-blank-1", "＿＿")
      assert has_element?(view, "#tone-guess-blank-0-option-#{fixture.book.id}")
      assert has_element?(view, "#tone-guess-blank-1-option-#{fixture.mother.id}")

      view |> element("#tone-guess-blank-0-option-#{fixture.book.id}") |> render_click()
      partial_path = assert_patch(view)
      partial_query = partial_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert partial_query["ans"] == "#{fixture.book.id},"
      assert partial_query["c"] == nil

      refute has_element?(view, "#tone-guess-feedback")
      assert has_element?(view, "#tone-guess-blank-0", "书")
      assert has_element?(view, "#tone-guess-blank-1", "＿＿")

      {:ok, partial_view, _html} = conn |> log_in_user(user) |> live(partial_path)
      assert has_element?(partial_view, "#tone-guess-blank-0", "书")
      assert has_element?(partial_view, "#tone-guess-blank-1", "＿＿")
      refute has_element?(partial_view, "#tone-guess-feedback")

      partial_view |> element("#tone-guess-blank-1-option-#{fixture.mother.id}") |> render_click()
      answered_path = assert_patch(partial_view)
      answered_query = answered_path |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert answered_query["ans"] == "#{fixture.book.id},#{fixture.mother.id}"
      assert answered_query["c"] == "1"

      assert partial_view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"
      assert has_element?(partial_view, "#tone-guess-blank-0", "书")
      assert has_element?(partial_view, "#tone-guess-blank-1", "妈")
      assert has_element?(partial_view, "#tone-guess-sentence-answer-0", "书")
      assert has_element?(partial_view, "#tone-guess-sentence-answer-1", "妈")
      assert has_element?(partial_view, "#tone-guess-score", "1 correct / 1")

      {:ok, answered_view, _html} = conn |> log_in_user(user) |> live(answered_path)
      assert answered_view |> element("#tone-guess-feedback-title") |> render() =~ "Correct!"
      assert has_element?(answered_view, "#tone-guess-blank-0", "书")
      assert has_element?(answered_view, "#tone-guess-blank-1", "妈")
    end
  end

  defp create_pool_pair(level, index \\ 0, opts \\ %{}) do
    {left_word, right_word} = Enum.at(pool_pairs(level), index)
    audio_urls = Map.get(opts, :audio_urls, [nil, nil])

    left =
      dictionary_entry_from_pool(left_word, Enum.at(audio_urls, 0))

    right =
      dictionary_entry_from_pool(right_word, Enum.at(audio_urls, 1))

    %{left: left, right: right}
  end

  defp pool_pairs(level) do
    TonePools.words(level)
    |> Enum.group_by(&TonePairs.base_pinyin(&1.pinyin))
    |> Enum.sort_by(fn {base, _words} -> base end)
    |> Enum.flat_map(fn {_base, words} ->
      pair =
        Enum.find_value(words, fn left ->
          Enum.find_value(words, fn right ->
            if left.simplified != right.simplified and
                 TonePairs.tone_signature(left.pinyin) != TonePairs.tone_signature(right.pinyin) do
              {left, right}
            end
          end)
        end)

      if pair, do: [pair], else: []
    end)
  end

  defp dictionary_entry_from_pool(word, audio_url) do
    attrs = %{
      simplified: word.simplified,
      pinyin: word.pinyin,
      definitions: ["meaning of #{word.simplified}"],
      hsk_level: word.hsk_level || 1
    }

    attrs = if is_binary(audio_url), do: Map.put(attrs, :audio_url, audio_url), else: attrs
    dictionary_entry_fixture(attrs)
  end

  defp create_sentence_question(opts \\ %{}) do
    level = Map.get(opts, :hsk_level, 1)

    book =
      dictionary_entry_fixture(%{
        simplified: "书",
        pinyin: "shū",
        definitions: ["book"],
        hsk_level: level
      })

    tree =
      dictionary_entry_fixture(%{
        simplified: "树",
        pinyin: "shù",
        definitions: ["tree"],
        hsk_level: level
      })

    story = story_fixture(%{status: "published", hsk_level: level})
    chapter = chapter_fixture(story)

    sentence_attrs = %{zh_text: "书。", pinyin: "shū.", en_text: "Book."}

    sentence_attrs =
      case Map.get(opts, :audio_url) do
        url when is_binary(url) -> Map.put(sentence_attrs, :audio_url, url)
        _ -> sentence_attrs
      end

    sentence = sentence_fixture(chapter, sentence_attrs)

    token_fixture(sentence, %{
      position: 0,
      surface: "书",
      pinyin: "shū",
      dictionary_entry_id: book.id,
      hsk_level: level,
      char_start: 0,
      char_end: 1
    })

    %{book: book, tree: tree, sentence: sentence, story: story, chapter: chapter}
  end

  defp create_two_blank_question do
    book =
      dictionary_entry_fixture(%{
        simplified: "书",
        pinyin: "shū",
        definitions: ["book"],
        hsk_level: 1
      })

    tree =
      dictionary_entry_fixture(%{
        simplified: "树",
        pinyin: "shù",
        definitions: ["tree"],
        hsk_level: 1
      })

    mother =
      dictionary_entry_fixture(%{
        simplified: "妈",
        pinyin: "mā",
        definitions: ["mother"],
        hsk_level: 1
      })

    horse =
      dictionary_entry_fixture(%{
        simplified: "马",
        pinyin: "mǎ",
        definitions: ["horse"],
        hsk_level: 1
      })

    story = story_fixture(%{status: "published", hsk_level: 1})
    chapter = chapter_fixture(story)

    sentence =
      sentence_fixture(chapter, %{zh_text: "书妈。", pinyin: "shū mā.", en_text: "Book mom."})

    token_fixture(sentence, %{
      position: 0,
      surface: "书",
      pinyin: "shū",
      dictionary_entry_id: book.id,
      hsk_level: 1,
      char_start: 0,
      char_end: 1
    })

    token_fixture(sentence, %{
      position: 1,
      surface: "妈",
      pinyin: "mā",
      dictionary_entry_id: mother.id,
      hsk_level: 1,
      char_start: 1,
      char_end: 2
    })

    %{book: book, tree: tree, mother: mother, horse: horse, sentence: sentence}
  end

  defp find_two_blank_seed do
    seed =
      Enum.find(1..100, fn seed ->
        case SentenceRounds.list_rounds(hsk_level: 1, seed: seed) do
          [%{blanks: blanks}] -> length(blanks) == 2
          _ -> false
        end
      end)

    assert is_integer(seed)
    seed
  end
end
