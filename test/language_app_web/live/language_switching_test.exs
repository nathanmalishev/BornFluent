defmodule LanguageAppWeb.LanguageSwitchingTest do
  use LanguageAppWeb.ConnCase, async: false

  defp russian_story_fixture do
    entry =
      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "дом#{unique_suffix()}",
        pinyin: "до́м#{unique_suffix()}",
        definitions: ["house"],
        hsk_level: 1
      })

    story =
      story_fixture(%{
        language_code: "ru",
        title_zh: "Русская история",
        title_en: "Russian Story",
        hsk_level: 1,
        status: "published"
      })

    chapter = chapter_fixture(story, %{title_zh: "Часть первая", title_en: "Chapter 1"})

    sentence =
      sentence_fixture(chapter, %{zh_text: "Привет.", pinyin: "Приве́т.", en_text: "Hello."})

    token_fixture(sentence, %{
      surface: "Привет",
      pinyin: "приве́т",
      dictionary_entry_id: entry.id,
      hsk_level: 1,
      char_start: 0,
      char_end: 6
    })

    story
  end

  defp spanish_story_fixture do
    entry =
      dictionary_entry_fixture(%{
        language_code: "es",
        simplified: "hola#{unique_suffix()}",
        pinyin: "hola#{unique_suffix()}",
        definitions: ["hello"],
        hsk_level: 1
      })

    story =
      story_fixture(%{
        language_code: "es",
        title_zh: "Historia en español",
        title_en: "Spanish Story",
        hsk_level: 1,
        status: "published"
      })

    chapter = chapter_fixture(story, %{title_zh: "Capítulo uno", title_en: "Chapter 1"})

    sentence =
      sentence_fixture(chapter, %{
        zh_text: "Hola, ¿cómo estás?",
        pinyin: "Hola, ¿cómo estás?",
        en_text: "Hello, how are you?"
      })

    token_fixture(sentence, %{
      surface: "Hola",
      lemma: "hola",
      pinyin: "hola",
      dictionary_entry_id: entry.id,
      hsk_level: 1,
      char_start: 0,
      char_end: 4
    })

    story
  end

  defp french_story_fixture do
    entry =
      dictionary_entry_fixture(%{
        language_code: "fr",
        simplified: "bonjour#{unique_suffix()}",
        pinyin: "bonjour",
        definitions: ["hello"],
        hsk_level: 1
      })

    story =
      story_fixture(%{
        language_code: "fr",
        title_zh: "Histoire en français",
        title_en: "French Story",
        hsk_level: 1,
        status: "published"
      })

    chapter = chapter_fixture(story, %{title_zh: "Chapitre un", title_en: "Chapter 1"})

    sentence =
      sentence_fixture(chapter, %{
        zh_text: "Bonjour, comment ça va ?",
        pinyin: "Bonjour, comment ça va ?",
        en_text: "Hello, how are you?"
      })

    token_fixture(sentence, %{
      surface: "Bonjour",
      lemma: "bonjour",
      pinyin: "bonjour",
      dictionary_entry_id: entry.id,
      hsk_level: 1,
      char_start: 0,
      char_end: 7
    })

    story
  end

  test "switching between Chinese and Russian changes the library and preserves URLs", %{
    conn: conn
  } do
    chinese =
      story_fixture(%{
        title_en: "Chinese Story",
        title_zh: "中文故事",
        hsk_level: 1,
        status: "published"
      })

    russian = russian_story_fixture()

    {:ok, zh_view, _html} = live(conn, ~p"/")
    assert has_element?(zh_view, "#story-card-#{chinese.id}")
    refute has_element?(zh_view, "#story-card-#{russian.id}")
    refute has_element?(zh_view, "#language-switch")

    {:ok, ru_view, _html} = live(conn, "/ru")
    assert has_element?(ru_view, "#story-card-#{russian.id}")
    refute has_element?(ru_view, "#story-card-#{chinese.id}")
    refute has_element?(ru_view, "#language-switch")
    assert ru_view |> render() =~ "A1"
    refute ru_view |> render() =~ "HSK 1"

    # Reload restores the same route + query state.
    {:ok, reloaded, _html} = live(conn, "/ru?q=Русская")
    assert has_element?(reloaded, "#story-card-#{russian.id}")
  end

  test "Russian reader renders Russian story and rejects cross-language story IDs", %{conn: conn} do
    russian = russian_story_fixture()
    chinese = story_fixture(%{title_en: "Chinese Story", hsk_level: 1, status: "published"})

    {:ok, view, _html} = live(conn, "/ru/stories/#{russian.id}")
    assert render(view) =~ "Привет"

    assert {:error, {:redirect, %{to: "/ru"}}} = live(conn, "/ru/stories/#{chinese.id}")
  end

  test "Spanish library and reader are isolated and restore URL state", %{conn: conn} do
    chinese =
      story_fixture(%{
        title_en: "Chinese Story",
        title_zh: "中文故事",
        hsk_level: 1,
        status: "published"
      })

    russian = russian_story_fixture()
    spanish = spanish_story_fixture()

    {:ok, es_view, _html} = live(conn, "/es")
    assert has_element?(es_view, "#story-card-#{spanish.id}")
    refute has_element?(es_view, "#story-card-#{chinese.id}")
    refute has_element?(es_view, "#story-card-#{russian.id}")
    assert has_element?(es_view, "#library-greeting", "Hola")
    assert es_view |> render() =~ "A1"
    refute es_view |> render() =~ "HSK 1"

    {:ok, reloaded, _html} = live(conn, "/es?q=Historia")
    assert has_element?(reloaded, "#story-card-#{spanish.id}")

    {:ok, reader, _html} = live(conn, "/es/stories/#{spanish.id}")
    assert render(reader) =~ "Hola"

    assert {:error, {:redirect, %{to: "/es"}}} = live(conn, "/es/stories/#{chinese.id}")
    assert {:error, {:redirect, %{to: "/es"}}} = live(conn, "/es/stories/#{russian.id}")
  end

  test "French library and reader are isolated and restore URL state", %{conn: conn} do
    chinese =
      story_fixture(%{
        title_en: "Chinese Story",
        title_zh: "中文故事",
        hsk_level: 1,
        status: "published"
      })

    russian = russian_story_fixture()
    spanish = spanish_story_fixture()
    french = french_story_fixture()

    {:ok, fr_view, _html} = live(conn, "/fr")
    assert has_element?(fr_view, "#story-card-#{french.id}")
    refute has_element?(fr_view, "#story-card-#{chinese.id}")
    refute has_element?(fr_view, "#story-card-#{russian.id}")
    refute has_element?(fr_view, "#story-card-#{spanish.id}")
    assert has_element?(fr_view, "#library-greeting", "Bonjour")
    assert fr_view |> render() =~ "A1"
    refute fr_view |> render() =~ "HSK 1"

    {:ok, reloaded, _html} = live(conn, "/fr?q=Histoire")
    assert has_element?(reloaded, "#story-card-#{french.id}")

    {:ok, reader, _html} = live(conn, "/fr/stories/#{french.id}")
    assert render(reader) =~ "Bonjour"

    assert {:error, {:redirect, %{to: "/fr"}}} = live(conn, "/fr/stories/#{chinese.id}")
    assert {:error, {:redirect, %{to: "/fr"}}} = live(conn, "/fr/stories/#{russian.id}")
    assert {:error, {:redirect, %{to: "/fr"}}} = live(conn, "/fr/stories/#{spanish.id}")
  end

  test "unknown single-segment paths return 404", %{conn: conn} do
    assert get(conn, "/xx").status == 404
  end

  test "Russian-only features redirect for Russian users", %{conn: conn} do
    {:ok, user} =
      LanguageApp.Accounts.register_user(%{
        username: "ru_learner_#{unique_suffix()}",
        password: "password1234"
      })

    conn = log_in_user(conn, user)

    assert {:error, {:redirect, %{to: "/ru"}}} =
             live(conn, "/ru/vocab/tone-guess")
  end

  test "signed-in default_language redirects unprefixed home to Russian", %{conn: conn} do
    user = user_fixture()

    {:ok, _settings} =
      LanguageApp.Settings.update_user_settings(user.id, %{default_language: "ru"})

    conn = log_in_user(conn, user)

    assert {:error, {:live_redirect, %{to: "/ru"}}} = live(conn, "/")
  end

  test "attribution page lists Russian and Chinese data licenses", %{conn: conn} do
    conn = get(conn, "/attribution")
    assert conn.status == 200
    body = conn.resp_body
    assert body =~ "CC BY-SA 4.0"
    assert body =~ "OpenRussian"
    assert body =~ "HSK 3.0"
    assert body =~ "Spanish"
    assert body =~ "French vocabulary and stories"
    assert body =~ "fr-FR-DeniseNeural"
    assert body =~ "FrequencyWords"
  end

  test "settings language cards switch routes and persist default_language", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, "/settings")
    assert has_element?(view, "#settings-language-zh[aria-pressed='true']")
    assert has_element?(view, "#settings-language-ru[aria-pressed='false']")

    view |> element("#settings-language-ru") |> render_click()
    assert_redirect(view, "/ru/settings")

    assert LanguageApp.Settings.get_user_settings(user.id).default_language == "ru"

    {:ok, ru_view, _html} = live(conn, "/ru/settings")
    assert has_element?(ru_view, "#settings-language-ru[aria-pressed='true']")
    assert has_element?(ru_view, "#settings-language-zh[aria-pressed='false']")
  end

  test "switching back to Chinese from settings updates the session language", %{conn: conn} do
    user = user_fixture()
    {:ok, _} = LanguageApp.Settings.update_user_settings(user.id, %{default_language: "ru"})
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, "/ru/settings")
    view |> element("#settings-language-zh") |> render_click()
    assert_redirect(view, "/zh/settings")

    assert LanguageApp.Settings.get_user_settings(user.id).default_language == "zh"

    # The literal /zh route runs the language pipeline on full reload.
    reloaded = get(conn, "/zh/settings")
    assert get_session(reloaded, "language_code") == "zh"
  end

  test "settings exposes Spanish and switching persists default_language", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, "/settings")
    assert has_element?(view, "#settings-language-es[aria-pressed='false']")

    view |> element("#settings-language-es") |> render_click()
    assert_redirect(view, "/es/settings")
    assert LanguageApp.Settings.get_user_settings(user.id).default_language == "es"

    {:ok, es_view, _html} = live(conn, "/es/settings")
    assert has_element?(es_view, "#settings-language-es[aria-pressed='true']")
    assert has_element?(es_view, "#settings-language-zh[aria-pressed='false']")
  end

  test "settings exposes French and switching persists default_language", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, "/settings")
    assert has_element?(view, "#settings-language-fr[aria-pressed='false']")

    view |> element("#settings-language-fr") |> render_click()
    assert_redirect(view, "/fr/settings")
    assert LanguageApp.Settings.get_user_settings(user.id).default_language == "fr"

    {:ok, fr_view, _html} = live(conn, "/fr/settings")
    assert has_element?(fr_view, "#settings-language-fr[aria-pressed='true']")
    assert has_element?(fr_view, "#settings-language-zh[aria-pressed='false']")
  end

  test "signed-in default_language redirects unprefixed home to Spanish", %{conn: conn} do
    user = user_fixture()

    {:ok, _settings} =
      LanguageApp.Settings.update_user_settings(user.id, %{default_language: "es"})

    conn = log_in_user(conn, user)

    assert {:error, {:live_redirect, %{to: "/es"}}} = live(conn, "/")
  end

  test "signed-in default_language redirects unprefixed home to French and preserves browse params",
       %{conn: conn} do
    user = user_fixture()

    {:ok, _settings} =
      LanguageApp.Settings.update_user_settings(user.id, %{default_language: "fr"})

    conn = log_in_user(conn, user)

    assert {:error, {:live_redirect, %{to: "/fr"}}} = live(conn, "/")

    assert {:error, {:live_redirect, %{to: "/fr?level=2&q=house"}}} =
             live(conn, "/?q=house&level=2")
  end

  test "Spanish routes forward language to bottom navigation and hide Practice", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)

    for path <- [
          "/es/settings",
          "/es/account",
          "/es/vocab",
          "/es/vocab/tags",
          "/es/community",
          "/es/custom",
          "/es/vocab/review"
        ] do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, "#nav-library[href='/es']"), "missing es library nav on #{path}"
      assert has_element?(view, "#nav-vocab[href='/es/vocab']"), "missing es vocab nav on #{path}"

      assert has_element?(view, "#nav-settings[href='/es/settings']"),
             "missing es settings nav on #{path}"

      refute has_element?(view, "#nav-practice"), "unexpected Practice nav on #{path}"
    end
  end

  test "French routes forward language to bottom navigation and hide Practice", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)

    for path <- [
          "/fr/settings",
          "/fr/account",
          "/fr/vocab",
          "/fr/vocab/tags",
          "/fr/community",
          "/fr/custom",
          "/fr/vocab/review"
        ] do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, "#nav-library[href='/fr']"), "missing fr library nav on #{path}"
      assert has_element?(view, "#nav-vocab[href='/fr/vocab']"), "missing fr vocab nav on #{path}"

      assert has_element?(view, "#nav-settings[href='/fr/settings']"),
             "missing fr settings nav on #{path}"

      refute has_element?(view, "#nav-practice"), "unexpected Practice nav on #{path}"
    end
  end

  test "library has no language toggle; study language lives in Settings", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")
    assert has_element?(view, "#library-header")
    refute has_element?(view, "#language-switch")
    refute has_element?(view, "#language-switcher-wrap")

    user = user_fixture()
    settings_conn = log_in_user(conn, user)
    {:ok, settings_view, _html} = live(settings_conn, ~p"/settings")
    assert has_element?(settings_view, "#settings-language-section")
    assert has_element?(settings_view, "#settings-language-zh")
    assert has_element?(settings_view, "#settings-language-ru")
    assert has_element?(settings_view, "#settings-language-es")
    assert has_element?(settings_view, "#settings-language-fr")
  end

  test "Russian routes forward language to bottom navigation and hide Practice", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)

    for path <- [
          "/ru/settings",
          "/ru/account",
          "/ru/vocab",
          "/ru/vocab/tags",
          "/ru/community",
          "/ru/custom",
          "/ru/vocab/review"
        ] do
      {:ok, view, _html} = live(conn, path)
      assert has_element?(view, "#nav-library[href='/ru']"), "missing ru library nav on #{path}"
      assert has_element?(view, "#nav-vocab[href='/ru/vocab']"), "missing ru vocab nav on #{path}"

      assert has_element?(view, "#nav-settings[href='/ru/settings']"),
             "missing ru settings nav on #{path}"

      refute has_element?(view, "#nav-practice"), "unexpected Practice nav on #{path}"
    end
  end

  test "settings language switch navigates when session language differs", %{conn: conn} do
    user = user_fixture()
    {:ok, _} = LanguageApp.Settings.update_user_settings(user.id, %{default_language: "ru"})
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, "/settings")
    view |> element("#settings-language-zh") |> render_click()
    assert_redirect(view, "/zh/settings")
    assert LanguageApp.Settings.get_user_settings(user.id).default_language == "zh"
  end

  test "signed-in user without persisted settings keeps device Russian on home", %{conn: _conn} do
    user = user_fixture()

    conn =
      build_conn_without_language()
      |> init_test_session(%{"language_code" => "ru"})
      |> post(~p"/users/log-in", %{
        "user" => %{"username" => user.username, "password" => "password1234"}
      })

    assert redirected_to(conn) == "/"
    conn = recycle(conn)
    assert {:error, {:live_redirect, %{to: "/ru"}}} = live(conn, "/")
  end

  test "Russian home redirect preserves browse params", %{conn: conn} do
    user = user_fixture()
    {:ok, _} = LanguageApp.Settings.update_user_settings(user.id, %{default_language: "ru"})
    conn = log_in_user(conn, user)

    assert {:error, {:live_redirect, %{to: "/ru?level=2&q=house"}}} =
             live(conn, "/?q=house&level=2")
  end

  test "Chinese /zh browse filters and search stay under /zh for Russian-default users", %{
    conn: conn
  } do
    user = user_fixture()
    {:ok, _} = LanguageApp.Settings.update_user_settings(user.id, %{default_language: "ru"})
    story_fixture(%{status: "published", hsk_level: 1, title_en: "A House", title_zh: "房子"})
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, "/zh")
    view |> element("#filter-hsk-1") |> render_click()
    level_path = assert_patch(view)
    assert level_path =~ "/zh"
    assert level_path =~ "level=1"

    view |> form("#library-search-form", q: "house") |> render_change()
    search_path = assert_patch(view)
    assert search_path =~ "/zh"
    assert search_path =~ "q=house"
  end

  test "unprefixed Russian story URL redirects to the /ru reader", %{conn: conn} do
    russian = russian_story_fixture()
    target = "/ru/stories/#{russian.id}"

    assert {:error, {:redirect, %{to: ^target}}} = live(conn, "/stories/#{russian.id}")

    fresh = build_conn_without_language()
    assert {:error, {:redirect, %{to: ^target}}} = live(fresh, "/stories/#{russian.id}")
  end

  test "unprefixed Russian story URL preserves the word query on redirect", %{conn: conn} do
    russian = russian_story_fixture()

    token =
      LanguageApp.Library.get_story_with_content(russian.id).chapters
      |> hd()
      |> Map.fetch!(:sentences)
      |> hd()
      |> Map.fetch!(:tokens)
      |> hd()

    target = "/ru/stories/#{russian.id}?word=#{token.id}"

    assert {:error, {:redirect, %{to: ^target}}} =
             live(conn, "/stories/#{russian.id}?word=#{token.id}")

    {:ok, view, _html} = live(conn, target)
    assert has_element?(view, "#word-sheet")
  end

  test "/zh review route keeps the literal /zh prefix on connected patches", %{conn: conn} do
    user = user_fixture()
    entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ", hsk_level: 1})
    {:ok, _} = LanguageApp.Vocabulary.mark_word(user.id, entry.id, "needs_practice")
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, "/zh/vocab/review")
    view |> element("#show-answer-button") |> render_click()
    patched = assert_patch(view)
    assert String.starts_with?(patched, "/zh/vocab/review?")
  end

  test "/fr review route keeps the literal /fr prefix on connected patches", %{conn: conn} do
    user = user_fixture()

    entry =
      dictionary_entry_fixture(%{
        language_code: "fr",
        simplified: "bonjour",
        pinyin: "",
        definitions: ["hello"],
        hsk_level: 1
      })

    {:ok, _} = LanguageApp.Vocabulary.mark_word(user.id, entry.id, "needs_practice")
    conn = log_in_user(conn, user)

    {:ok, view, _html} = live(conn, "/fr/vocab/review")
    view |> element("#show-answer-button") |> render_click()
    patched = assert_patch(view)
    assert String.starts_with?(patched, "/fr/vocab/review?")
  end

  test "Russian library and vocab omit unavailable Chinese-only feature links", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)

    {:ok, lib_view, _html} = live(conn, "/ru")
    refute has_element?(lib_view, "#library-tone-guess-link")
    refute has_element?(lib_view, "#library-listening-game-link")
    refute has_element?(lib_view, "#nav-practice")

    {:ok, vocab_view, _html} = live(conn, "/ru/vocab")
    refute has_element?(vocab_view, "#tone-guess-link")
    refute has_element?(vocab_view, "#listening-game-link")

    assert {:error, {:redirect, %{to: "/ru"}}} = live(conn, "/ru/vocab/listen")
  end

  test "Spanish library, car mode, custom story, and flashcards show CEFR A1 labels", %{
    conn: conn
  } do
    spanish = spanish_story_fixture()
    user = user_fixture()
    {:ok, user} = LanguageApp.Accounts.accept_terms(user)
    conn = log_in_user(conn, user)

    {:ok, lib, _html} = live(conn, "/es")
    assert lib |> element("#filter-hsk-1") |> render() =~ "A1"
    refute lib |> element("#filter-hsk-1") |> render() =~ "HSK"
    assert lib |> element("#story-card-#{spanish.id}") |> render() =~ "A1"
    refute lib |> element("#story-card-#{spanish.id}") |> render() =~ "HSK"

    {:ok, car, _html} = live(conn, "/es/car-mode")
    assert car |> element("#car-category-hsk-1") |> render() =~ "A1"
    refute car |> element("#car-category-hsk-1") |> render() =~ "HSK"

    {:ok, custom, _html} = live(conn, "/es/custom/new/prompt")
    level_options = custom |> element("#custom-hsk-level") |> render()
    assert level_options =~ "A1"
    assert level_options =~ "C2"
    refute level_options =~ "HSK"

    entry =
      dictionary_entry_fixture(%{
        language_code: "es",
        simplified: "casa#{unique_suffix()}",
        pinyin: "casa#{unique_suffix()}",
        definitions: ["house"],
        hsk_level: 1
      })

    {:ok, _} = LanguageApp.Vocabulary.mark_word(user.id, entry.id, "needs_practice")
    {:ok, review, _html} = live(conn, "/es/vocab/review?level=1")
    assert review |> element("#flashcard-level-1") |> render() =~ "A1"
    refute review |> element("#flashcard-level-1") |> render() =~ "HSK"
    assert has_element?(review, "#flashcard-level-label", "A1")
  end

  test "Spanish hides tone guesser and practice and redirects direct URLs", %{conn: conn} do
    user = user_fixture()
    conn = log_in_user(conn, user)

    {:ok, lib_view, _html} = live(conn, "/es")
    refute has_element?(lib_view, "#library-tone-guess-link")
    refute has_element?(lib_view, "#nav-practice")

    {:ok, vocab_view, _html} = live(conn, "/es/vocab")
    refute has_element?(vocab_view, "#tone-guess-link")
    assert has_element?(vocab_view, "#listening-game-link")

    {:ok, listen_view, _html} = live(conn, "/es/vocab/listen")
    assert has_element?(listen_view, "#listening-setup")
    assert listen_view |> render() =~ "A1"
    refute listen_view |> render() =~ "HSK"

    assert {:error, {:redirect, %{to: "/es"}}} = live(conn, "/es/vocab/tone-guess")
    assert {:error, {:redirect, %{to: "/es"}}} = live(conn, "/es/practice")
  end

  test "French hides tone guesser and practice and exposes listening and number games", %{
    conn: conn
  } do
    user = user_fixture()
    conn = log_in_user(conn, user)

    {:ok, lib_view, _html} = live(conn, "/fr")
    refute has_element?(lib_view, "#library-tone-guess-link")
    refute has_element?(lib_view, "#nav-practice")
    assert has_element?(lib_view, "#library-listening-game-link[href='/fr/vocab/listen']")

    {:ok, vocab_view, _html} = live(conn, "/fr/vocab")
    refute has_element?(vocab_view, "#tone-guess-link")
    assert has_element?(vocab_view, "#listening-game-link[href='/fr/vocab/listen']")

    {:ok, listen_view, _html} = live(conn, "/fr/vocab/listen")
    assert has_element?(listen_view, "#listening-setup")
    assert listen_view |> render() =~ "A1"
    refute listen_view |> render() =~ "HSK"

    assert has_element?(
             listen_view,
             "#listening-numbers-practice-link[href='/fr/vocab/listen/numbers']"
           )

    assert has_element?(
             listen_view,
             "#listening-numbers-spot-link[href='/fr/vocab/listen/numbers/spot']"
           )

    {:ok, numbers_view, _html} = live(conn, "/fr/vocab/listen/numbers")
    assert has_element?(numbers_view, "#numbers-setup")
    assert has_element?(numbers_view, "#numbers-back-link[href='/fr/vocab/listen']")

    {:ok, spot_view, _html} = live(conn, "/fr/vocab/listen/numbers/spot")
    assert has_element?(spot_view, "#spot-setup")
    assert has_element?(spot_view, "#spot-back-link[href='/fr/vocab/listen/numbers']")

    assert {:error, {:redirect, %{to: "/fr"}}} = live(conn, "/fr/vocab/tone-guess")
    assert {:error, {:redirect, %{to: "/fr"}}} = live(conn, "/fr/practice")
  end

  test "French library, car mode, custom story, and flashcards show CEFR A1 labels", %{
    conn: conn
  } do
    french = french_story_fixture()
    user = user_fixture()
    {:ok, user} = LanguageApp.Accounts.accept_terms(user)
    conn = log_in_user(conn, user)

    {:ok, lib, _html} = live(conn, "/fr")
    assert lib |> element("#filter-hsk-1") |> render() =~ "A1"
    refute lib |> element("#filter-hsk-1") |> render() =~ "HSK"
    assert lib |> element("#story-card-#{french.id}") |> render() =~ "A1"
    refute lib |> element("#story-card-#{french.id}") |> render() =~ "HSK"

    {:ok, car, _html} = live(conn, "/fr/car-mode")
    assert car |> element("#car-category-hsk-1") |> render() =~ "A1"
    refute car |> element("#car-category-hsk-1") |> render() =~ "HSK"

    {:ok, custom, _html} = live(conn, "/fr/custom/new/prompt")
    level_options = custom |> element("#custom-hsk-level") |> render()
    assert level_options =~ "A1"
    assert level_options =~ "C2"
    refute level_options =~ "HSK"

    entry =
      dictionary_entry_fixture(%{
        language_code: "fr",
        simplified: "maison#{unique_suffix()}",
        pinyin: "",
        definitions: ["house"],
        hsk_level: 1
      })

    {:ok, _} = LanguageApp.Vocabulary.mark_word(user.id, entry.id, "needs_practice")
    {:ok, review, _html} = live(conn, "/fr/vocab/review?level=1")
    assert review |> element("#flashcard-level-1") |> render() =~ "A1"
    refute review |> element("#flashcard-level-1") |> render() =~ "HSK"
    assert has_element?(review, "#flashcard-level-label", "A1")
  end

  test "Russian library, car mode, custom story, and flashcards show CEFR A1 labels", %{
    conn: conn
  } do
    russian = russian_story_fixture()
    user = user_fixture()
    {:ok, user} = LanguageApp.Accounts.accept_terms(user)
    conn = log_in_user(conn, user)

    {:ok, lib, _html} = live(conn, "/ru")
    assert lib |> element("#filter-hsk-1") |> render() =~ "A1"
    refute lib |> element("#filter-hsk-1") |> render() =~ "HSK"
    assert lib |> element("#story-card-#{russian.id}") |> render() =~ "A1"
    refute lib |> element("#story-card-#{russian.id}") |> render() =~ "HSK"

    {:ok, car, _html} = live(conn, "/ru/car-mode")
    assert car |> element("#car-category-hsk-1") |> render() =~ "A1"
    refute car |> element("#car-category-hsk-1") |> render() =~ "HSK"

    {:ok, custom, _html} = live(conn, "/ru/custom/new/prompt")
    level_options = custom |> element("#custom-hsk-level") |> render()
    assert level_options =~ "A1"
    assert level_options =~ "C2"
    refute level_options =~ "HSK"

    entry =
      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "дом#{unique_suffix()}",
        pinyin: "до́м#{unique_suffix()}",
        definitions: ["house"],
        hsk_level: 1
      })

    {:ok, _} = LanguageApp.Vocabulary.mark_word(user.id, entry.id, "needs_practice")
    {:ok, review, _html} = live(conn, "/ru/vocab/review?level=1")
    assert review |> element("#flashcard-level-1") |> render() =~ "A1"
    refute review |> element("#flashcard-level-1") |> render() =~ "HSK"
    assert has_element?(review, "#flashcard-level-label", "A1")
  end
end
