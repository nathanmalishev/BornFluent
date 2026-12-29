defmodule LanguageAppWeb.VocabLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Repo
  alias LanguageApp.Content.{DeepSeek, WordLookup}
  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.Content.Workers.{GenerateWordAudioWorker, LookupWordDefinitionsWorker}
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.Category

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
      assert has_element?(view, "#vocab-manage-categories-link[href='/vocab/categories']")
      assert has_element?(view, "#due-count", "0")
      assert has_element?(view, "#start-review-link[disabled]")
      assert has_element?(view, "#vocab-empty")
      assert has_element?(view, "#vocab-filters")
      assert has_element?(view, "#tone-guess-link[href='/vocab/tone-guess']")
      assert has_element?(view, "#listening-game-link[href='/vocab/listen']")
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

    test "mass imports comma-separated words into a new category", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      refute has_element?(view, "#vocab-import-panel")
      view |> element("#vocab-import-toggle") |> render_click()
      assert has_element?(view, "#vocab-import-panel")
      assert has_element?(view, "#vocab-import-form")

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => "苹果, 香蕉，书",
          "category_id" => "",
          "new_category" => "Lesson 1"
        }
      })
      |> render_submit()

      assert has_element?(view, "#saved-count", "3")
      assert Repo.get_by!(Category, user_id: user.id, name: "Lesson 1").name == "Lesson 1"

      for word <- ["苹果", "香蕉", "书"] do
        entry = Vocabulary.get_dictionary_entry_by_simplified(word)
        assert entry
        progress = Vocabulary.get_user_progress(user.id, entry.id)
        assert progress.status == "learning"
        assert progress.category.name == "Lesson 1"
        assert has_element?(view, "#vocab-word-#{entry.id}")
        assert has_element?(view, "#vocab-category-#{entry.id}", "Lesson 1")
      end

      assert has_element?(view, "#vocab-category-filter-form")
      assert render(view) =~ "Imported 3 words into Lesson 1"
    end

    test "does not add the same word to a user's vocabulary twice", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      form = %{
        "import" => %{"words" => "重复词", "category_id" => "", "new_category" => ""}
      }

      view |> form("#vocab-import-form", form) |> render_submit()
      assert has_element?(view, "#saved-count", "1")
      entry = Vocabulary.get_dictionary_entry_by_simplified("重复词")
      assert has_element?(view, "#vocab-word-#{entry.id}")

      view |> form("#vocab-import-form", form) |> render_submit()
      assert has_element?(view, "#saved-count", "1")
      assert render(view) =~ "already in your vocabulary"
      assert has_element?(view, "#vocab-word-#{entry.id}")
    end

    test "fill category first moves existing words out of their old category", %{
      conn: conn,
      user: user
    } do
      {:ok, old_category} = Vocabulary.create_category(user.id, "Old")
      {:ok, target_category} = Vocabulary.create_category(user.id, "Target")
      entry = dictionary_entry_fixture(%{simplified: "苹果"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

      Vocabulary.get_user_progress(user.id, entry.id)
      |> Ecto.Changeset.change(category_id: old_category.id)
      |> Repo.update!()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()
      assert has_element?(view, "#vocab-import-fill-category")

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => "苹果",
          "category_id" => to_string(target_category.id),
          "new_category" => "",
          "fill_category_first" => "true"
        }
      })
      |> render_submit()

      progress = Vocabulary.get_user_progress(user.id, entry.id)
      assert progress.category_id == target_category.id
      assert has_element?(view, "#saved-count", "1")
      assert render(view) =~ "Moved 1 word into Target"
    end

    test "moving existing words does not enqueue shared word audio generation", %{
      conn: conn,
      user: user
    } do
      {:ok, old_category} = Vocabulary.create_category(user.id, "Old audio")
      {:ok, target_category} = Vocabulary.create_category(user.id, "Target audio")
      existing = dictionary_entry_fixture(%{simplified: "旧词"})
      {:ok, _} = Vocabulary.mark_word(user.id, existing.id, "learning")

      Vocabulary.get_user_progress(user.id, existing.id)
      |> Ecto.Changeset.change(category_id: old_category.id)
      |> Repo.update!()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => "旧词, 新词",
          "category_id" => to_string(target_category.id),
          "new_category" => "",
          "fill_category_first" => "true"
        }
      })
      |> render_submit()

      assert Vocabulary.get_user_progress(user.id, existing.id).category_id == target_category.id
      new_entry = Vocabulary.get_dictionary_entry_by_simplified("新词")
      assert new_entry

      jobs = all_enqueued(worker: GenerateWordAudioWorker)
      enqueued_ids = Enum.map(jobs, & &1.args["dictionary_entry_id"])
      assert new_entry.id in enqueued_ids
      refute existing.id in enqueued_ids
    end

    test "imports words as saved, learning, or known", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()
      assert has_element?(view, "#vocab-import-status")

      for {status, word} <- [{"saved", "书"}, {"learning", "学习"}, {"known", "知道"}] do
        view
        |> form("#vocab-import-form", %{
          "import" => %{
            "words" => word,
            "status" => status,
            "category_id" => "",
            "new_category" => ""
          }
        })
        |> render_submit()

        entry = Vocabulary.get_dictionary_entry_by_simplified(word)
        assert Vocabulary.get_user_progress(user.id, entry.id).status == status
      end

      assert has_element?(
               view,
               "#vocab-word-#{Vocabulary.get_dictionary_entry_by_simplified("书").id}"
             )

      assert has_element?(view, "#saved-count", "3")
    end

    test "imports into an existing category and filters by category", %{
      conn: conn,
      user: user
    } do
      other = user_fixture()
      {:ok, food} = Vocabulary.create_category(user.id, "Food")
      {:ok, travel} = Vocabulary.create_category(user.id, "Travel")
      {:ok, _other_category} = Vocabulary.create_category(other.id, "Other")

      apple = dictionary_entry_fixture(%{simplified: "苹果"})
      train = dictionary_entry_fixture(%{simplified: "火车"})
      book = dictionary_entry_fixture(%{simplified: "书"})
      {:ok, _} = Vocabulary.mark_word(user.id, book.id, "learning")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => "苹果",
          "category_id" => to_string(food.id),
          "new_category" => ""
        }
      })
      |> render_submit()

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => "火车",
          "category_id" => to_string(travel.id),
          "new_category" => ""
        }
      })
      |> render_submit()

      assert Vocabulary.get_user_progress(user.id, apple.id).category_id == food.id
      assert Vocabulary.get_user_progress(user.id, train.id).category_id == travel.id

      view
      |> form("#vocab-category-filter-form", %{
        "category_filter" => %{"value" => to_string(food.id)}
      })
      |> render_change()

      assert has_element?(view, "#vocab-word-#{apple.id}")
      refute has_element?(view, "#vocab-word-#{train.id}")
      refute has_element?(view, "#vocab-word-#{book.id}")

      view
      |> form("#vocab-category-filter-form", %{
        "category_filter" => %{"value" => "uncategorized"}
      })
      |> render_change()

      assert has_element?(view, "#vocab-word-#{book.id}")
      refute has_element?(view, "#vocab-word-#{apple.id}")
      refute has_element?(view, "#vocab-word-#{train.id}")

      view
      |> form("#vocab-category-filter-form", %{"category_filter" => %{"value" => "all"}})
      |> render_change()

      assert has_element?(view, "#vocab-word-#{apple.id}")
      assert has_element?(view, "#vocab-word-#{train.id}")
      assert has_element?(view, "#vocab-word-#{book.id}")
    end

    test "scopes the due summary count and review link to the active category filter", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_category(user.id, "Food")
      {:ok, travel} = Vocabulary.create_category(user.id, "Travel")

      apple = dictionary_entry_fixture(%{simplified: "苹果"})
      train = dictionary_entry_fixture(%{simplified: "火车"})
      book = dictionary_entry_fixture(%{simplified: "书"})
      {:ok, _} = Vocabulary.mark_word(user.id, apple.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, train.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, book.id, "needs_practice")

      for {entry, category} <- [{apple, food}, {train, travel}] do
        Vocabulary.get_user_progress(user.id, entry.id)
        |> Ecto.Changeset.change(category_id: category.id)
        |> Repo.update!()
      end

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#due-count", "3")
      assert has_element?(view, "#start-review-link[href='/vocab/review']")

      view
      |> form("#vocab-category-filter-form", %{
        "category_filter" => %{"value" => to_string(food.id)}
      })
      |> render_change()

      assert has_element?(view, "#due-count", "1")
      assert has_element?(view, "#start-review-link[href='/vocab/review?category=#{food.id}']")

      view
      |> form("#vocab-category-filter-form", %{
        "category_filter" => %{"value" => "uncategorized"}
      })
      |> render_change()

      assert has_element?(view, "#due-count", "1")

      assert has_element?(
               view,
               "#start-review-link[href='/vocab/review?category=uncategorized']"
             )

      view
      |> form("#vocab-category-filter-form", %{"category_filter" => %{"value" => "all"}})
      |> render_change()

      assert has_element?(view, "#due-count", "3")
      assert has_element?(view, "#start-review-link[href='/vocab/review']")
    end

    test "batches missing-definition lookups on import and refreshes when definitions arrive", %{
      conn: conn,
      user: user
    } do
      start_supervised!(DeepSeekFake)
      DeepSeekFake.reset()

      old_deepseek = Application.get_env(:language_app, DeepSeek)
      Application.put_env(:language_app, DeepSeek, adapter: DeepSeekFake)

      on_exit(fn ->
        if is_nil(old_deepseek) do
          Application.delete_env(:language_app, DeepSeek)
        else
          Application.put_env(:language_app, DeepSeek, old_deepseek)
        end
      end)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      view
      |> form("#vocab-import-form", %{
        "import" => %{"words" => "躺平，佛系", "category_id" => "", "new_category" => ""}
      })
      |> render_submit()

      flat = Vocabulary.get_dictionary_entry_by_simplified("躺平")
      buddha = Vocabulary.get_dictionary_entry_by_simplified("佛系")
      assert flat.pinyin == ""
      assert flat.definitions == []
      assert has_element?(view, "#vocab-word-#{flat.id}")
      assert view |> element("#vocab-word-#{flat.id}") |> render() =~ "No definition yet"

      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert Enum.sort(job.args["entry_ids"]) == Enum.sort([flat.id, buddha.id])

      DeepSeekFake.set(
        lookup: [
          %{
            "words" => [
              %{
                "simplified" => "躺平",
                "pinyin" => "tǎng píng",
                "definitions" => ["to lie flat", "to opt out"],
                "hsk_level" => 7
              },
              %{
                "simplified" => "佛系",
                "pinyin" => "fó xì",
                "definitions" => ["laid-back"],
                "hsk_level" => 7
              }
            ]
          }
        ]
      )

      assert {:ok, %{updated: 2}} = LookupWordDefinitionsWorker.perform(job)
      assert :ok = WordLookup.broadcast_updated(job.args["entry_ids"])

      assert render(view) =~ "to lie flat"
      assert view |> element("#vocab-word-#{buddha.id}") |> render() =~ "laid-back"
    end

    test "shows an error when importing an empty list", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      view
      |> form("#vocab-import-form", %{
        "import" => %{"words" => " , ", "category_id" => "", "new_category" => ""}
      })
      |> render_submit()

      assert has_element?(view, "#vocab-import-panel")
      assert render(view) =~ "Enter at least one Chinese word separated by commas."
      assert has_element?(view, "#saved-count", "0")
    end

    test "shows Russian import instructions and Cyrillic validation feedback", %{
      conn: conn,
      user: user
    } do
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, "/ru/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      panel = view |> element("#vocab-import-panel") |> render()
      assert panel =~ "Russian words"
      assert panel =~ "мама, папа, книга"
      refute panel =~ "Chinese words"

      view
      |> form("#vocab-import-form", %{
        "import" => %{"words" => "hello", "category_id" => "", "new_category" => ""}
      })
      |> render_submit()

      assert render(view) =~ "Cyrillic letters"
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
