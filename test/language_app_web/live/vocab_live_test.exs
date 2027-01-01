defmodule LanguageAppWeb.VocabLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  import Ecto.Query

  alias LanguageApp.Repo
  alias LanguageApp.Content.{DeepSeek, WordLookup}
  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.Content.Workers.{GenerateWordAudioWorker, LookupWordDefinitionsWorker}
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.{Tag, UserWordProgress}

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
      assert has_element?(view, "#vocab-manage-tags-link[href='/vocab/tags']")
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

    test "searches non-ASCII saved words case-insensitively", %{conn: conn, user: user} do
      russian =
        dictionary_entry_fixture(%{
          simplified: "москва",
          pinyin: "moskva",
          definitions: ["Moscow"],
          language_code: "ru"
        })

      other =
        dictionary_entry_fixture(%{
          simplified: "книга",
          pinyin: "kniga",
          definitions: ["book"],
          language_code: "ru"
        })

      {:ok, _} = Vocabulary.mark_word(user.id, russian.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, other.id, "learning")

      {:ok, view, _html} = conn |> log_in_user(user) |> live("/ru/vocab")

      view |> form("#vocab-search-form", %{"query" => "Москва"}) |> render_change()

      search_path = assert_patch(view)
      parsed = URI.parse(search_path)
      assert parsed.path == "/ru/vocab"
      assert URI.decode_query(parsed.query) |> Map.get("q") == "Москва"

      assert has_element?(view, "#vocab-word-#{russian.id}")
      refute has_element?(view, "#vocab-word-#{other.id}")

      # Reloading the patched URL restores the same search results.
      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(search_path)
      assert has_element?(reloaded, "#vocab-word-#{russian.id}")
      refute has_element?(reloaded, "#vocab-word-#{other.id}")
    end

    test "mass imports comma-separated words with zero or more tags", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      refute has_element?(view, "#vocab-import-panel")
      view |> element("#vocab-import-toggle") |> render_click()
      assert_patch(view, ~p"/vocab?import=1")
      assert has_element?(view, "#vocab-import-panel")
      assert has_element?(view, "#vocab-import-form")

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => "苹果, 香蕉，书",
          "tag_ids" => [],
          "new_tags" => "Lesson 1, Class 5"
        }
      })
      |> render_submit()

      assert has_element?(view, "#saved-count", "3")
      lesson = Repo.get_by!(Tag, user_id: user.id, name: "Lesson 1")
      class = Repo.get_by!(Tag, user_id: user.id, name: "Class 5")

      for word <- ["苹果", "香蕉", "书"] do
        entry = Vocabulary.get_dictionary_entry_by_simplified(word)
        assert entry
        progress = Vocabulary.get_user_progress(user.id, entry.id)
        assert progress.status == "learning"
        assert Enum.sort(Enum.map(progress.tags, & &1.id)) == Enum.sort([lesson.id, class.id])
        assert has_element?(view, "#vocab-word-#{entry.id}")
        assert has_element?(view, "#vocab-tag-#{entry.id}-#{lesson.id}", "Lesson 1")
        assert has_element?(view, "#vocab-tag-#{entry.id}-#{class.id}", "Class 5")
      end

      assert has_element?(view, "#vocab-tag-filters")
      assert render(view) =~ "Imported 3 words with tags: Lesson 1, Class 5"
    end

    test "does not add the same word to a user's vocabulary twice", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      form = %{
        "import" => %{"words" => "重复词", "tag_ids" => [], "new_tags" => ""}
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

    test "adds tags to existing words when add_to_existing is enabled", %{
      conn: conn,
      user: user
    } do
      {:ok, old_tag} = Vocabulary.create_tag(user.id, "Old")
      {:ok, target_tag} = Vocabulary.create_tag(user.id, "Target")
      entry = dictionary_entry_fixture(%{simplified: "苹果"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      {:ok, _} = Vocabulary.set_word_tags(user.id, entry.id, [old_tag.id])

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()
      assert has_element?(view, "#vocab-import-add-existing")

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => "苹果",
          "tag_ids" => [to_string(target_tag.id)],
          "new_tags" => "",
          "add_to_existing" => "true"
        }
      })
      |> render_submit()

      progress = Vocabulary.get_user_progress(user.id, entry.id)
      assert Enum.sort(Enum.map(progress.tags, & &1.id)) == Enum.sort([old_tag.id, target_tag.id])
      assert has_element?(view, "#saved-count", "1")
      assert render(view) =~ "Added tags to 1 word: Target"
    end

    test "adding tags to existing words does not enqueue shared word audio generation", %{
      conn: conn,
      user: user
    } do
      {:ok, old_tag} = Vocabulary.create_tag(user.id, "Old audio")
      {:ok, target_tag} = Vocabulary.create_tag(user.id, "Target audio")
      existing = dictionary_entry_fixture(%{simplified: "旧词"})
      {:ok, _} = Vocabulary.mark_word(user.id, existing.id, "learning")
      {:ok, _} = Vocabulary.set_word_tags(user.id, existing.id, [old_tag.id])

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => "旧词, 新词",
          "tag_ids" => [to_string(target_tag.id)],
          "new_tags" => "",
          "add_to_existing" => "true"
        }
      })
      |> render_submit()

      progress = Vocabulary.get_user_progress(user.id, existing.id)
      assert target_tag.id in Enum.map(progress.tags, & &1.id)
      new_entry = Vocabulary.get_dictionary_entry_by_simplified("新词")
      assert new_entry

      jobs = all_enqueued(worker: GenerateWordAudioWorker)
      enqueued_ids = Enum.map(jobs, & &1.args["dictionary_entry_id"])
      assert new_entry.id in enqueued_ids
      refute existing.id in enqueued_ids
    end

    test "shows a pending audio indicator and clears it when audio generation completes", %{
      conn: conn,
      user: user
    } do
      entry =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"]
        })

      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      assert :ok = GenerateWordAudioWorker.enqueue(entry.id)

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(GenerateWordAudioWorker)),
        set: [state: "executing"]
      )

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#vocab-word-#{entry.id}")
      assert has_element?(view, "#vocab-audio-loading-#{entry.id}", "Preparing audio…")
      refute has_element?(view, "#vocab-definition-loading-#{entry.id}")

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(GenerateWordAudioWorker)),
        set: [state: "completed"]
      )

      {:ok, _updated} =
        entry
        |> Ecto.Changeset.change(audio_url: "test/audio/words/pending-cleared.mp3")
        |> Repo.update()

      # Oban emits telemetry after the job state is persisted as completed.
      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: word_audio_job(entry),
          state: :success,
          result: {:ok, %{skipped: false}}
        }
      )

      refute has_element?(view, "#vocab-audio-loading-#{entry.id}")
    end

    test "clears a pending audio indicator when its job completes as skipped", %{
      conn: conn,
      user: user
    } do
      entry = dictionary_entry_fixture(%{definitions: ["apple"]})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      assert :ok = GenerateWordAudioWorker.enqueue(entry.id)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      assert has_element?(view, "#vocab-audio-loading-#{entry.id}")

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(GenerateWordAudioWorker)),
        set: [state: "completed"]
      )

      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: word_audio_job(entry),
          state: :success,
          result: {:ok, %{skipped: true}}
        }
      )

      refute has_element?(view, "#vocab-audio-loading-#{entry.id}")
    end

    test "clears a pending audio indicator when its job is discarded", %{
      conn: conn,
      user: user
    } do
      entry = dictionary_entry_fixture(%{definitions: ["banana"]})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      assert :ok = GenerateWordAudioWorker.enqueue(entry.id)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      assert has_element?(view, "#vocab-audio-loading-#{entry.id}")

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(GenerateWordAudioWorker)),
        set: [state: "discarded"]
      )

      :telemetry.execute(
        [:oban, :job, :exception],
        %{},
        %{
          job: word_audio_job(entry),
          state: :discard,
          result: {:error, :tts_failed}
        }
      )

      refute has_element?(view, "#vocab-audio-loading-#{entry.id}")
    end

    test "keeps a pending audio indicator while its job remains retryable", %{
      conn: conn,
      user: user
    } do
      entry = dictionary_entry_fixture(%{definitions: ["cherry"]})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      assert :ok = GenerateWordAudioWorker.enqueue(entry.id)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      assert has_element?(view, "#vocab-audio-loading-#{entry.id}")

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(GenerateWordAudioWorker)),
        set: [state: "retryable"]
      )

      :telemetry.execute(
        [:oban, :job, :exception],
        %{},
        %{
          job: word_audio_job(entry),
          state: :failure,
          result: {:error, :tts_failed}
        }
      )

      assert has_element?(view, "#vocab-audio-loading-#{entry.id}")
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
            "tag_ids" => [],
            "new_tags" => ""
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

    test "imports with existing tags and combines tag filters (any/all/untagged)", %{
      conn: conn,
      user: user
    } do
      other = user_fixture()
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      {:ok, class} = Vocabulary.create_tag(user.id, "Class 5")
      {:ok, _other_tag} = Vocabulary.create_tag(other.id, "Other")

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
          "tag_ids" => [to_string(food.id), to_string(class.id)],
          "new_tags" => ""
        }
      })
      |> render_submit()

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => "火车",
          "tag_ids" => [to_string(travel.id)],
          "new_tags" => ""
        }
      })
      |> render_submit()

      assert Enum.sort(Enum.map(Vocabulary.get_user_progress(user.id, apple.id).tags, & &1.id)) ==
               Enum.sort([food.id, class.id])

      assert Enum.map(Vocabulary.get_user_progress(user.id, train.id).tags, & &1.id) == [
               travel.id
             ]

      view |> element("#vocab-import-toggle") |> render_click()
      assert_patch(view, ~p"/vocab")

      view |> element("#vocab-tag-filter-#{food.id}") |> render_click()
      assert_patch(view, ~p"/vocab?tags=#{food.id}")
      assert has_element?(view, "#vocab-word-#{apple.id}")
      refute has_element?(view, "#vocab-word-#{train.id}")
      refute has_element?(view, "#vocab-word-#{book.id}")

      # URL filter state restores on reload.
      {:ok, reloaded, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab?tags=#{food.id}")

      assert has_element?(reloaded, "#vocab-word-#{apple.id}")
      refute has_element?(reloaded, "#vocab-word-#{train.id}")
      assert has_element?(reloaded, "#vocab-tag-filter-#{food.id}[aria-pressed='true']")

      # Add a second tag: defaults to ANY, then ALL combines.
      reloaded |> element("#vocab-tag-filter-#{travel.id}") |> render_click()
      any_path = assert_patch(reloaded)
      any_query = URI.parse(any_path).query |> URI.decode_query()
      assert any_query["tags"] == "#{food.id},#{travel.id}"
      refute Map.has_key?(any_query, "tag_match")
      assert has_element?(reloaded, "#vocab-tag-match-toggle")

      reloaded |> element("#vocab-tag-match-all") |> render_click()
      match_path = assert_patch(reloaded)
      match_query = URI.parse(match_path).query |> URI.decode_query()
      assert match_query["tag_match"] == "all"
      refute has_element?(reloaded, "#vocab-word-#{apple.id}")
      refute has_element?(reloaded, "#vocab-word-#{train.id}")
      assert has_element?(reloaded, "#vocab-empty")

      reloaded |> element("#vocab-tag-filter-all") |> render_click()
      assert has_element?(reloaded, "#vocab-word-#{apple.id}")
      assert has_element?(reloaded, "#vocab-word-#{train.id}")
      assert has_element?(reloaded, "#vocab-word-#{book.id}")

      reloaded |> element("#vocab-tag-filter-untagged") |> render_click()
      assert_patch(reloaded, ~p"/vocab?tags=untagged")
      assert has_element?(reloaded, "#vocab-word-#{book.id}")
      refute has_element?(reloaded, "#vocab-word-#{apple.id}")
      refute has_element?(reloaded, "#vocab-word-#{train.id}")
    end

    test "keeps the untagged filter when its result becomes empty", %{conn: conn, user: user} do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      book = dictionary_entry_fixture(%{simplified: "书"})
      {:ok, _} = Vocabulary.mark_word(user.id, book.id, "learning")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab?tags=untagged")

      assert has_element?(view, "#vocab-word-#{book.id}")
      assert has_element?(view, "#vocab-tag-filter-untagged[aria-pressed='true']")

      view |> element("#vocab-edit-tags-#{book.id}") |> render_click()
      editor_path = assert_patch(view)
      assert URI.parse(editor_path).query |> URI.decode_query() |> Map.get("tags") == "untagged"

      view |> element("#vocab-tag-toggle-#{book.id}-#{food.id}") |> render_click()

      refute has_element?(view, "#vocab-word-#{book.id}")
      assert has_element?(view, "#vocab-empty")
      assert has_element?(view, "#vocab-tag-filter-untagged[aria-pressed='true']")

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(editor_path)
      refute has_element?(reloaded, "#vocab-word-#{book.id}")
      assert has_element?(reloaded, "#vocab-empty")
      assert has_element?(reloaded, "#vocab-tag-filter-untagged[aria-pressed='true']")
    end

    test "keeps patch targets inside the /zh live session", %{conn: conn, user: user} do
      entry = dictionary_entry_fixture(%{simplified: "书"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live("/zh/vocab")

      assert has_element?(view, "#vocab-manage-tags-link[href='/zh/vocab/tags']")
      view |> element("#vocab-filter-learning") |> render_click()
      path = assert_patch(view)
      assert String.starts_with?(path, "/zh/vocab?")
      assert has_element?(view, "#vocab-empty")
    end

    test "normalizes structured tags params instead of raising", %{conn: conn, user: user} do
      entry = dictionary_entry_fixture(%{simplified: "书"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

      {:ok, view, _html} = conn |> log_in_user(user) |> live("/vocab?tags[x]=1")

      assert has_element?(view, "#vocab-word-#{entry.id}")
      view |> element("#vocab-filter-learning") |> render_click()
      path = assert_patch(view)
      query = URI.parse(path).query |> URI.decode_query()
      assert query["filter"] == "learning"
      refute Map.has_key?(query, "tags")
    end

    test "scopes the due summary count and review link to the active tag filter", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")

      apple = dictionary_entry_fixture(%{simplified: "苹果"})
      train = dictionary_entry_fixture(%{simplified: "火车"})
      book = dictionary_entry_fixture(%{simplified: "书"})
      {:ok, _} = Vocabulary.mark_word(user.id, apple.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, train.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, book.id, "needs_practice")
      {:ok, _} = Vocabulary.set_word_tags(user.id, apple.id, [food.id])
      {:ok, _} = Vocabulary.set_word_tags(user.id, train.id, [travel.id])

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#due-count", "3")
      assert has_element?(view, "#start-review-link[href='/vocab/review']")

      view |> element("#vocab-tag-filter-#{food.id}") |> render_click()

      assert has_element?(view, "#due-count", "1")
      assert has_element?(view, "#start-review-link[href='/vocab/review?tags=#{food.id}']")

      view |> element("#vocab-tag-filter-untagged") |> render_click()

      assert has_element?(view, "#due-count", "1")
      assert has_element?(view, "#start-review-link[href='/vocab/review?tags=untagged']")

      view |> element("#vocab-tag-filter-all") |> render_click()

      assert has_element?(view, "#due-count", "3")
      assert has_element?(view, "#start-review-link[href='/vocab/review']")
    end

    test "edits tags per word through a URL-driven editor and creates new tags inline", %{
      conn: conn,
      user: user
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      apple = dictionary_entry_fixture(%{simplified: "苹果"})
      {:ok, _} = Vocabulary.mark_word(user.id, apple.id, "learning")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      refute has_element?(view, "#vocab-tag-editor-#{apple.id}")
      view |> element("#vocab-edit-tags-#{apple.id}") |> render_click()
      assert_patch(view, ~p"/vocab?edit_tags=#{apple.id}")
      assert has_element?(view, "#vocab-tag-editor-#{apple.id}")

      {:ok, reloaded, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab?edit_tags=#{apple.id}")

      assert has_element?(reloaded, "#vocab-tag-editor-#{apple.id}")

      reloaded |> element("#vocab-tag-toggle-#{apple.id}-#{food.id}") |> render_click()
      assert has_element?(reloaded, "#vocab-tag-#{apple.id}-#{food.id}", "Food")

      assert has_element?(
               reloaded,
               "#vocab-tag-toggle-#{apple.id}-#{food.id}[aria-pressed='true']"
             )

      reloaded
      |> form("#vocab-new-tag-form-#{apple.id}", %{"tag" => %{"name" => "Teacher Mary"}})
      |> render_submit()

      teacher = Repo.get_by!(Tag, user_id: user.id, name: "Teacher Mary")
      assert has_element?(reloaded, "#vocab-tag-#{apple.id}-#{teacher.id}", "Teacher Mary")
      assert has_element?(reloaded, "#flash-info", "Added tag \"Teacher Mary\" to this word.")

      progress = Vocabulary.get_user_progress(user.id, apple.id)
      assert Enum.sort(Enum.map(progress.tags, & &1.name)) == ["Food", "Teacher Mary"]

      reloaded |> element("#vocab-tag-toggle-#{apple.id}-#{food.id}") |> render_click()
      refute has_element?(reloaded, "#vocab-tag-#{apple.id}-#{food.id}")
    end

    test "search and status filters are URL-driven and restore on reload", %{
      conn: conn,
      user: user
    } do
      apple =
        dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ", definitions: ["apple"]})

      book = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", definitions: ["book"]})
      {:ok, _} = Vocabulary.mark_word(user.id, apple.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, book.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      view |> element("#vocab-filter-known") |> render_click()
      assert_patch(view, ~p"/vocab?filter=known")
      assert has_element?(view, "#vocab-word-#{book.id}")
      refute has_element?(view, "#vocab-word-#{apple.id}")

      view |> form("#vocab-search-form", %{"query" => "zzz"}) |> render_change()
      search_path = assert_patch(view)
      query = URI.parse(search_path).query |> URI.decode_query()
      assert query["filter"] == "known"
      assert query["q"] == "zzz"
      assert has_element?(view, "#vocab-empty")

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(search_path)
      assert has_element?(reloaded, "#vocab-filter-known[aria-pressed='true']")
      assert has_element?(reloaded, "#vocab-empty")

      reloaded |> element("#vocab-reset-filters") |> render_click()
      assert_patch(reloaded, ~p"/vocab")
      assert has_element?(reloaded, "#vocab-word-#{apple.id}")
      assert has_element?(reloaded, "#vocab-word-#{book.id}")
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
        "import" => %{"words" => "躺平，佛系", "tag_ids" => [], "new_tags" => ""}
      })
      |> render_submit()

      flat = Vocabulary.get_dictionary_entry_by_simplified("躺平")
      buddha = Vocabulary.get_dictionary_entry_by_simplified("佛系")
      assert flat.pinyin == ""
      assert flat.definitions == []
      assert has_element?(view, "#vocab-word-#{flat.id}")
      assert has_element?(view, "#vocab-definition-loading-#{flat.id}")
      assert view |> element("#vocab-word-#{flat.id}") |> render() =~ "Looking up definition…"

      assert has_element?(
               view,
               "#vocab-definitions-loading-banner",
               "Looking up definitions for 2 words…"
             )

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
      refute has_element?(view, "#vocab-definitions-loading-banner")
      refute has_element?(view, "#vocab-definition-loading-#{flat.id}")
      refute has_element?(view, "#vocab-definition-loading-#{buddha.id}")
    end

    test "static render keeps eligible lookups loading and marks capped entries unavailable", %{
      conn: conn,
      user: user
    } do
      eligible = dictionary_entry_fixture(%{simplified: "待查词", pinyin: "", definitions: []})
      capped = dictionary_entry_fixture(%{simplified: "封顶词", pinyin: "", definitions: []})

      {:ok, _} = Vocabulary.mark_word(user.id, eligible.id, "learning", enqueue_lookup: false)
      {:ok, _} = Vocabulary.mark_word(user.id, capped.id, "learning", enqueue_lookup: false)

      Repo.update_all(
        from(d in LanguageApp.Vocabulary.DictionaryEntry, where: d.id == ^capped.id),
        set: [definition_lookup_attempts: 5]
      )

      body =
        conn
        |> log_in_user(user)
        |> get(~p"/vocab")
        |> html_response(200)

      assert body =~ "vocab-definition-loading-#{eligible.id}"
      refute body =~ "vocab-definition-unavailable-#{eligible.id}"
      assert body =~ "vocab-definition-unavailable-#{capped.id}"
      refute body =~ "vocab-definition-loading-#{capped.id}"
    end

    test "clears the definition spinner when an unresolved lookup job completes", %{
      conn: conn,
      user: user
    } do
      entry = dictionary_entry_fixture(%{simplified: "生僻词", pinyin: "", definitions: []})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#vocab-definition-loading-#{entry.id}")
      assert has_element?(view, "#vocab-definitions-loading-banner")

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(LookupWordDefinitionsWorker)),
        set: [state: "completed"]
      )

      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: lookup_job(entry),
          state: :success,
          result: {:ok, %{updated_ids: [], unresolved_ids: [entry.id]}}
        }
      )

      refute has_element?(view, "#vocab-definition-loading-#{entry.id}")
      refute has_element?(view, "#vocab-definitions-loading-banner")

      assert has_element?(
               view,
               "#vocab-definition-unavailable-#{entry.id}",
               "Definition unavailable"
             )
    end

    test "keeps the spinner while a lookup job is retryable and clears it when discarded", %{
      conn: conn,
      user: user
    } do
      entry = dictionary_entry_fixture(%{simplified: "重试词", pinyin: "", definitions: []})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      assert has_element?(view, "#vocab-definition-loading-#{entry.id}")

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(LookupWordDefinitionsWorker)),
        set: [state: "retryable"]
      )

      :telemetry.execute(
        [:oban, :job, :exception],
        %{},
        %{
          job: lookup_job(entry),
          state: :failure,
          result: {:error, :timeout}
        }
      )

      assert has_element?(view, "#vocab-definition-loading-#{entry.id}")
      assert has_element?(view, "#vocab-definitions-loading-banner")

      Repo.update_all(
        from(j in Oban.Job, where: j.worker == ^inspect(LookupWordDefinitionsWorker)),
        set: [state: "discarded"]
      )

      :telemetry.execute(
        [:oban, :job, :exception],
        %{},
        %{
          job: lookup_job(entry),
          state: :discard,
          result: {:error, :timeout}
        }
      )

      refute has_element?(view, "#vocab-definition-loading-#{entry.id}")
      refute has_element?(view, "#vocab-definitions-loading-banner")

      assert has_element?(
               view,
               "#vocab-definition-unavailable-#{entry.id}",
               "Definition unavailable"
             )
    end

    test "import form exposes a clear submitting/loading state", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      assert has_element?(view, "#vocab-import-form[phx-submit='import_words']")
      assert has_element?(view, "#vocab-import-submit")
      assert render(view) =~ "Importing…"

      assert has_element?(
               view,
               "#vocab-import-loading-note",
               "Saving words and queueing definition lookups"
             )

      submit_html = view |> element("#vocab-import-submit") |> render()
      assert submit_html =~ "phx-submit-loading:"
    end

    test "shows an error when importing an empty list", %{conn: conn, user: user} do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")
      view |> element("#vocab-import-toggle") |> render_click()

      view
      |> form("#vocab-import-form", %{
        "import" => %{"words" => " , ", "tag_ids" => [], "new_tags" => ""}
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
        "import" => %{"words" => "hello", "tag_ids" => [], "new_tags" => ""}
      })
      |> render_submit()

      assert render(view) =~ "Cyrillic letters"
    end

    test "shows French import instructions and accepts accented French words while rejecting Cyrillic and Han",
         %{conn: conn, user: user} do
      conn = log_in_user(conn, user)

      {:ok, view, _html} = live(conn, "/fr/vocab")
      assert has_element?(view, "#vocab-search[placeholder='French or English']")

      view |> element("#vocab-import-toggle") |> render_click()
      assert String.starts_with?(assert_patch(view), "/fr/vocab?")

      panel = view |> element("#vocab-import-panel") |> render()
      assert panel =~ "French words"
      assert panel =~ "bonjour, mère, maison"
      assert panel =~ "Paste French words"
      refute panel =~ "Chinese words"
      assert has_element?(view, "#vocab-import-words[placeholder='bonjour, mère, maison']")

      view
      |> form("#vocab-import-form", %{
        "import" => %{"words" => "bonjour, mère, maison", "tag_ids" => [], "new_tags" => ""}
      })
      |> render_submit()

      assert has_element?(view, "#saved-count", "3")

      for word <- ["bonjour", "mère", "maison"] do
        entry = Vocabulary.get_dictionary_entry_by_simplified(word, nil, language: "fr")
        assert entry
        assert has_element?(view, "#vocab-word-#{entry.id}")
        refute has_element?(view, "#vocab-word-pinyin-#{entry.id}")
      end

      # Accented French search matches the saved word.
      view |> form("#vocab-search-form", %{"query" => "mère"}) |> render_change()
      assert String.starts_with?(assert_patch(view), "/fr/vocab?")

      mere = Vocabulary.get_dictionary_entry_by_simplified("mère", nil, language: "fr")
      bonjour = Vocabulary.get_dictionary_entry_by_simplified("bonjour", nil, language: "fr")
      assert has_element?(view, "#vocab-word-#{mere.id}")
      refute has_element?(view, "#vocab-word-#{bonjour.id}")

      # Cyrillic and Han words are rejected for French imports.
      view
      |> form("#vocab-import-form", %{
        "import" => %{"words" => "привет", "tag_ids" => [], "new_tags" => ""}
      })
      |> render_submit()

      assert render(view) =~ "French letters or accents"
      assert has_element?(view, "#saved-count", "3")

      view
      |> form("#vocab-import-form", %{
        "import" => %{"words" => "你好", "tag_ids" => [], "new_tags" => ""}
      })
      |> render_submit()

      assert render(view) =~ "French letters or accents"
      assert has_element?(view, "#saved-count", "3")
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

  describe "pagination" do
    setup do
      user = user_fixture()

      entries =
        for _ <- 1..55 do
          entry = dictionary_entry_fixture(%{simplified: "词#{unique_suffix()}"})
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
          entry
        end

      %{user: user, entries: entries}
    end

    test "renders only one page of saved words and restores the page from the URL", %{
      conn: conn,
      user: user,
      entries: entries
    } do
      newest = List.last(entries)
      oldest = List.first(entries)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab")

      assert has_element?(view, "#vocab-pagination")
      assert has_element?(view, "#vocab-page-info", "Page 1 of 2")
      assert has_element?(view, "#vocab-page-prev[disabled]")
      refute has_element?(view, "#vocab-page-next[disabled]")
      assert vocab_card_count(view) == Vocabulary.default_saved_words_page_size()
      assert has_element?(view, "#vocab-word-#{newest.id}")
      refute has_element?(view, "#vocab-word-#{oldest.id}")

      view |> element("#vocab-page-next") |> render_click()
      assert_patch(view, ~p"/vocab?page=2")
      assert has_element?(view, "#vocab-page-info", "Page 2 of 2")
      assert has_element?(view, "#vocab-page-next[disabled]")
      assert vocab_card_count(view) == 5
      assert has_element?(view, "#vocab-word-#{oldest.id}")
      refute has_element?(view, "#vocab-word-#{newest.id}")

      # Reloading the URL restores the same page.
      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(~p"/vocab?page=2")
      assert has_element?(reloaded, "#vocab-page-info", "Page 2 of 2")
      assert has_element?(reloaded, "#vocab-word-#{oldest.id}")
      refute has_element?(reloaded, "#vocab-word-#{newest.id}")
    end

    test "clamps an out-of-range page param to the last page", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab?page=99")

      assert has_element?(view, "#vocab-page-info", "Page 2 of 2")
      assert vocab_card_count(view) == 5
      refute has_element?(view, "#vocab-page-prev[disabled]")

      # The rewritten canonical URL is rebuilt from the clamped page state.
      view |> element("#vocab-page-prev") |> render_click()
      assert_patch(view, ~p"/vocab")
      assert has_element?(view, "#vocab-page-info", "Page 1 of 2")
    end

    test "filtering, searching, and tag changes reset to page 1", %{
      conn: conn,
      user: user,
      entries: entries
    } do
      {:ok, tag} = Vocabulary.create_tag(user.id, "Food")
      {:ok, _} = Vocabulary.add_word_tag(user.id, List.last(entries).id, tag.id)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab?page=2")
      assert has_element?(view, "#vocab-page-info", "Page 2 of 2")

      view |> element("#vocab-filter-learning") |> render_click()
      assert_patch(view, ~p"/vocab?filter=learning")
      assert has_element?(view, "#vocab-page-info", "Page 1 of 2")

      view |> element("#vocab-page-next") |> render_click()
      assert_patch(view, ~p"/vocab?filter=learning&page=2")

      view |> form("#vocab-search-form", %{"query" => "词"}) |> render_change()
      search_path = assert_patch(view)
      refute URI.parse(search_path).query |> URI.decode_query() |> Map.has_key?("page")
      assert has_element?(view, "#vocab-page-info", "Page 1 of 2")

      view |> element("#vocab-tag-filter-#{tag.id}") |> render_click()
      tag_path = assert_patch(view)
      refute URI.parse(tag_path).query |> URI.decode_query() |> Map.has_key?("page")
    end

    test "importing with an existing and a new tag on a large vocabulary stays on page 1", %{
      conn: conn,
      user: user,
      entries: entries
    } do
      {:ok, existing_tag} = Vocabulary.create_tag(user.id, "Judy")
      target = List.first(entries)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab?page=2")
      view |> element("#vocab-import-toggle") |> render_click()

      view
      |> form("#vocab-import-form", %{
        "import" => %{
          "words" => target.simplified,
          "status" => "learning",
          "tag_ids" => [to_string(existing_tag.id)],
          "new_tags" => "clothes",
          "add_to_existing" => "true"
        }
      })
      |> render_submit()

      assert_patch(view, ~p"/vocab?import=1")
      assert has_element?(view, "#vocab-page-info", "Page 1 of 2")
      assert vocab_card_count(view) == Vocabulary.default_saved_words_page_size()

      clothes = Repo.get_by!(Tag, user_id: user.id, name: "clothes")
      progress = Vocabulary.get_user_progress(user.id, target.id)

      assert Enum.sort(Enum.map(progress.tags, & &1.id)) ==
               Enum.sort([existing_tag.id, clothes.id])
    end

    test "marking a word shrinks results and canonicalizes a clamped page URL", %{conn: conn} do
      user = user_fixture()

      entries =
        for _ <- 1..51 do
          entry = dictionary_entry_fixture(%{simplified: "词#{unique_suffix()}"})
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
          entry
        end

      page_two_entry = List.first(entries)

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab?filter=learning&page=2")

      assert has_element?(view, "#vocab-page-info", "Page 2 of 2")
      assert has_element?(view, "#vocab-word-#{page_two_entry.id}")
      assert vocab_card_count(view) == 1

      view |> element("#mark-known-#{page_two_entry.id}") |> render_click()

      assert_patch(view, ~p"/vocab?filter=learning")
      refute has_element?(view, "#vocab-pagination")
      refute has_element?(view, "#vocab-word-#{page_two_entry.id}")
      assert vocab_card_count(view) == 50

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(~p"/vocab?filter=learning")
      refute has_element?(reloaded, "#vocab-pagination")
      refute has_element?(reloaded, "#vocab-word-#{page_two_entry.id}")
      assert vocab_card_count(reloaded) == 50
    end

    test "keeps the edited word and tag editor visible when toggling a tag moves it to page 1", %{
      conn: conn
    } do
      user = user_fixture()
      {:ok, tag} = Vocabulary.create_tag(user.id, "Food")

      entries =
        for _ <- 1..51 do
          entry = dictionary_entry_fixture(%{simplified: "词#{unique_suffix()}"})
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
          entry
        end

      target = List.first(entries)
      now = DateTime.utc_now()

      Repo.update_all(
        from(p in UserWordProgress, where: p.user_id == ^user.id),
        set: [updated_at: DateTime.add(now, -3600, :second)]
      )

      Repo.update_all(
        from(p in UserWordProgress,
          where: p.user_id == ^user.id and p.dictionary_entry_id == ^target.id
        ),
        set: [updated_at: DateTime.add(now, -86_400, :second)]
      )

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab?page=2&edit_tags=#{target.id}")

      assert has_element?(view, "#vocab-page-info", "Page 2 of 2")
      assert has_element?(view, "#vocab-word-#{target.id}")
      assert has_element?(view, "#vocab-tag-editor-#{target.id}")

      view |> element("#vocab-tag-toggle-#{target.id}-#{tag.id}") |> render_click()

      path = assert_patch(view)
      query = URI.parse(path).query |> URI.decode_query()
      assert query["edit_tags"] == to_string(target.id)
      refute Map.has_key?(query, "page")
      assert has_element?(view, "#vocab-page-info", "Page 1 of 2")
      assert has_element?(view, "#vocab-word-#{target.id}")
      assert has_element?(view, "#vocab-tag-editor-#{target.id}")
      assert has_element?(view, "#vocab-tag-#{target.id}-#{tag.id}", "Food")

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(path)
      assert has_element?(reloaded, "#vocab-word-#{target.id}")
      assert has_element?(reloaded, "#vocab-tag-editor-#{target.id}")
    end

    test "keeps the edited word and tag editor visible when creating a tag moves it to page 1", %{
      conn: conn
    } do
      user = user_fixture()

      entries =
        for _ <- 1..51 do
          entry = dictionary_entry_fixture(%{simplified: "词#{unique_suffix()}"})
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
          entry
        end

      target = List.first(entries)
      now = DateTime.utc_now()

      Repo.update_all(
        from(p in UserWordProgress, where: p.user_id == ^user.id),
        set: [updated_at: DateTime.add(now, -3600, :second)]
      )

      Repo.update_all(
        from(p in UserWordProgress,
          where: p.user_id == ^user.id and p.dictionary_entry_id == ^target.id
        ),
        set: [updated_at: DateTime.add(now, -86_400, :second)]
      )

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab?page=2&edit_tags=#{target.id}")

      assert has_element?(view, "#vocab-tag-editor-#{target.id}")

      view
      |> form("#vocab-new-tag-form-#{target.id}", %{"tag" => %{"name" => "Teacher Mary"}})
      |> render_submit()

      path = assert_patch(view)
      query = URI.parse(path).query |> URI.decode_query()
      assert query["edit_tags"] == to_string(target.id)
      refute Map.has_key?(query, "page")
      assert has_element?(view, "#vocab-page-info", "Page 1 of 2")
      assert has_element?(view, "#vocab-word-#{target.id}")
      assert has_element?(view, "#vocab-tag-editor-#{target.id}")

      teacher = Repo.get_by!(Tag, user_id: user.id, name: "Teacher Mary")
      assert has_element?(view, "#vocab-tag-#{target.id}-#{teacher.id}", "Teacher Mary")

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(path)
      assert has_element?(reloaded, "#vocab-word-#{target.id}")
      assert has_element?(reloaded, "#vocab-tag-editor-#{target.id}")
    end

    test "toggling a tag off shrinks tagged results and canonicalizes a clamped page URL", %{
      conn: conn
    } do
      user = user_fixture()
      {:ok, tag} = Vocabulary.create_tag(user.id, "Food")

      entries =
        for _ <- 1..51 do
          entry = dictionary_entry_fixture(%{simplified: "词#{unique_suffix()}"})
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
          {:ok, _} = Vocabulary.add_word_tag(user.id, entry.id, tag.id)
          entry
        end

      page_two_entry = List.first(entries)

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/vocab?tags=#{tag.id}&page=2")

      assert has_element?(view, "#vocab-page-info", "Page 2 of 2")
      assert has_element?(view, "#vocab-word-#{page_two_entry.id}")
      assert vocab_card_count(view) == 1

      view |> element("#vocab-edit-tags-#{page_two_entry.id}") |> render_click()
      editor_path = assert_patch(view)
      assert URI.parse(editor_path).query |> URI.decode_query() |> Map.get("page") == "2"

      view |> element("#vocab-tag-toggle-#{page_two_entry.id}-#{tag.id}") |> render_click()

      path = assert_patch(view)
      query = URI.parse(path).query |> URI.decode_query()
      assert query["tags"] == to_string(tag.id)
      refute Map.has_key?(query, "page")
      refute has_element?(view, "#vocab-pagination")
      refute has_element?(view, "#vocab-word-#{page_two_entry.id}")
      assert vocab_card_count(view) == 50
    end
  end

  defp word_audio_job(entry) do
    %Oban.Job{
      worker: inspect(GenerateWordAudioWorker),
      args: %{"dictionary_entry_id" => entry.id}
    }
  end

  defp lookup_job(entry) do
    %Oban.Job{
      worker: inspect(LookupWordDefinitionsWorker),
      args: %{"entry_ids" => [entry.id]}
    }
  end

  defp vocab_card_count(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#vocab-list article")
    |> Enum.count()
  end
end
