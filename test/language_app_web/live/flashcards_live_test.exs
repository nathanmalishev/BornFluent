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

    test "Russian review excludes Chinese due cards and passes Russian locale metadata", %{
      conn: conn,
      user: user
    } do
      ru_entry =
        dictionary_entry_fixture(%{
          language_code: "ru",
          simplified: "привет",
          pinyin: "приве́т",
          definitions: ["hello"],
          hsk_level: 1
        })

      zh_entry =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          hsk_level: 1
        })

      {:ok, _} = Vocabulary.mark_word(user.id, ru_entry.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, zh_entry.id, "needs_practice")

      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, "/ru/vocab/review")

      assert has_element?(view, "#flashcard-study[data-text='привет']")
      refute render(view) =~ "你好"

      {:ok, retry_view, _html} =
        live(
          conn,
          "/ru/vocab/review?requeue=#{zh_entry.id}&order=#{zh_entry.id}&completed=0&total=1&seed=42"
        )

      refute render(retry_view) =~ "你好"
    end

    test "French review excludes Chinese due cards, shows CEFR labels, and hides pinyin", %{
      conn: conn,
      user: user
    } do
      fr_entry =
        dictionary_entry_fixture(%{
          language_code: "fr",
          simplified: "bonjour",
          pinyin: "",
          definitions: ["hello"],
          hsk_level: 1
        })

      zh_entry =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          hsk_level: 1
        })

      {:ok, _} = Vocabulary.mark_word(user.id, fr_entry.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, zh_entry.id, "needs_practice")

      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, "/fr/vocab/review?level=1")

      assert has_element?(view, "#flashcard-study[data-text='bonjour']")
      refute render(view) =~ "你好"
      assert view |> element("#flashcard-level-1") |> render() =~ "A1"
      refute view |> element("#flashcard-level-1") |> render() =~ "HSK"
      assert has_element?(view, "#flashcard-level-label", "A1")
      assert view |> element("#flashcard") |> render() =~ "bonjour"

      refute has_element?(view, "#flashcard-pinyin")
      view |> element("#show-answer-button") |> render_click()
      assert has_element?(view, "#rate-good")
      refute has_element?(view, "#flashcard-pinyin")

      {:ok, retry_view, _html} =
        live(
          conn,
          "/fr/vocab/review?requeue=#{zh_entry.id}&order=#{zh_entry.id}&completed=0&total=1&seed=42"
        )

      refute render(retry_view) =~ "你好"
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

      current = displayed_entry(view, [first, second])
      other = if current.id == first.id, do: second, else: first

      assert has_element?(view, "#flashcards-page")
      assert has_element?(view, "#flashcard")
      assert view |> element("#flashcard") |> render() =~ current.simplified
      assert view |> element("#flashcard") |> render() =~ "HSK #{current.hsk_level}"
      assert has_element?(view, "#show-answer-button")
      refute has_element?(view, "#rate-good")
      refute has_element?(view, "#rate-again")
      assert view |> element("#flashcard-progress") |> render() =~ "0 of 2"

      view |> element("#show-answer-button") |> render_click()

      card_html = view |> element("#flashcard") |> render()
      assert card_html =~ current.pinyin
      assert card_html =~ hd(current.definitions)
      assert has_element?(view, "#rate-again")
      assert has_element?(view, "#rate-hard")
      assert has_element?(view, "#rate-good")
      assert has_element?(view, "#rate-easy")
      refute has_element?(view, "#show-answer-button")

      view |> element("#rate-good") |> render_click()

      progress = Vocabulary.get_user_progress(user.id, current.id)
      assert progress.status == "learning"
      assert progress.reps == 1
      assert progress.interval_days == 1.0
      assert progress.ease_factor == 2.5
      assert DateTime.compare(progress.due_at, DateTime.utc_now()) == :gt

      # Advanced to the second card, answer hidden again.
      assert view |> element("#flashcard") |> render() =~ other.simplified
      assert has_element?(view, "#show-answer-button")
      refute has_element?(view, "#rate-good")
      assert view |> element("#flashcard-progress") |> render() =~ "1 of 2"

      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-again") |> render_click()

      progress2 = Vocabulary.get_user_progress(user.id, other.id)
      assert progress2.status == "needs_practice"
      assert progress2.lapses == 1
      assert progress2.reps == 0
      assert progress2.interval_days < 0.01
      assert DateTime.compare(progress2.due_at, DateTime.utc_now()) == :gt

      # Rating Again re-inserts the card instead of finishing the session.
      refute has_element?(view, "#flashcard-summary")
      assert has_element?(view, "#flashcard")
      assert view |> element("#flashcard") |> render() =~ other.simplified
      assert has_element?(view, "#show-answer-button")
      assert view |> element("#flashcard-progress") |> render() =~ "2 of 2"
      assert view |> element("#flashcard-remaining") |> render() =~ "1 remaining"

      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-good") |> render_click()

      assert has_element?(view, "#flashcard-summary")
      assert has_element?(view, "#flashcards-summary-back-link[href='/vocab']")
      refute has_element?(view, "#flashcard")
      assert has_element?(view, "#summary-good-count", "2")
      assert has_element?(view, "#summary-again-count", "1")
      assert has_element?(view, "#summary-hard-count", "0")
    end

    test "again-rated cards are requeued and persist across reload",
         %{conn: conn, user: user} do
      first = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      second = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})

      {:ok, _} = Vocabulary.mark_word(user.id, first.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, second.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      current = displayed_entry(view, [first, second])
      other = if current.id == first.id, do: second, else: first

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-again") |> render_click()

      assert view |> element("#flashcard") |> render() =~ other.simplified
      assert view |> element("#flashcard-progress") |> render() =~ "1 of 2"
      assert view |> element("#flashcard-remaining") |> render() =~ "2 remaining"
      assert has_element?(view, "#show-answer-button")

      requeued_path = assert_patch(view)
      requeue_query = URI.parse(requeued_path).query |> URI.decode_query()
      assert requeue_query["card"] == to_string(other.id)
      assert requeue_query["requeue"] == to_string(current.id)
      assert requeue_query["order"] == "#{other.id},#{current.id}"
      assert requeue_query["completed"] == "0"

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-good") |> render_click()

      assert view |> element("#flashcard") |> render() =~ current.simplified
      assert view |> element("#flashcard-progress") |> render() =~ "2 of 2"
      assert view |> element("#flashcard-remaining") |> render() =~ "1 remaining"

      after_second_path = assert_patch(view)
      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(after_second_path)
      assert reloaded |> element("#flashcard") |> render() =~ current.simplified
      assert has_element?(reloaded, "#show-answer-button")

      reloaded |> element("#show-answer-button") |> render_click()
      reloaded |> element("#rate-again") |> render_click()

      refute has_element?(reloaded, "#flashcard-summary")
      assert reloaded |> element("#flashcard") |> render() =~ current.simplified
      assert reloaded |> element("#flashcard-progress") |> render() =~ "2 of 2"
      assert reloaded |> element("#flashcard-remaining") |> render() =~ "1 remaining"

      reloaded |> element("#show-answer-button") |> render_click()
      reloaded |> element("#rate-good") |> render_click()

      assert has_element?(reloaded, "#flashcard-summary")
      assert has_element?(reloaded, "#summary-good-count", "2")
      assert has_element?(reloaded, "#summary-hard-count", "0")
      assert has_element?(reloaded, "#summary-again-count", "2")
    end

    test "feeds requeued cards back into the queue instead of the end", %{
      conn: conn,
      user: user
    } do
      entries =
        for _ <- 1..6 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
          entry
        end

      entries_by_id = Map.new(entries, &{to_string(&1.id), &1})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")
      current = displayed_entry(view, entries)

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-again") |> render_click()

      again_path = assert_patch(view)
      again_query = URI.parse(again_path).query |> URI.decode_query()
      again_order = String.split(again_query["order"], ",")

      assert length(again_order) == 6
      assert again_query["requeue"] == to_string(current.id)
      again_index = Enum.find_index(again_order, &(&1 == to_string(current.id)))
      assert again_index >= 4
      assert again_index <= 5
      assert hd(again_order) != to_string(current.id)

      next_entry = entries_by_id[hd(again_order)]
      assert view |> element("#flashcard") |> render() =~ next_entry.simplified

      # Reloading restores the exact interleaved queue order.
      {:ok, restored, _html} = conn |> log_in_user(user) |> live(again_path)
      assert restored |> element("#flashcard") |> render() =~ next_entry.simplified

      # Hard removes the card from this session instead of requeuing it.
      restored |> element("#show-answer-button") |> render_click()
      assert_patch(restored)
      restored |> element("#rate-hard") |> render_click()
      hard_path = assert_patch(restored)
      hard_query = URI.parse(hard_path).query |> URI.decode_query()
      hard_order = String.split(hard_query["order"], ",")

      assert length(hard_order) == 5
      assert hard_query["requeue"] == to_string(current.id)
      refute to_string(next_entry.id) in hard_order

      assert restored |> element("#flashcard") |> render() =~
               entries_by_id[hd(hard_order)].simplified
    end

    test "requeues again-rated cards 4 to 10 cards away when enough cards remain", %{
      conn: conn,
      user: user
    } do
      entries =
        for _ <- 1..50 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
          entry
        end

      entries_by_id = Map.new(entries, &{Integer.to_string(&1.id), &1})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      # Move 10 cards into the queue so plenty of cards remain.
      for _ <- 1..10 do
        view |> element("#show-answer-button") |> render_click()
        assert_patch(view)
        view |> element("#rate-good") |> render_click()
        assert_patch(view)
      end

      assert has_element?(view, "#flashcard-progress", "10 of 50")

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)

      again_button = view |> element("#rate-again") |> render()
      [_, again_entry_id] = Regex.run(~r/phx-value-entry-id="(\d+)"/, again_button)

      view |> element("#rate-again") |> render_click()
      again_path = assert_patch(view)
      again_query = URI.parse(again_path).query |> URI.decode_query()
      again_order = String.split(again_query["order"], ",")

      assert again_query["requeue"] == again_entry_id
      assert length(again_order) == 40

      again_index = Enum.find_index(again_order, &(&1 == again_entry_id))
      assert again_index >= 4
      assert again_index <= 10

      # Reloading restores the same spaced placement.
      {:ok, restored, _html} = conn |> log_in_user(user) |> live(again_path)
      assert has_element?(restored, "#flashcard-progress", "11 of 50")
      assert current_hanzi(restored) == entries_by_id[hd(again_order)].simplified

      for _ <- 1..again_index do
        restored |> element("#show-answer-button") |> render_click()
        assert_patch(restored)
        restored |> element("#rate-good") |> render_click()
        assert_patch(restored)
      end

      assert current_hanzi(restored) == entries_by_id[again_entry_id].simplified
    end

    test "only the show-answer button reveals the card", %{conn: conn, user: user} do
      entry =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"]
        })

      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      refute has_element?(view, "#flashcard-pinyin")
      refute has_element?(view, "#rate-good")

      # The card itself (and its contents) has no reveal handler; only the
      # Show answer button triggers reveal.
      refute has_element?(view, "#flashcard[phx-click]")

      triggers =
        view
        |> element("#flashcard")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("[phx-click='reveal']")

      assert LazyHTML.attribute(triggers, "id") == ["show-answer-button"]

      assert triggers |> LazyHTML.query("#show-answer-button") |> LazyHTML.text() |> String.trim() ==
               "Show answer"

      assert has_element?(view, "#show-answer-button")
      refute has_element?(view, "#flashcard-pinyin")
      refute has_element?(view, "#rate-good")

      view |> element("#show-answer-button") |> render_click()
      assert has_element?(view, "#flashcard-pinyin", "píng guǒ")
      assert has_element?(view, "#rate-good")
      refute has_element?(view, "#show-answer-button")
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

      current = displayed_entry(view, [first, second])
      other = if current.id == first.id, do: second, else: first

      # Rating an unrevealed card is ignored even with a matching entry id.
      render_hook(view, "rate", %{
        "rating" => "good",
        "entry-id" => to_string(current.id)
      })

      current_progress = Vocabulary.get_user_progress(user.id, current.id)
      assert current_progress.status == "needs_practice"
      assert current_progress.reps == 0
      assert has_element?(view, "#show-answer-button")

      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-good") |> render_click()

      # Simulate a second tap event from the previous card arriving after the
      # queue advanced to the next (unrevealed) card.
      render_hook(view, "rate", %{
        "rating" => "good",
        "entry-id" => to_string(current.id)
      })

      other_progress = Vocabulary.get_user_progress(user.id, other.id)
      assert other_progress.status == "needs_practice"
      assert other_progress.reps == 0
      assert other_progress.lapses == 0
      assert DateTime.compare(other_progress.due_at, DateTime.utc_now()) != :gt

      # Still showing the unrevealed second card; progress was not advanced.
      assert view |> element("#flashcard") |> render() =~ other.simplified
      assert has_element?(view, "#show-answer-button")
      refute has_element?(view, "#rate-good")
      assert view |> element("#flashcard-progress") |> render() =~ "1 of 2"

      # A second stale event for the same card id is also ignored after reveal.
      view |> element("#show-answer-button") |> render_click()

      render_hook(view, "rate", %{
        "rating" => "easy",
        "entry-id" => to_string(current.id)
      })

      other_still = Vocabulary.get_user_progress(user.id, other.id)
      assert other_still.status == "needs_practice"
      assert other_still.reps == 0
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

    test "shows the story sentence after the background linker links an imported word", %{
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
        dictionary_entry_id: nil,
        hsk_level: 1
      })

      {:ok, _report} = Vocabulary.import_words(user.id, "苹果", status: "learning")
      assert Vocabulary.get_user_progress(user.id, entry.id).reference_sentence_id == nil

      assert %{linked: 1} = LanguageApp.Vocabulary.StoryLinker.link_missing()
      assert Vocabulary.get_user_progress(user.id, entry.id).reference_sentence_id == sentence.id

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      assert has_element?(view, "#flashcard-sentence")

      assert has_element?(
               view,
               "#flashcard-study[data-sentence-audio-url*='sentence-1.mp3']"
             )

      view |> element("#show-answer-button") |> render_click()
      assert has_element?(view, "#flashcard-sentence-text", "我吃苹果。")
    end

    test "restores the revealed card, requeued deck, and counters from the URL on reconnect",
         %{conn: conn, user: user} do
      first = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      second = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})

      {:ok, _} = Vocabulary.mark_word(user.id, first.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, second.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")
      current = displayed_entry(view, [first, second])
      other = if current.id == first.id, do: second, else: first

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-again") |> render_click()
      assert_patch(view)

      # Reveal the next card; the URL now captures both reveal state and requeue order.
      view |> element("#show-answer-button") |> render_click()
      revealed_path = assert_patch(view)
      query = URI.parse(revealed_path).query |> URI.decode_query()

      assert query["card"] == to_string(other.id)
      assert query["revealed"] == "true"
      assert query["requeue"] == to_string(current.id)
      assert query["order"] == "#{other.id},#{current.id}"
      assert query["again"] == "1"
      assert query["completed"] == "0"
      assert query["total"] == "2"

      {:ok, restored, _html} = conn |> log_in_user(user) |> live(revealed_path)

      assert restored |> element("#flashcard") |> render() =~ other.simplified
      assert has_element?(restored, "#flashcard-pinyin", other.pinyin)
      assert has_element?(restored, "#rate-good")
      assert restored |> element("#flashcard-progress") |> render() =~ "1 of 2"
      assert restored |> element("#flashcard-remaining") |> render() =~ "2 remaining"
      assert has_element?(restored, "#summary-again-count") == false

      restored |> element("#rate-good") |> render_click()
      assert_patch(restored)
      assert restored |> element("#flashcard") |> render() =~ current.simplified
      assert restored |> element("#flashcard-progress") |> render() =~ "2 of 2"
      assert restored |> element("#flashcard-remaining") |> render() =~ "1 remaining"
    end

    test "hard and easy ratings persist their SRS scheduling", %{conn: conn, user: user} do
      first = dictionary_entry_fixture(%{simplified: "茶", pinyin: "chá", definitions: ["tea"]})

      second =
        dictionary_entry_fixture(%{simplified: "水", pinyin: "shuǐ", definitions: ["water"]})

      {:ok, _} = Vocabulary.mark_word(user.id, first.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, second.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")
      current = displayed_entry(view, [first, second])
      other = if current.id == first.id, do: second, else: first

      view |> element("#show-answer-button") |> render_click()
      assert view |> element("#flashcard") |> render() =~ current.simplified
      view |> element("#rate-hard") |> render_click()

      hard = Vocabulary.get_user_progress(user.id, current.id)
      assert hard.status == "learning"
      assert hard.reps == 1
      assert hard.interval_days == 0.5
      assert hard.ease_factor == 2.35

      # Hard removes the card from the session instead of requeuing it.
      refute has_element?(view, "#flashcard-summary")
      assert view |> element("#flashcard") |> render() =~ other.simplified

      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-easy") |> render_click()

      easy = Vocabulary.get_user_progress(user.id, other.id)
      assert easy.status == "learning"
      assert easy.reps == 1
      assert easy.interval_days == 4.0
      assert easy.ease_factor == 2.65

      assert has_element?(view, "#flashcard-summary")
      assert has_element?(view, "#summary-hard-count", "1")
      assert has_element?(view, "#summary-easy-count", "1")
      assert has_element?(view, "#summary-good-count", "0")
    end

    test "encodes review position and controls in URL params and restores them on reload", %{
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
      current = displayed_entry(view, [first, second])
      other = if current.id == first.id, do: second, else: first

      # Revealing updates the URL.
      view |> element("#show-answer-button") |> render_click()
      reveal_path = assert_patch(view)
      reveal_query = URI.parse(reveal_path).query |> URI.decode_query()

      assert reveal_query["card"] == to_string(current.id)
      assert reveal_query["revealed"] == "true"
      assert reveal_query["completed"] == "0"
      assert reveal_query["total"] == "2"

      # Reloading the URL restores the revealed card.
      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(reveal_path)
      assert has_element?(reloaded, "#flashcard-pinyin", current.pinyin)
      assert has_element?(reloaded, "#rate-good")

      # Rating advances the card and encodes progress/ratings in the URL.
      reloaded |> element("#rate-good") |> render_click()
      next_path = assert_patch(reloaded)
      next_query = URI.parse(next_path).query |> URI.decode_query()

      assert next_query["card"] == to_string(other.id)
      assert next_query["completed"] == "1"
      assert next_query["total"] == "2"
      assert next_query["good"] == "1"
      refute Map.has_key?(next_query, "revealed")

      {:ok, resumed, _html} = conn |> log_in_user(user) |> live(next_path)
      assert resumed |> element("#flashcard") |> render() =~ other.simplified
      assert resumed |> element("#flashcard-progress") |> render() =~ "1 of 2"
      refute has_element?(resumed, "#flashcard-pinyin")

      # Changing study mode is reflected in the URL and restored on reload.
      resumed |> element("#flashcard-mode-listen") |> render_click()
      mode_path = assert_patch(resumed)
      mode_query = URI.parse(mode_path).query |> URI.decode_query()
      assert mode_query["mode"] == "listen"
      assert mode_query["card"] == to_string(other.id)
      assert mode_query["completed"] == "1"
      assert mode_query["good"] == "1"

      {:ok, listened, _html} = conn |> log_in_user(user) |> live(mode_path)
      assert has_element?(listened, "#flashcard-mode-listen[aria-pressed='true']")
      assert has_element?(listened, "#flashcard-play-audio")
      refute has_element?(listened, "#flashcard-hanzi")

      # Revealing and finishing leaves a reloadable summary URL.
      listened |> element("#show-answer-button") |> render_click()
      revealed_path = assert_patch(listened)
      assert URI.parse(revealed_path).query |> URI.decode_query() |> Map.get("revealed") == "true"
      listened |> element("#rate-easy") |> render_click()
      done_path = assert_patch(listened)
      done_query = URI.parse(done_path).query |> URI.decode_query()

      assert done_query["card"] == "done"
      assert done_query["completed"] == "2"
      assert done_query["total"] == "2"
      assert done_query["good"] == "1"
      assert done_query["easy"] == "1"

      {:ok, summary, _html} = conn |> log_in_user(user) |> live(done_path)
      assert has_element?(summary, "#flashcard-summary")
      assert has_element?(summary, "#summary-good-count", "1")
      assert has_element?(summary, "#summary-easy-count", "1")
    end

    test "shuffles due words per session seed and restores the same order on reload", %{
      conn: conn,
      user: user
    } do
      entries =
        for _ <- 1..6 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
          entry
        end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")
      first_hanzi = current_hanzi(view)

      view |> element("#show-answer-button") |> render_click()
      path = assert_patch(view)
      query = URI.parse(path).query |> URI.decode_query()

      assert is_binary(query["seed"])
      assert query["seed"] =~ ~r/^\d+$/

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(path)
      assert current_hanzi(reloaded) == first_hanzi

      # A fresh session gets a new seed rather than replaying the saved order.
      {:ok, fresh, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")
      fresh |> element("#show-answer-button") |> render_click()
      fresh_path = assert_patch(fresh)
      fresh_query = URI.parse(fresh_path).query |> URI.decode_query()

      assert fresh_query["seed"] =~ ~r/^\d+$/
      assert fresh_query["seed"] != query["seed"]
      assert current_hanzi(fresh) in Enum.map(entries, & &1.simplified)
    end

    test "keeps the 50-word session limit when overdue words are rebuilt after ratings", %{
      conn: conn,
      user: user
    } do
      entries =
        for _ <- 1..51 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
          entry
        end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      excluded = List.last(entries).simplified
      first_hanzi = current_hanzi(view)

      assert first_hanzi != excluded
      assert view |> element("#flashcard-progress") |> render() =~ "0 of 50"

      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-good") |> render_click()

      assert view |> element("#flashcard-progress") |> render() =~ "1 of 50"
      assert has_element?(view, "#flashcard-remaining", "49 remaining")

      # The card still in the original session is present; the 51st is not
      # pulled in to refill the slot.
      next_hanzi = current_hanzi(view)
      assert next_hanzi != excluded
      assert next_hanzi != first_hanzi
    end

    test "limits a restored URL order to the session capacity", %{
      conn: conn,
      user: user
    } do
      entries =
        for _ <- 1..51 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
          entry
        end

      requeued = hd(entries)
      order = Enum.map_join(entries, ",", & &1.id)

      path =
        ~p"/vocab/review?requeue=#{requeued.id}&order=#{order}&completed=0&total=50&seed=12345"

      {:ok, view, _html} = conn |> log_in_user(user) |> live(path)

      # The oversized restored order is rejected and rebuilt within the
      # 50-card session capacity.
      assert view |> element("#flashcard-progress") |> render() =~ "1 of 50"
      assert has_element?(view, "#flashcard-remaining", "50 remaining")

      view |> element("#show-answer-button") |> render_click()
      patched = assert_patch(view)
      query = URI.parse(patched).query |> URI.decode_query()

      restored_order = String.split(query["order"], ",")
      assert length(restored_order) == 50
      assert query["requeue"] == to_string(requeued.id)
      assert query["total"] == "50"
    end

    test "restores legacy URLs that counted Hard as pending rather than completed", %{
      conn: conn,
      user: user
    } do
      entries =
        for _ <- 1..50 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
          entry
        end

      requeued = hd(entries)
      order = Enum.map_join(entries, ",", & &1.id)

      path =
        ~p"/vocab/review?requeue=#{requeued.id}&order=#{order}&completed=0&total=50&hard=1&seed=12345"

      {:ok, view, _html} = conn |> log_in_user(user) |> live(path)

      assert view |> element("#flashcard-progress") |> render() =~ "1 of 50"
      assert has_element?(view, "#flashcard-remaining", "50 remaining")
      assert has_element?(view, "#flashcard")

      view |> element("#show-answer-button") |> render_click()
      patched = assert_patch(view)
      query = URI.parse(patched).query |> URI.decode_query()
      assert query["completed"] == "0"
      assert length(String.split(query["order"], ",")) == 50
    end

    test "renders safely when URL progress counts are huge integers", %{
      conn: conn,
      user: user
    } do
      entry =
        dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ", definitions: ["apple"]})

      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
      huge_total = String.duplicate("9", 310)

      {:ok, view, _html} =
        conn
        |> log_in_user(user)
        |> live(~p"/vocab/review?card=#{entry.id}&completed=0&total=#{huge_total}&mode=read")

      assert has_element?(view, "#flashcard")
      assert has_element?(view, "#show-answer-button")
    end

    test "scopes review to selected tags, shows due counts, and combines tags", %{
      conn: conn,
      user: user
    } do
      other = user_fixture()
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      {:ok, _foreign} = Vocabulary.create_tag(other.id, "Foreign")

      food_entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      travel_entry = dictionary_entry_fixture(%{simplified: "旅行", pinyin: "lǚ xíng"})
      untagged_entry = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})

      {:ok, _} = Vocabulary.mark_word(user.id, food_entry.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, travel_entry.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, untagged_entry.id, "needs_practice")

      assign_tags(user, food_entry, [food])
      assign_tags(user, travel_entry, [travel])

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?tags=#{food.id}")

      assert has_element?(view, "#flashcard-filters")
      assert has_element?(view, "#flashcard-tag-filters")
      assert has_element?(view, "#flashcard-tag-all")
      assert has_element?(view, "#flashcard-tag-#{food.id}[aria-pressed='true']")
      assert has_element?(view, "#flashcard-tag-#{travel.id}[aria-pressed='false']")
      assert has_element?(view, "#flashcard-tag-untagged")

      assert tag_count_text(view, "#flashcard-tag-all") == "3"
      assert view |> element("#flashcard-tag-#{food.id}") |> render() =~ "Food"
      assert tag_count_text(view, "#flashcard-tag-#{food.id}") == "1"
      assert tag_count_text(view, "#flashcard-tag-#{travel.id}") == "1"
      assert tag_count_text(view, "#flashcard-tag-untagged") == "1"

      assert has_element?(view, "#flashcard-tag-labels")
      assert has_element?(view, "#flashcard-tag-label-#{food.id}", "Food")
      assert view |> element("#flashcard") |> render() =~ "苹果"
      assert view |> element("#flashcard-card-tags") |> render() =~ "Food"
      assert view |> element("#flashcard-progress") |> render() =~ "0 of 1"

      # Selecting a second tag combines (default ANY).
      view |> element("#flashcard-tag-#{travel.id}") |> render_click()
      any_path = assert_patch(view)
      any_query = URI.parse(any_path).query |> URI.decode_query()
      assert any_query["tags"] == "#{food.id},#{travel.id}"
      refute Map.has_key?(any_query, "tag_match")
      assert view |> element("#flashcard-progress") |> render() =~ "0 of 2"
      assert has_element?(view, "#flashcard-tag-labels")

      view |> element("#flashcard-tag-match-all") |> render_click()
      all_path = assert_patch(view)
      all_query = URI.parse(all_path).query |> URI.decode_query()
      assert all_query["tag_match"] == "all"
      assert all_query["tags"] == "#{food.id},#{travel.id}"
      assert has_element?(view, "#flashcard-empty")
      assert view |> element("#flashcard-empty") |> render() =~ "No words due in Food, Travel"
      assert has_element?(view, "#flashcard-tag-match-all[aria-pressed='true']")
    end

    test "combines tags with any/all and keeps the combined filter on reload", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")

      both = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      food_only = dictionary_entry_fixture(%{simplified: "面", pinyin: "miàn"})
      travel_only = dictionary_entry_fixture(%{simplified: "车", pinyin: "chē"})
      untagged = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})

      for entry <- [both, food_only, travel_only, untagged] do
        {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
      end

      assign_tags(user, both, [food, travel])
      assign_tags(user, food_only, [food])
      assign_tags(user, travel_only, [travel])

      {:ok, view, _html} =
        conn
        |> log_in_user(user)
        |> live("/vocab/review?tags=#{food.id},#{travel.id}")

      assert view |> element("#flashcard-progress") |> render() =~ "0 of 3"
      assert view |> element("#flashcard-tag-match-any") |> render() =~ "Match any"
      assert has_element?(view, "#flashcard-tag-match-any[aria-pressed='true']")

      {:ok, all_view, _html} =
        conn
        |> log_in_user(user)
        |> live("/vocab/review?tags=#{food.id},#{travel.id}&tag_match=all")

      assert all_view |> element("#flashcard-progress") |> render() =~ "0 of 1"
      assert all_view |> element("#flashcard") |> render() =~ "苹果"
      assert has_element?(all_view, "#flashcard-tag-match-all[aria-pressed='true']")

      all_view |> element("#show-answer-button") |> render_click()
      assert_patch(all_view)
      all_view |> element("#rate-good") |> render_click()
      done_path = assert_patch(all_view)
      done_query = URI.parse(done_path).query |> URI.decode_query()
      assert done_query["tags"] == "#{food.id},#{travel.id}"
      assert done_query["tag_match"] == "all"

      {:ok, summary, _html} = conn |> log_in_user(user) |> live(done_path)
      assert has_element?(summary, "#flashcard-summary")
      assert has_element?(summary, "#summary-good-count", "1")

      {:ok, untagged_view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?tags=untagged")

      assert has_element?(untagged_view, "#flashcard-tag-label-untagged", "Untagged")
      assert has_element?(untagged_view, "#flashcard-tag-untagged[aria-pressed='true']")
      assert untagged_view |> element("#flashcard") |> render() =~ "书"
      assert untagged_view |> element("#flashcard-progress") |> render() =~ "0 of 1"
    end

    test "changing tag filters mid-session starts a fresh session", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      food_entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      travel_entry = dictionary_entry_fixture(%{simplified: "旅行", pinyin: "lǚ xíng"})

      {:ok, _} = Vocabulary.mark_word(user.id, food_entry.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, travel_entry.id, "needs_practice")
      assign_tags(user, food_entry, [food])
      assign_tags(user, travel_entry, [travel])

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?tags=#{food.id}")

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-good") |> render_click()
      rated_path = assert_patch(view)
      rated_query = URI.parse(rated_path).query |> URI.decode_query()
      assert rated_query["tags"] == to_string(food.id)
      assert rated_query["completed"] == "1"
      assert rated_query["good"] == "1"

      # Deselect Food, then select Travel → a fresh Travel-only session.
      view |> element("#flashcard-tag-#{food.id}") |> render_click()
      assert_patch(view)
      view |> element("#flashcard-tag-#{travel.id}") |> render_click()
      switched_path = assert_patch(view)
      switched_query = URI.parse(switched_path).query |> URI.decode_query()
      assert switched_query["tags"] == to_string(travel.id)
      assert Map.get(switched_query, "completed") in [nil, "0"]
      assert switched_query["total"] == "1"
      refute Map.has_key?(switched_query, "good")
      refute Map.has_key?(switched_query, "requeue")
      assert view |> element("#flashcard") |> render() =~ "旅行"
      assert has_element?(view, "#flashcard-progress", "0 of 1")
    end

    test "increments reviewed count after changing filters", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")

      food_entries =
        for _ <- 1..2 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
          assign_tags(user, entry, [food])
          entry
        end

      travel_entries =
        for _ <- 1..2 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
          assign_tags(user, entry, [travel])
          entry
        end

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?tags=#{food.id}")

      assert has_element?(view, "#flashcard-progress", "0 of 2")
      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-good") |> render_click()
      assert_patch(view)
      assert has_element?(view, "#flashcard-progress", "1 of 2")

      view |> element("#flashcard-tag-#{food.id}") |> render_click()
      assert_patch(view)
      view |> element("#flashcard-tag-#{travel.id}") |> render_click()
      assert_patch(view)
      assert has_element?(view, "#flashcard-progress", "0 of 2")

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-good") |> render_click()
      assert_patch(view)
      assert has_element?(view, "#flashcard-progress", "1 of 2")

      _ = {food_entries, travel_entries}
    end

    test "increments reviewed count for hard and again ratings after changing filters", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")

      for _ <- 1..3 do
        entry = dictionary_entry_fixture()
        {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
        assign_tags(user, entry, [food])
      end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      view |> element("#flashcard-tag-#{food.id}") |> render_click()
      assert_patch(view)
      assert has_element?(view, "#flashcard-progress", "0 of 3")

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-hard") |> render_click()
      assert_patch(view)
      assert has_element?(view, "#flashcard-progress", "1 of 3")

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-again") |> render_click()
      assert_patch(view)
      assert has_element?(view, "#flashcard-progress", "2 of 3")
    end

    test "canonicalizes invalid, foreign, and stale tag params to all", %{
      conn: conn,
      user: user
    } do
      other = user_fixture()
      {:ok, foreign} = Vocabulary.create_tag(other.id, "Foreign")
      entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")

      for bad <- [to_string(foreign.id), "999999", "food"] do
        {:ok, view, _html} =
          conn |> log_in_user(user) |> live(~p"/vocab/review?tags=#{bad}")

        assert view |> element("#flashcard") |> render() =~ "苹果"
        view |> element("#show-answer-button") |> render_click()
        patched = assert_patch(view)
        query = URI.parse(patched).query |> URI.decode_query()
        refute Map.has_key?(query, "tags")
      end

      # Untagged is dropped when the user has no untagged saved words.
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      assign_tags(user, entry, [food])

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?tags=untagged")

      assert has_element?(view, "#flashcard")
      view |> element("#show-answer-button") |> render_click()
      patched = assert_patch(view)
      refute URI.parse(patched).query |> URI.decode_query() |> Map.has_key?("tags")

      {:ok, bogus_match, _html} =
        conn
        |> log_in_user(user)
        |> live(~p"/vocab/review?tags=#{food.id}&tag_match=bogus")

      bogus_match |> element("#show-answer-button") |> render_click()
      patched = assert_patch(bogus_match)
      query = URI.parse(patched).query |> URI.decode_query()
      assert query["tags"] == to_string(food.id)
      refute Map.has_key?(query, "tag_match")
    end

    test "normalizes structured tags params instead of raising", %{conn: conn, user: user} do
      entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live("/vocab/review?tags[x]=1")

      assert view |> element("#flashcard") |> render() =~ "苹果"
      view |> element("#show-answer-button") |> render_click()
      patched = assert_patch(view)
      refute URI.parse(patched).query |> URI.decode_query() |> Map.has_key?("tags")
    end

    test "keeps untagged scope when untagged words exist", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      food_entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      unfiled = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})
      {:ok, _} = Vocabulary.mark_word(user.id, food_entry.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, unfiled.id, "needs_practice")
      assign_tags(user, food_entry, [food])

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?tags=untagged")

      assert has_element?(view, "#flashcard-tag-label-untagged", "Untagged")
      assert has_element?(view, "#flashcard-tag-untagged[aria-pressed='true']")
      assert view |> element("#flashcard") |> render() =~ "书"
      assert view |> element("#flashcard-progress") |> render() =~ "0 of 1"
    end

    test "filters requeued ids from the URL to the selected tags", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      food_entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      travel_entry = dictionary_entry_fixture(%{simplified: "旅行", pinyin: "lǚ xíng"})
      {:ok, _} = Vocabulary.mark_word(user.id, food_entry.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, travel_entry.id, "needs_practice")
      assign_tags(user, food_entry, [food])
      assign_tags(user, travel_entry, [travel])

      {:ok, view, _html} =
        conn
        |> log_in_user(user)
        |> live(
          ~p"/vocab/review?tags=#{food.id}&requeue=#{travel_entry.id}&card=#{food_entry.id}"
        )

      assert view |> element("#flashcard-progress") |> render() =~ "0 of 1"
      assert view |> element("#flashcard") |> render() =~ "苹果"

      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-good") |> render_click()

      assert has_element?(view, "#flashcard-summary")
      assert has_element?(view, "#summary-good-count", "1")
      refute has_element?(view, "#summary-good-count", "2")
    end

    test "restores a scoped session from the URL on reload", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      food_entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      travel_entry = dictionary_entry_fixture(%{simplified: "旅行", pinyin: "lǚ xíng"})
      {:ok, _} = Vocabulary.mark_word(user.id, food_entry.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, travel_entry.id, "needs_practice")
      assign_tags(user, food_entry, [food])
      assign_tags(user, travel_entry, [travel])

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?tags=#{food.id}")

      view |> element("#show-answer-button") |> render_click()
      assert_patch(view)
      view |> element("#rate-again") |> render_click()
      requeued_path = assert_patch(view)
      requeue_query = URI.parse(requeued_path).query |> URI.decode_query()
      assert requeue_query["tags"] == to_string(food.id)
      assert requeue_query["requeue"] == to_string(food_entry.id)
      refute String.contains?(requeue_query["requeue"], to_string(travel_entry.id))

      {:ok, restored, _html} = conn |> log_in_user(user) |> live(requeued_path)
      assert has_element?(restored, "#flashcard-tag-label-#{food.id}", "Food")
      assert has_element?(restored, "#flashcard-tag-#{food.id}[aria-pressed='true']")
      assert restored |> element("#flashcard") |> render() =~ "苹果"
      assert restored |> element("#flashcard-progress") |> render() =~ "1 of 1"

      restored |> element("#show-answer-button") |> render_click()
      assert_patch(restored)
      restored |> element("#rate-good") |> render_click()
      done_path = assert_patch(restored)

      assert URI.parse(done_path).query |> URI.decode_query() |> Map.get("tags") ==
               to_string(food.id)

      {:ok, summary, _html} = conn |> log_in_user(user) |> live(done_path)
      assert has_element?(summary, "#flashcard-summary")
      assert has_element?(summary, "#summary-good-count", "1")
    end

    test "shows a scoped empty state with a link back to all words", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      food_entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      {:ok, _} = Vocabulary.mark_word(user.id, food_entry.id, "needs_practice")
      assign_tags(user, food_entry, [food])

      {:ok, empty, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?tags=#{travel.id}")

      assert has_element?(empty, "#flashcard-empty")
      assert empty |> element("#flashcard-empty") |> render() =~ "No words due in Travel"
      assert has_element?(empty, "#flashcard-tag-filters")
      assert has_element?(empty, "#review-all-tags[href='/vocab/review']")

      empty |> element("#flashcard-tag-all") |> render_click()
      all_path = assert_patch(empty)
      refute URI.parse(all_path).query |> URI.decode_query() |> Map.has_key?("tags")
      assert empty |> element("#flashcard") |> render() =~ "苹果"
    end

    test "hides the tag picker when the user has no tags", %{conn: conn, user: user} do
      entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      refute has_element?(view, "#flashcard-tag-filters")
      assert view |> element("#flashcard") |> render() =~ "苹果"
    end

    test "keeps the 50-word session limit within the selected tags", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      other_tag_entry = dictionary_entry_fixture(%{simplified: "旅行", pinyin: "lǚ xíng"})
      {:ok, _} = Vocabulary.mark_word(user.id, other_tag_entry.id, "needs_practice")

      entries =
        for _ <- 1..51 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
          assign_tags(user, entry, [food])
          entry
        end

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?tags=#{food.id}")

      excluded = List.last(entries).simplified
      first_hanzi = current_hanzi(view)
      assert first_hanzi != excluded
      assert first_hanzi != other_tag_entry.simplified
      assert view |> element("#flashcard-progress") |> render() =~ "0 of 50"
      view |> element("#show-answer-button") |> render_click()
      view |> element("#rate-good") |> render_click()
      assert view |> element("#flashcard-progress") |> render() =~ "1 of 50"
      assert has_element?(view, "#flashcard-remaining", "49 remaining")
      next_hanzi = current_hanzi(view)
      assert next_hanzi != excluded
      assert next_hanzi != first_hanzi
      assert next_hanzi != other_tag_entry.simplified
    end

    test "filters the review deck by HSK level and combines with tag filters", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")

      food_h1 = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ", hsk_level: 1})
      food_h2 = dictionary_entry_fixture(%{simplified: "学习", pinyin: "xué xí", hsk_level: 2})
      untagged_h1 = dictionary_entry_fixture(%{simplified: "知道", pinyin: "zhī dào", hsk_level: 1})

      untagged_h2 =
        dictionary_entry_fixture(%{simplified: "朋友", pinyin: "péng you", hsk_level: 2})

      for entry <- [food_h1, food_h2, untagged_h1, untagged_h2] do
        {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
      end

      assign_tags(user, food_h1, [food])
      assign_tags(user, food_h2, [food])

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      assert has_element?(view, "#flashcard-filters")
      assert has_element?(view, "#flashcard-level-filters")
      assert has_element?(view, "#flashcard-level-all[aria-pressed='true']")
      assert view |> element("#flashcard-level-all") |> render() =~ "4"
      assert view |> element("#flashcard-level-1") |> render() =~ "HSK 1"
      assert view |> element("#flashcard-level-2") |> render() =~ "HSK 2"
      refute has_element?(view, "#flashcard-filter-reset")

      view |> element("#flashcard-level-2") |> render_click()
      level_path = assert_patch(view)
      level_query = URI.parse(level_path).query |> URI.decode_query()

      assert level_query["level"] == "2"
      refute Map.has_key?(level_query, "tags")
      assert has_element?(view, "#flashcard-level-2[aria-pressed='true']")
      assert has_element?(view, "#flashcard-level-all[aria-pressed='false']")
      assert has_element?(view, "#flashcard-level-label", "HSK 2")
      assert has_element?(view, "#flashcard-filter-reset")
      assert has_element?(view, "#flashcard-progress", "0 of 2")
      assert view |> element("#flashcard-remaining") |> render() =~ "2 remaining"

      card_hanzi = current_hanzi(view)
      assert card_hanzi in ["学习", "朋友"]

      assert tag_count_text(view, "#flashcard-tag-all") == "2"
      assert tag_count_text(view, "#flashcard-tag-#{food.id}") == "1"
      assert tag_count_text(view, "#flashcard-tag-untagged") == "1"

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(level_path)
      assert current_hanzi(reloaded) == card_hanzi
      assert has_element?(reloaded, "#flashcard-level-label", "HSK 2")
      assert has_element?(reloaded, "#flashcard-progress", "0 of 2")

      reloaded |> element("#flashcard-tag-#{food.id}") |> render_click()
      combined_path = assert_patch(reloaded)
      combined_query = URI.parse(combined_path).query |> URI.decode_query()

      assert combined_query["tags"] == to_string(food.id)
      assert combined_query["level"] == "2"
      assert has_element?(reloaded, "#flashcard-tag-label-#{food.id}", "Food")
      assert has_element?(reloaded, "#flashcard-level-label", "HSK 2")
      assert reloaded |> element("#flashcard") |> render() =~ "学习"
      assert has_element?(reloaded, "#flashcard-progress", "0 of 1")

      reloaded |> element("#flashcard-filter-reset") |> render_click()
      reset_path = assert_patch(reloaded)
      reset_query = URI.parse(reset_path).query |> URI.decode_query()

      refute Map.has_key?(reset_query, "tags")
      refute Map.has_key?(reset_query, "tag_match")
      refute Map.has_key?(reset_query, "level")
      refute has_element?(reloaded, "#flashcard-level-label")
      refute has_element?(reloaded, "#flashcard-tag-labels")
      assert has_element?(reloaded, "#flashcard-level-all[aria-pressed='true']")
      assert has_element?(reloaded, "#flashcard-progress", "0 of 4")
    end

    test "mobile deck settings modal houses tag filters and study mode", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")

      hsk_one = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ", hsk_level: 1})
      hsk_two = dictionary_entry_fixture(%{simplified: "学习", pinyin: "xué xí", hsk_level: 2})

      {:ok, _} = Vocabulary.mark_word(user.id, hsk_one.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, hsk_two.id, "needs_practice")
      assign_tags(user, hsk_two, [food, travel])

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/review")

      assert has_element?(view, "#flashcard-mobile-settings-button")
      refute has_element?(view, "#flashcard-settings-modal")

      view |> element("#flashcard-mobile-settings-button") |> render_click()
      assert has_element?(view, "#flashcard-settings-modal")
      assert has_element?(view, "#flashcard-settings-title", "Deck settings")
      assert has_element?(view, "#flashcard-mobile-level-filters")
      assert has_element?(view, "#flashcard-mobile-mode-listen")
      assert has_element?(view, "#flashcard-settings-done")
      assert has_element?(view, "#flashcard-mobile-tag-filters")
      assert has_element?(view, "#flashcard-mobile-tag-all")
      assert has_element?(view, "#flashcard-mobile-tag-#{food.id}")
      assert has_element?(view, "#flashcard-mobile-tag-untagged")

      view |> element("#flashcard-mobile-mode-listen") |> render_click()
      mode_path = assert_patch(view)
      assert URI.parse(mode_path).query |> URI.decode_query() |> Map.get("mode") == "listen"
      assert has_element?(view, "#flashcard-mobile-mode-listen[aria-pressed='true']")
      assert has_element?(view, "#flashcard-mode-listen[aria-pressed='true']")
      assert has_element?(view, "#flashcard-settings-modal")

      view |> element("#flashcard-mobile-level-2") |> render_click()
      level_path = assert_patch(view)
      assert URI.parse(level_path).query |> URI.decode_query() |> Map.get("level") == "2"
      assert has_element?(view, "#flashcard-mobile-level-2[aria-pressed='true']")
      assert has_element?(view, "#flashcard-settings-modal")
      assert has_element?(view, "#flashcard-progress", "0 of 1")

      view |> element("#flashcard-mobile-tag-#{food.id}") |> render_click()
      food_path = assert_patch(view)

      assert URI.parse(food_path).query |> URI.decode_query() |> Map.get("tags") ==
               to_string(food.id)

      view |> element("#flashcard-mobile-tag-#{travel.id}") |> render_click()
      combined_path = assert_patch(view)
      combined_query = URI.parse(combined_path).query |> URI.decode_query()
      assert combined_query["tags"] == "#{food.id},#{travel.id}"
      assert combined_query["level"] == "2"
      assert has_element?(view, "#flashcard-mobile-tag-match-any")
      assert has_element?(view, "#flashcard-mobile-tag-match-all")

      view |> element("#flashcard-mobile-tag-match-all") |> render_click()
      all_path = assert_patch(view)
      assert URI.parse(all_path).query |> URI.decode_query() |> Map.get("tag_match") == "all"
      assert has_element?(view, "#flashcard-mobile-filter-reset")
      assert has_element?(view, "#flashcard-settings-modal")

      view |> element("#flashcard-settings-done") |> render_click()
      refute has_element?(view, "#flashcard-settings-modal")

      view |> element("#flashcard-mobile-settings-button") |> render_click()
      assert has_element?(view, "#flashcard-mobile-level-2[aria-pressed='true']")
      assert has_element?(view, "#flashcard-mobile-mode-listen[aria-pressed='true']")
      assert has_element?(view, "#flashcard-mobile-tag-#{food.id}[aria-pressed='true']")
      assert has_element?(view, "#flashcard-mobile-tag-#{travel.id}[aria-pressed='true']")
      assert has_element?(view, "#flashcard-mobile-tag-match-all[aria-pressed='true']")

      view |> element("#flashcard-mobile-filter-reset") |> render_click()
      assert_patch(view)
      refute has_element?(view, "#flashcard-mobile-filter-reset")
      assert has_element?(view, "#flashcard-settings-modal")
      view |> element("#flashcard-settings-backdrop") |> render_click()
      refute has_element?(view, "#flashcard-settings-modal")
    end

    test "shows an HSK-aware empty state and canonicalizes invalid level params", %{
      conn: conn,
      user: user
    } do
      entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ", hsk_level: 1})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")

      {:ok, level_view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab/review?level=2")

      assert has_element?(level_view, "#flashcard-empty")
      assert level_view |> element("#flashcard-empty") |> render() =~ "No HSK 2 words due"
      assert has_element?(level_view, "#flashcard-level-2[aria-pressed='true']")
      assert has_element?(level_view, "#flashcard-level-label", "HSK 2")

      for bad <- ["0", "10", "bogus", "all"] do
        {:ok, view, _html} =
          conn |> log_in_user(user) |> live(~p"/vocab/review?level=#{bad}")

        view |> element("#show-answer-button") |> render_click()
        patched = assert_patch(view)
        query = URI.parse(patched).query |> URI.decode_query()
        refute Map.has_key?(query, "level")
        refute has_element?(view, "#flashcard-level-label")
        assert has_element?(view, "#flashcard-level-all[aria-pressed='true']")
        assert has_element?(view, "#flashcard-progress", "0 of 1")
      end
    end
  end

  defp current_hanzi(view) do
    view
    |> element("#flashcard-hanzi")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.trim()
  end

  defp displayed_entry(view, entries) do
    hanzi = current_hanzi(view)
    Enum.find(entries, &(&1.simplified == hanzi)) || flunk("unexpected card #{inspect(hanzi)}")
  end

  defp tag_count_text(view, selector) do
    view
    |> element("#{selector} span.tabular-nums")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.text()
    |> String.trim()
  end

  defp assign_tags(user, entry, tags) do
    ids = tags |> List.wrap() |> Enum.map(& &1.id)
    {:ok, _progress} = Vocabulary.set_word_tags(user.id, entry.id, ids)
    :ok
  end
end
