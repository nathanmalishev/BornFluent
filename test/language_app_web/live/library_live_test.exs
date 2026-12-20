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
              "library-tone-guess-link"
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

      rendered = render(view)
      {custom_position, _} = :binary.match(rendered, "library-custom-link")
      {car_position, _} = :binary.match(rendered, "library-car-mode-link")
      {tone_position, _} = :binary.match(rendered, "library-tone-guess-link")
      assert custom_position < car_position
      assert car_position < tone_position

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
end
