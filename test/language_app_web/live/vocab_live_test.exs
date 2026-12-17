defmodule LanguageAppWeb.VocabLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Vocabulary

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/vocab")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture()}
    end

    test "renders the empty state and disabled review CTA when no words are saved", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#vocab-page")
      assert has_element?(view, "#due-count", "0")
      assert has_element?(view, "#start-review-link[disabled]")
      assert has_element?(view, "#vocab-empty")
      assert has_element?(view, "#vocab-filters")
      refute has_element?(view, "#vocab-list article")
    end

    test "renders stats cards, saved word cards, and an enabled review link", %{
      conn: conn,
      user: user
    } do
      due =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello", "hi"],
          hsk_level: 1
        })

      learning =
        dictionary_entry_fixture(%{
          simplified: "学习",
          pinyin: "xué xí",
          definitions: ["to study"],
          hsk_level: 2
        })

      known =
        dictionary_entry_fixture(%{
          simplified: "知道",
          pinyin: "zhī dào",
          definitions: ["to know"],
          hsk_level: 3
        })

      # Immediately due for review.
      {:ok, _} = Vocabulary.mark_word(user.id, due.id, "needs_practice")
      # Status learning, scheduled for tomorrow -> not due.
      {:ok, _} = Vocabulary.review_word(user.id, learning.id, :good)
      {:ok, _} = Vocabulary.mark_word(user.id, known.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#due-count", "1")
      assert has_element?(view, "#saved-count", "3")
      assert has_element?(view, "#learning-count", "1")
      assert has_element?(view, "#known-count", "1")

      assert has_element?(view, "#vocab-stats")
      assert has_element?(view, "#start-review-link[href='/vocab/review']")
      assert has_element?(view, "#vocab-word-#{due.id}")
      assert has_element?(view, "#vocab-word-#{learning.id}")
      assert has_element?(view, "#vocab-word-#{known.id}")
      refute has_element?(view, "#vocab-empty")

      card = view |> element("#vocab-word-#{due.id}") |> render()
      assert card =~ "你好"
      assert card =~ "nǐ hǎo"
      assert card =~ "HSK 1"
      assert card =~ "hello"
      assert card =~ "Needs practice"

      known_card = view |> element("#vocab-word-#{known.id}") |> render()
      assert known_card =~ "HSK 3"
      assert known_card =~ "Known"
    end

    test "filters the saved word list by status", %{conn: conn, user: user} do
      practice = dictionary_entry_fixture(%{simplified: "练习"})
      learning = dictionary_entry_fixture(%{simplified: "学习"})
      known = dictionary_entry_fixture(%{simplified: "知道"})

      {:ok, _} = Vocabulary.mark_word(user.id, practice.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, learning.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, known.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#vocab-word-#{practice.id}")
      assert has_element?(view, "#vocab-word-#{learning.id}")
      assert has_element?(view, "#vocab-word-#{known.id}")

      view |> element("#vocab-filter-needs_practice") |> render_click()
      assert has_element?(view, "#vocab-word-#{practice.id}")
      refute has_element?(view, "#vocab-word-#{learning.id}")
      refute has_element?(view, "#vocab-word-#{known.id}")
      assert has_element?(view, "#vocab-filter-needs_practice[aria-pressed='true']")

      view |> element("#vocab-filter-learning") |> render_click()
      assert has_element?(view, "#vocab-word-#{learning.id}")
      refute has_element?(view, "#vocab-word-#{practice.id}")
      refute has_element?(view, "#vocab-word-#{known.id}")

      view |> element("#vocab-filter-known") |> render_click()
      assert has_element?(view, "#vocab-word-#{known.id}")
      refute has_element?(view, "#vocab-word-#{practice.id}")
      refute has_element?(view, "#vocab-word-#{learning.id}")

      view |> element("#vocab-filter-all") |> render_click()
      assert has_element?(view, "#vocab-word-#{practice.id}")
      assert has_element?(view, "#vocab-word-#{learning.id}")
      assert has_element?(view, "#vocab-word-#{known.id}")
    end

    test "searches saved words by hanzi, pinyin, or definition", %{conn: conn, user: user} do
      apple =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"]
        })

      book =
        dictionary_entry_fixture(%{
          simplified: "书",
          pinyin: "shū",
          definitions: ["book"]
        })

      {:ok, _} = Vocabulary.mark_word(user.id, apple.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, book.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      view |> form("#vocab-search-form", %{"query" => "píng"}) |> render_change()
      assert has_element?(view, "#vocab-word-#{apple.id}")
      refute has_element?(view, "#vocab-word-#{book.id}")

      view |> form("#vocab-search-form", %{"query" => "书"}) |> render_change()
      assert has_element?(view, "#vocab-word-#{book.id}")
      refute has_element?(view, "#vocab-word-#{apple.id}")

      view |> form("#vocab-search-form", %{"query" => "APPLE"}) |> render_change()
      assert has_element?(view, "#vocab-word-#{apple.id}")
      refute has_element?(view, "#vocab-word-#{book.id}")

      view |> form("#vocab-search-form", %{"query" => "zzz-no-match"}) |> render_change()
      refute has_element?(view, "#vocab-word-#{apple.id}")
      assert has_element?(view, "#vocab-empty")
      assert has_element?(view, "#vocab-reset-filters")

      view |> element("#vocab-reset-filters") |> render_click()
      assert has_element?(view, "#vocab-word-#{apple.id}")
      assert has_element?(view, "#vocab-word-#{book.id}")

      view |> form("#vocab-search-form", %{"query" => ""}) |> render_change()
      assert has_element?(view, "#vocab-word-#{apple.id}")
      assert has_element?(view, "#vocab-word-#{book.id}")
    end

    test "marks a word as known or needs practice from the list", %{conn: conn, user: user} do
      entry = dictionary_entry_fixture(%{simplified: "认识", pinyin: "rèn shi"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#mark-known-#{entry.id}")
      refute has_element?(view, "#mark-practice-#{entry.id}")

      view |> element("#mark-known-#{entry.id}") |> render_click()

      assert Vocabulary.get_user_progress(user.id, entry.id).status == "known"
      assert view |> element("#vocab-word-#{entry.id}") |> render() =~ "Known"
      assert has_element?(view, "#known-count", "1")
      assert has_element?(view, "#mark-practice-#{entry.id}")
      refute has_element?(view, "#mark-known-#{entry.id}")

      view |> element("#mark-practice-#{entry.id}") |> render_click()

      assert Vocabulary.get_user_progress(user.id, entry.id).status == "needs_practice"
      assert view |> element("#vocab-word-#{entry.id}") |> render() =~ "Needs practice"
      assert has_element?(view, "#due-count", "1")
    end
  end
end
