defmodule LanguageAppWeb.LibraryLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Library, Vocabulary}

  describe "library home (/) for guests" do
    test "renders HSK filter pills, story cards, cover URLs, and no drafts", %{conn: conn} do
      story_one =
        story_fixture(%{
          title_zh: "忙碌的早上",
          title_en: "A Busy Morning",
          hsk_level: 1,
          status: "published",
          cover_image_url: "covers/dinner.jpg"
        })

      chapter_fixture(story_one)
      chapter_fixture(story_one)

      story_two =
        story_fixture(%{
          title_zh: "我的家",
          title_en: "My Family",
          hsk_level: 2,
          status: "published",
          cover_image_url: nil
        })

      chapter_fixture(story_two)

      draft = story_fixture(%{title_zh: "草稿故事", title_en: "Draft Story", hsk_level: 3})

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#library-page")
      assert has_element?(view, "#library-header")
      assert has_element?(view, "#hsk-filters")
      assert has_element?(view, "#filter-hsk-all")

      # Discrete levels present among published stories only; no bands or HSK0.
      assert has_element?(view, "#filter-hsk-1")
      assert has_element?(view, "#filter-hsk-2")
      refute has_element?(view, "#filter-hsk-3")
      refute has_element?(view, "#filter-hsk-0")

      assert has_element?(view, "#library-count")
      assert view |> element("#library-count") |> render() =~ "2 stories"

      assert has_element?(view, "#story-card-#{story_one.id}")
      assert has_element?(view, "#story-card-#{story_two.id}")
      refute has_element?(view, "#story-card-#{draft.id}")

      assert has_element?(
               view,
               "#story-card-#{story_one.id} a[href='/stories/#{story_one.id}']"
             )

      card_one = view |> element("#story-card-#{story_one.id}") |> render()
      assert card_one =~ "A Busy Morning"
      assert card_one =~ "忙碌的早上"
      assert card_one =~ "HSK 1"
      assert card_one =~ "2 chapters"

      card_two = view |> element("#story-card-#{story_two.id}") |> render()
      assert card_two =~ "My Family"
      assert card_two =~ "我的家"
      assert card_two =~ "HSK 2"
      assert card_two =~ "1 chapter"

      # Cover images resolve storage keys to signed URLs; missing covers fall back to placeholder.
      assert has_element?(
               view,
               "#story-cover-#{story_one.id}[src^='/uploads/covers/dinner.jpg?']"
             )

      assert has_element?(view, "#story-cover-placeholder-#{story_two.id}")
      refute has_element?(view, "#story-cover-#{story_two.id}")

      # Signed-out visitors get a sign-in affordance and no Continue state.
      assert has_element?(view, "#library-sign-in[href='/users/log-in']")
      refute has_element?(view, "#library-account-link")
      assert has_element?(view, "#library-car-mode-link[href='/car-mode']")
      refute has_element?(view, "#library-tone-guess-link")
      refute has_element?(view, "#library-listening-game-link")
    end

    test "falls back to a placeholder for an invalid cover key", %{conn: conn} do
      story =
        story_fixture(%{status: "published", cover_image_url: "../not-a-key", hsk_level: 1})

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#story-card-#{story.id}")
      assert has_element?(view, "#story-cover-placeholder-#{story.id}")
      refute has_element?(view, "#story-cover-#{story.id}")
    end

    test "filters stories by HSK level and resets the story stream", %{conn: conn} do
      level_one =
        story_fixture(%{title_en: "Level One", hsk_level: 1, status: "published"})

      level_two =
        story_fixture(%{title_en: "Level Two", hsk_level: 2, status: "published"})

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#story-card-#{level_one.id}")
      assert has_element?(view, "#story-card-#{level_two.id}")

      view |> element("#filter-hsk-1") |> render_click()

      assert has_element?(view, "#filter-hsk-1[aria-pressed='true']")
      assert has_element?(view, "#filter-hsk-all[aria-pressed='false']")
      assert has_element?(view, "#story-card-#{level_one.id}")
      refute has_element?(view, "#story-card-#{level_two.id}")
      assert view |> element("#library-count") |> render() =~ "1 story"

      view |> element("#filter-hsk-2") |> render_click()
      refute has_element?(view, "#story-card-#{level_one.id}")
      assert has_element?(view, "#story-card-#{level_two.id}")

      view |> element("#filter-hsk-all") |> render_click()
      assert has_element?(view, "#story-card-#{level_one.id}")
      assert has_element?(view, "#story-card-#{level_two.id}")
      assert view |> element("#library-count") |> render() =~ "2 stories"
    end

    test "shows the empty state when there are no published stories", %{conn: conn} do
      story_fixture(%{status: "draft", hsk_level: 1})

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#library-empty")
      assert has_element?(view, "#filter-hsk-all")
      refute has_element?(view, "#filter-hsk-1")
      assert view |> element("#library-count") |> render() =~ "No stories"
    end

    test "does not show Continue progress for guests even if another user has progress", %{
      conn: conn
    } do
      user = user_fixture()

      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter)

      {:ok, _} =
        Library.update_user_story_progress(user.id, story.id, %{
          chapter_id: chapter.id,
          sentence_id: sentence.id,
          percent_complete: 35.0
        })

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#story-card-#{story.id}")
      refute has_element?(view, "#story-continue-#{story.id}")
      refute has_element?(view, "#story-progress-#{story.id}")
    end

    test "does not show known-word percentages for guests", %{conn: conn} do
      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter)
      entry = dictionary_entry_fixture(%{simplified: "你好", hsk_level: 1})
      token_fixture(sentence, %{dictionary_entry_id: entry.id, hsk_level: 1})

      {:ok, view, _html} = live(conn, ~p"/")

      refute has_element?(view, "#story-known-percent-#{story.id}")
    end
  end

  describe "library home (/) for signed-in users" do
    setup :register_and_log_in_user

    test "uses consistent styling for the library top action buttons", %{conn: conn} do
      {:ok, view, _html} = conn |> live(~p"/")

      classes =
        for id <- [
              "library-community-link",
              "library-custom-link",
              "library-car-mode-link",
              "library-tone-guess-link",
              "library-listening-game-link"
            ] do
          html = view |> element("##{id}") |> render()
          [_, class] = Regex.run(~r/class="([^"]+)"/, html)
          class
        end

      assert length(Enum.uniq(classes)) == 1
      assert hd(classes) =~ "inline-flex min-h-11 items-center"
      assert hd(classes) =~ "rounded-full border border-base-300/70 bg-base-200/50"
    end

    test "shows greeting, account link, and Continue badge/progress from story progress", %{
      conn: conn,
      user: user
    } do
      story =
        story_fixture(%{
          title_zh: "电影之夜",
          title_en: "Movie Night",
          hsk_level: 2,
          status: "published"
        })

      _chapter_one = chapter_fixture(story)
      chapter_two = chapter_fixture(story)
      sentence_two = sentence_fixture(chapter_two)

      fresh_story =
        story_fixture(%{title_en: "Fresh Story", hsk_level: 1, status: "published"})

      chapter_fixture(fresh_story)

      {:ok, _} =
        Library.update_user_story_progress(user.id, story.id, %{
          chapter_id: chapter_two.id,
          sentence_id: sentence_two.id,
          percent_complete: 40.0
        })

      {:ok, view, _html} = live(conn, ~p"/")

      greeting = view |> element("#library-greeting") |> render()
      assert greeting =~ user.username
      assert has_element?(view, "#library-account-link[href='/account']")
      refute has_element?(view, "#library-sign-in")
      assert has_element?(view, "#library-custom-link[href='/custom']")
      assert has_element?(view, "#library-car-mode-link[href='/car-mode']")
      assert has_element?(view, "#library-tone-guess-link[href='/vocab/tone-guess']")
      assert has_element?(view, "#library-listening-game-link[href='/vocab/listen']")

      rendered = render(view)
      {custom_position, _} = :binary.match(rendered, "library-custom-link")
      {car_position, _} = :binary.match(rendered, "library-car-mode-link")
      {tone_position, _} = :binary.match(rendered, "library-tone-guess-link")
      {listening_position, _} = :binary.match(rendered, "library-listening-game-link")
      assert custom_position < car_position
      assert car_position < tone_position
      assert tone_position < listening_position

      # Story with progress: Continue badge, progress bar, chapter position, percent.
      assert has_element?(view, "#story-card-#{story.id}")
      assert has_element?(view, "#story-continue-#{story.id}")

      assert has_element?(
               view,
               "#story-progress-#{story.id}[role='progressbar'][aria-valuenow='40']"
             )

      assert view |> element("#story-progress-#{story.id}") |> render() =~ "width: 40%"
      assert view |> element("#story-meta-#{story.id}") |> render() =~ "Chapter 2 of 2"
      assert view |> element("#story-progress-label-#{story.id}") |> render() =~ "40%"

      # Story without progress: chapter count only.
      assert has_element?(view, "#story-card-#{fresh_story.id}")
      refute has_element?(view, "#story-continue-#{fresh_story.id}")
      assert view |> element("#story-meta-#{fresh_story.id}") |> render() =~ "1 chapter"
    end

    test "filters still work for signed-in users and preserve Continue state", %{
      conn: conn,
      user: user
    } do
      story =
        story_fixture(%{title_en: "Continued", hsk_level: 1, status: "published"})

      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter)

      other =
        story_fixture(%{title_en: "Other Level", hsk_level: 2, status: "published"})

      {:ok, _} =
        Library.update_user_story_progress(user.id, story.id, %{
          chapter_id: chapter.id,
          sentence_id: sentence.id,
          percent_complete: 50.0
        })

      {:ok, view, _html} = live(conn, ~p"/")

      view |> element("#filter-hsk-1") |> render_click()

      assert has_element?(view, "#story-card-#{story.id}")
      assert has_element?(view, "#story-continue-#{story.id}")
      refute has_element?(view, "#story-card-#{other.id}")
    end

    test "shows the percentage of known words for each story", %{
      conn: conn,
      user: user
    } do
      story_one =
        story_fixture(%{title_en: "Half Known", hsk_level: 1, status: "published"})

      chapter = chapter_fixture(story_one)
      sentence = sentence_fixture(chapter)
      entry_one = dictionary_entry_fixture(%{simplified: "你好", hsk_level: 1})
      entry_two = dictionary_entry_fixture(%{simplified: "世界", hsk_level: 1})
      token_fixture(sentence, %{dictionary_entry_id: entry_one.id, hsk_level: 1})
      token_fixture(sentence, %{dictionary_entry_id: entry_two.id, hsk_level: 1})

      story_two =
        story_fixture(%{title_en: "Fully Known", hsk_level: 2, status: "published"})

      chapter_two = chapter_fixture(story_two)
      sentence_two = sentence_fixture(chapter_two)
      entry_three = dictionary_entry_fixture(%{simplified: "学校", hsk_level: 2})
      token_fixture(sentence_two, %{dictionary_entry_id: entry_three.id, hsk_level: 2})

      {:ok, _} = Vocabulary.mark_word(user.id, entry_one.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, entry_three.id, "known")

      {:ok, view, _html} = live(conn, ~p"/")

      assert view |> element("#story-known-percent-#{story_one.id}") |> render() =~
               "50% known"

      assert view |> element("#story-known-percent-#{story_two.id}") |> render() =~
               "100% known"

      view |> element("#filter-hsk-1") |> render_click()

      assert view |> element("#story-known-percent-#{story_one.id}") |> render() =~
               "50% known"
    end
  end

  describe "home discovery experience" do
    test "guests see lightweight categories, curated shelves, and no personal sections", %{
      conn: conn
    } do
      official =
        story_fixture(%{
          title_en: "Official New",
          title_zh: "官方新故事",
          hsk_level: 1,
          status: "published"
        })

      chapter_fixture(official)

      author = user_fixture(%{username: "story_author"})

      community =
        story_fixture(%{
          title_en: "Learner Tale",
          title_zh: "学习者的故事",
          hsk_level: 2,
          status: "published",
          source: "custom",
          author_id: author.id
        })

      chapter_fixture(community)

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#library-categories")
      assert has_element?(view, "#library-category-library")
      assert has_element?(view, "#library-category-community")
      refute has_element?(view, "#library-category-mine")
      refute has_element?(view, "#library-continue-section")
      refute has_element?(view, "#filter-category-mine")

      assert has_element?(view, "#library-new-shelf")
      assert has_element?(view, "#new-shelf-card-#{official.id}")
      assert has_element?(view, "#library-community-shelf")
      assert has_element?(view, "#community-shelf-card-#{community.id}")

      # Community cards carry lightweight source metadata in the main grid.
      assert has_element?(view, "#story-card-#{community.id}")
      assert view |> element("#story-source-#{community.id}") |> render() =~ "Community"
      assert view |> element("#story-source-#{community.id}") |> render() =~ "@story_author"

      # Default browse remains all published stories with the legacy count.
      assert view |> element("#library-count") |> render() =~ "2 stories"
    end

    test "new shelf level uses progress in the active language", %{conn: conn} do
      user = user_fixture()

      zh_story =
        story_fixture(%{
          title_en: "Chinese Two",
          title_zh: "中文二",
          hsk_level: 2,
          status: "published"
        })

      zh_chapter = chapter_fixture(zh_story)

      ru_one =
        story_fixture(%{
          language_code: "ru",
          title_en: "Russian One",
          title_zh: "Русский один",
          hsk_level: 1,
          status: "published"
        })

      ru_chapter = chapter_fixture(ru_one)
      ru_sentence = sentence_fixture(ru_chapter)

      story_fixture(%{
        language_code: "ru",
        title_en: "Russian Two",
        title_zh: "Русский два",
        hsk_level: 2,
        status: "published"
      })
      |> chapter_fixture()

      {:ok, _} =
        Library.update_user_story_progress(user.id, ru_one.id, %{
          chapter_id: ru_chapter.id,
          sentence_id: ru_sentence.id,
          percent_complete: 10.0,
          last_read_at: ~U[2026-01-01 00:00:00Z]
        })

      {:ok, _} =
        Library.update_user_story_progress(user.id, zh_story.id, %{
          chapter_id: zh_chapter.id,
          percent_complete: 10.0,
          last_read_at: ~U[2026-01-02 00:00:00Z]
        })

      {:ok, view, _html} = conn |> log_in_user(user) |> live("/ru")
      shelf = view |> element("#library-new-shelf") |> render()
      assert shelf =~ "New at A1"
      refute shelf =~ "A2"
    end

    test "signed-in learners get a Continue hero and personal/category shortcuts", %{
      conn: conn
    } do
      user = user_fixture(%{username: "hero_reader"})

      story =
        story_fixture(%{
          title_en: "Continue Me",
          title_zh: "继续读我",
          hsk_level: 2,
          status: "published"
        })

      _chapter_one = chapter_fixture(story)
      chapter_two = chapter_fixture(story)
      sentence = sentence_fixture(chapter_two)

      {:ok, _} =
        Library.update_user_story_progress(user.id, story.id, %{
          chapter_id: chapter_two.id,
          sentence_id: sentence.id,
          percent_complete: 62.0
        })

      my_story =
        story_fixture(%{
          title_en: "My Custom Tale",
          title_zh: "我的故事",
          hsk_level: 1,
          status: "published",
          source: "custom",
          author_id: user.id
        })

      chapter_fixture(my_story)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/")

      assert has_element?(view, "#library-continue-section")
      assert has_element?(view, "#continue-hero")
      assert has_element?(view, "#continue-hero-link-#{story.id}[href='/stories/#{story.id}']")
      assert has_element?(view, "#continue-hero-progress-#{story.id}[aria-valuenow='62']")

      assert view |> element("#continue-hero-meta-#{story.id}") |> render() =~
               "Chapter 2 of 2"

      assert has_element?(view, "#continue-hero-resume-#{story.id}[href='/stories/#{story.id}']")
      assert has_element?(view, "#library-category-mine")
      assert has_element?(view, "#filter-category-mine")

      refute has_element?(view, "#library-category-mine[aria-pressed='true']")
      assert view |> element("#library-category-mine") |> render() =~ "1 story"
    end

    test "search, category, and HSK filters round-trip through the URL", %{conn: conn} do
      user = user_fixture(%{username: "filter_user"})

      busy =
        story_fixture(%{
          title_en: "A Busy Morning",
          title_zh: "忙碌的早上",
          hsk_level: 1,
          status: "published"
        })

      other =
        story_fixture(%{
          title_en: "Quiet Night",
          title_zh: "安静的夜晚",
          hsk_level: 2,
          status: "published"
        })

      community =
        story_fixture(%{
          title_en: "Community Morning",
          title_zh: "社区早上",
          hsk_level: 1,
          status: "published",
          source: "custom",
          author_id: user_fixture().id
        })

      my_story =
        story_fixture(%{
          title_en: "My Morning",
          title_zh: "我的早上",
          hsk_level: 2,
          status: "published",
          source: "custom",
          author_id: user.id
        })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/")
      assert view |> element("#library-count") |> render() =~ "4 stories"

      # Search updates the URL and survives reload.
      view |> form("#library-search-form", q: "busy") |> render_change()
      search_path = assert_patch(view)
      assert search_path =~ "q=busy"
      assert has_element?(view, "#library-search-input[value='busy']")
      assert has_element?(view, "#story-card-#{busy.id}")
      refute has_element?(view, "#story-card-#{other.id}")
      refute has_element?(view, "#story-card-#{community.id}")

      {:ok, restored_search, _html} = live(conn, search_path)
      assert has_element?(restored_search, "#library-search-input[value='busy']")
      assert has_element?(restored_search, "#story-card-#{busy.id}")
      assert restored_search |> element("#library-count") |> render() =~ "1 story"

      # Clearing search keeps no stale query in the URL.
      restored_search |> element("#library-search-clear") |> render_click()
      cleared_path = assert_patch(restored_search)
      refute cleared_path =~ "q="
      assert restored_search |> element("#library-count") |> render() =~ "4 stories"

      # Category filter updates URL and results.
      restored_search |> element("#filter-category-community") |> render_click()
      community_path = assert_patch(restored_search)
      assert community_path =~ "category=community"
      assert has_element?(restored_search, "#filter-category-community[aria-pressed='true']")
      assert has_element?(restored_search, "#story-card-#{community.id}")
      refute has_element?(restored_search, "#story-card-#{busy.id}")

      # HSK filter combines with category and survives reload.
      restored_search |> element("#filter-hsk-1") |> render_click()
      level_path = assert_patch(restored_search)
      assert level_path =~ "category=community"
      assert level_path =~ "level=1"
      assert has_element?(restored_search, "#filter-hsk-1[aria-pressed='true']")

      {:ok, restored_level, _html} =
        conn |> log_in_user(user) |> live(level_path)

      assert has_element?(restored_level, "#filter-category-community[aria-pressed='true']")
      assert has_element?(restored_level, "#filter-hsk-1[aria-pressed='true']")
      assert has_element?(restored_level, "#story-card-#{community.id}")
      refute has_element?(restored_level, "#story-card-#{my_story.id}")

      # Mine category only includes the signed-in user's custom stories.
      restored_level |> element("#filter-hsk-all") |> render_click()
      assert_patch(restored_level)
      restored_level |> element("#filter-category-mine") |> render_click()
      mine_path = assert_patch(restored_level)
      assert mine_path =~ "category=mine"
      assert has_element?(restored_level, "#story-card-#{my_story.id}")
      refute has_element?(restored_level, "#story-card-#{community.id}")
    end

    test "New stories See all filters the library shelf and scrolls to results", %{
      conn: conn
    } do
      hsk_one =
        story_fixture(%{title_en: "Fresh HSK One", status: "published", hsk_level: 1})

      hsk_two =
        story_fixture(%{title_en: "Fresh HSK Two", status: "published", hsk_level: 2})

      chapter_fixture(hsk_one)
      chapter_fixture(hsk_two)

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#library-new-shelf-see-all")

      view |> element("#library-new-shelf-see-all") |> render_click()
      path = assert_patch(view)
      assert path =~ "category=official"
      refute path =~ "level="
      assert_push_event(view, "scroll-to-browse", %{})
      assert has_element?(view, "#story-card-#{hsk_one.id}")
      assert has_element?(view, "#story-card-#{hsk_two.id}")
    end

    test "top category tiles filter the browse grid and request a scroll to results", %{
      conn: conn
    } do
      official =
        story_fixture(%{title_en: "Official Tile", status: "published", hsk_level: 1})

      chapter_fixture(official)

      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#library-page[phx-hook$='LibraryHome']")

      view |> element("#library-category-library") |> render_click()
      path = assert_patch(view)
      assert path =~ "category=official"
      assert_push_event(view, "scroll-to-browse", %{})
      assert has_element?(view, "#library-category-library[aria-pressed='true']")
      assert has_element?(view, "#story-card-#{official.id}")
    end

    test "invalid URL params canonicalize back to the default home URL", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/"}}} =
               live(conn, "/?level=99&category=bogus&page=0")
    end

    test "browse pagination loads more stories progressively and restores page from URL", %{
      conn: conn
    } do
      stories =
        for index <- 1..13 do
          story =
            story_fixture(%{
              title_en: "Paged Story #{index}",
              title_zh: "分页故事#{index}",
              hsk_level: 1,
              status: "published"
            })

          chapter_fixture(story)
          story
        end

      oldest = hd(stories)

      {:ok, view, _html} = live(conn, ~p"/")
      assert view |> element("#library-count") |> render() =~ "13 stories"
      assert has_element?(view, "#library-load-more")
      refute has_element?(view, "#story-card-#{oldest.id}")

      view |> element("#library-load-more") |> render_click()
      second_page_path = assert_patch(view)
      assert second_page_path =~ "page=2"
      assert has_element?(view, "#story-card-#{oldest.id}")
      refute has_element?(view, "#library-load-more")

      {:ok, restored, _html} = live(conn, second_page_path)
      assert has_element?(restored, "#story-card-#{oldest.id}")
      refute has_element?(restored, "#library-load-more")
    end

    test "searches story content across characters, pinyin, and English by frequency", %{
      conn: conn
    } do
      apple =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          traditional: "蘋果",
          pinyin: "píng guǒ",
          definitions: ["apple"],
          hsk_level: 1
        })

      high = story_fixture(%{title_en: "High Frequency", hsk_level: 1, status: "published"})
      high_chapter = chapter_fixture(high)

      high_sentence =
        sentence_fixture(high_chapter, %{
          zh_text: "我吃苹果。",
          pinyin: "wǒ chī píng guǒ.",
          en_text: "I eat an apple."
        })

      for _ <- 1..3 do
        token_fixture(high_sentence, %{
          surface: "苹果",
          pinyin: "píng guǒ",
          dictionary_entry_id: apple.id
        })
      end

      low = story_fixture(%{title_en: "Low Frequency", hsk_level: 1, status: "published"})
      low_chapter = chapter_fixture(low)

      low_sentence =
        sentence_fixture(low_chapter, %{
          zh_text: "一个苹果。",
          pinyin: "yí gè píng guǒ.",
          en_text: "One apple."
        })

      token_fixture(low_sentence, %{
        surface: "苹果",
        pinyin: "píng guǒ",
        dictionary_entry_id: apple.id
      })

      other = story_fixture(%{title_en: "Other Story", hsk_level: 1, status: "published"})
      other_chapter = chapter_fixture(other)

      other_sentence =
        sentence_fixture(other_chapter, %{zh_text: "你好。", pinyin: "nǐ hǎo.", en_text: "Hello."})

      token_fixture(other_sentence)

      {:ok, view, _html} = live(conn, ~p"/")

      assert has_element?(view, "#library-search-hint")
      refute has_element?(view, "#library-search-summary")

      view |> form("#library-search-form", q: "苹果") |> render_change()
      search_path = assert_patch(view)

      assert search_path =~ "q="
      assert has_element?(view, "#library-search-summary")
      assert view |> element("#library-search-summary") |> render() =~ "苹果"
      refute has_element?(view, "#library-search-hint")

      assert has_element?(view, "#story-card-#{high.id}")
      assert has_element?(view, "#story-card-#{low.id}")
      refute has_element?(view, "#story-card-#{other.id}")
      assert has_element?(view, "#story-match-count-#{high.id}", "3 matches")
      assert has_element?(view, "#story-match-count-#{low.id}", "1 match")
      assert view |> element("#story-match-snippet-#{high.id}") |> render() =~ "我吃苹果"

      html = render(view)
      high_position = :binary.match(html, "story-card-#{high.id}") |> elem(0)
      low_position = :binary.match(html, "story-card-#{low.id}") |> elem(0)
      assert high_position < low_position

      {:ok, restored, _html} = live(conn, search_path)
      assert has_element?(restored, "#library-search-input[value='苹果']")
      assert has_element?(restored, "#story-card-#{high.id}")
      assert has_element?(restored, "#story-match-count-#{high.id}", "3 matches")

      restored |> form("#library-search-form", q: "ping guo") |> render_change()
      pinyin_path = assert_patch(restored)
      assert pinyin_path =~ "q=ping"
      assert has_element?(restored, "#story-card-#{high.id}")
      assert has_element?(restored, "#story-card-#{low.id}")
      assert has_element?(restored, "#story-match-count-#{high.id}", "3 matches")

      restored |> form("#library-search-form", q: "apple") |> render_change()
      assert_patch(restored)
      assert has_element?(restored, "#story-card-#{high.id}")
      assert has_element?(restored, "#story-match-count-#{low.id}", "1 match")
      refute has_element?(restored, "#story-card-#{other.id}")

      restored |> form("#library-search-form", q: "zzz-no-match") |> render_change()
      assert_patch(restored)
      assert has_element?(restored, "#library-empty")
      refute has_element?(restored, "#story-card-#{high.id}")

      restored |> element("#library-search-clear") |> render_click()
      assert_patch(restored)
      assert has_element?(restored, "#library-search-hint")
      assert has_element?(restored, "#story-card-#{high.id}")
      assert has_element?(restored, "#story-card-#{low.id}")
      assert has_element?(restored, "#story-card-#{other.id}")
    end
  end

  describe "French library (/fr)" do
    test "filters French stories, shows CEFR level labels, and restores search", %{conn: conn} do
      french_one =
        story_fixture(%{
          language_code: "fr",
          title_zh: "Histoire en français",
          title_en: "French Story",
          hsk_level: 1,
          status: "published"
        })

      french_two =
        story_fixture(%{
          language_code: "fr",
          title_zh: "Deuxième histoire",
          title_en: "Second French Story",
          hsk_level: 2,
          status: "published"
        })

      chinese =
        story_fixture(%{
          title_zh: "中文故事",
          title_en: "Chinese Story",
          hsk_level: 1,
          status: "published"
        })

      {:ok, view, _html} = live(conn, "/fr")

      assert has_element?(view, "#library-page")
      assert has_element?(view, "#library-greeting", "Bonjour")
      assert has_element?(view, "#filter-hsk-1")
      assert has_element?(view, "#filter-hsk-2")
      refute has_element?(view, "#filter-hsk-7")
      assert view |> element("#filter-hsk-1") |> render() =~ "A1"
      refute view |> element("#filter-hsk-1") |> render() =~ "HSK"
      assert view |> element("#filter-hsk-2") |> render() =~ "A2"

      assert has_element?(view, "#story-card-#{french_one.id}")
      assert has_element?(view, "#story-card-#{french_two.id}")
      refute has_element?(view, "#story-card-#{chinese.id}")

      card = view |> element("#story-card-#{french_one.id}") |> render()
      assert card =~ "A1"
      refute card =~ "HSK"

      assert has_element?(
               view,
               "#library-search-input[placeholder='Search English, French, or accents…']"
             )

      view |> element("#filter-hsk-2") |> render_click()
      patched = assert_patch(view)
      assert String.starts_with?(patched, "/fr?")
      assert patched =~ "level=2"
      assert has_element?(view, "#story-card-#{french_two.id}")
      refute has_element?(view, "#story-card-#{french_one.id}")

      {:ok, restored, _html} = live(conn, "/fr?q=Histoire")
      assert has_element?(restored, "#library-search-input[value='Histoire']")
      assert has_element?(restored, "#story-card-#{french_one.id}")
      assert has_element?(restored, "#story-card-#{french_two.id}")
      refute has_element?(restored, "#story-card-#{chinese.id}")
    end
  end
end
