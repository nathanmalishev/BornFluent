defmodule LanguageAppWeb.CarModeLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  defp add_chapter(story, texts, attrs \\ %{}) do
    chapter =
      chapter_fixture(
        story,
        Map.merge(
          %{
            title_en: "Chapter #{System.unique_integer([:positive])}",
            audio_url: "audio/car-#{unique_suffix()}.mp3",
            audio_duration_ms: length(texts) * 2000
          },
          Map.new(attrs)
        )
      )

    sentences =
      texts
      |> Enum.with_index()
      |> Enum.map(fn {zh_text, index} ->
        sentence_fixture(chapter, %{
          zh_text: zh_text,
          pinyin: "pinyin #{index}",
          en_text: "Sentence #{index + 1}",
          audio_start_ms: index * 2000,
          audio_end_ms: (index + 1) * 2000
        })
      end)

    {chapter, sentences}
  end

  describe "car mode (/car-mode)" do
    test "first screen lists HSK categories and official, community, and custom stories", %{
      conn: conn
    } do
      viewer = user_fixture(%{username: "car_driver"})

      official_one =
        story_fixture(%{
          title_en: "Official One",
          title_zh: "官方一",
          status: "published",
          source: "seed",
          hsk_level: 1
        })

      add_chapter(official_one, ["第一句。"])

      official_two =
        story_fixture(%{
          title_en: "Official Two",
          title_zh: "官方二",
          status: "published",
          source: "seed",
          hsk_level: 2
        })

      add_chapter(official_two, ["第二句。"])

      community =
        story_fixture(%{
          title_en: "Community Story",
          title_zh: "社区故事",
          status: "published",
          source: "custom",
          author_id: user_fixture().id,
          hsk_level: 1
        })

      add_chapter(community, ["社区句子。"])

      own_story =
        story_fixture(%{
          title_en: "My Custom Story",
          title_zh: "我的故事",
          status: "published",
          source: "custom",
          author_id: viewer.id,
          hsk_level: 2
        })

      add_chapter(own_story, ["我的句子。"])

      draft =
        story_fixture(%{
          title_en: "Draft Story",
          status: "draft",
          hsk_level: 1
        })

      add_chapter(draft, ["草稿。"])

      {:ok, view, _html} = conn |> log_in_user(viewer) |> live(~p"/car-mode")

      assert view |> element("#car-mode-title") |> render() =~ "Select stories"
      assert has_element?(view, "#car-category-hsk-1")
      assert has_element?(view, "#car-category-hsk-2")

      assert has_element?(view, "#car-story-option-#{official_one.id}")
      assert has_element?(view, "#car-story-option-#{official_two.id}")
      assert has_element?(view, "#car-story-option-#{community.id}")
      assert has_element?(view, "#car-story-option-#{own_story.id}")
      refute has_element?(view, "#car-story-option-#{draft.id}")

      assert view |> element("#car-story-option-#{community.id}") |> render() =~ "Community"
      assert view |> element("#car-story-option-#{own_story.id}") |> render() =~ "Your story"

      # Selecting whole HSK 1 category selects official + community at that level.
      view |> element("#car-category-hsk-1") |> render_click()

      assert has_element?(view, "#car-story-option-#{official_one.id}[aria-pressed='true']")
      assert has_element?(view, "#car-story-option-#{community.id}[aria-pressed='true']")
      refute has_element?(view, "#car-story-option-#{official_two.id}[aria-pressed='true']")
      assert has_element?(view, "#car-category-hsk-1[aria-pressed='true']")
      assert view |> element("#car-selected-count") |> render() =~ "2 stories selected"

      # Clicking the category again clears that category.
      view |> element("#car-category-hsk-1") |> render_click()
      assert has_element?(view, "#car-continue-button[disabled]")

      # Manual selection works across official and custom stories.
      view |> element("#car-story-option-#{own_story.id}") |> render_click()
      assert has_element?(view, "#car-story-option-#{own_story.id}[aria-pressed='true']")
      assert has_element?(view, "#car-continue-button:not([disabled])")

      view |> element("#car-continue-button") |> render_click()
      assert has_element?(view, "#car-mode-options")
      assert has_element?(view, "#car-options-selected-count", "1 story selected")
    end

    test "options configure shadow pause, sentence repeat, story repeat, and start playback", %{
      conn: conn
    } do
      story =
        story_fixture(%{
          title_en: "Play Me",
          title_zh: "播放我",
          status: "published",
          hsk_level: 1
        })

      {_chapter, [sentence | _]} = add_chapter(story, ["第一句。", "第二句。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story.id}") |> render_click()
      view |> element("#car-continue-button") |> render_click()

      assert has_element?(view, "#car-shadow-toggle[aria-checked='false']")
      refute has_element?(view, "#car-shadow-pause-controls")

      view |> element("#car-shadow-toggle") |> render_click()
      assert has_element?(view, "#car-shadow-toggle[aria-checked='true']")
      assert has_element?(view, "#car-shadow-pause-controls")

      view |> element("#car-shadow-pause-option-5") |> render_click()
      assert has_element?(view, "#car-shadow-pause-option-5[aria-pressed='true']")
      assert view |> element("#car-shadow-pause-label") |> render() =~ "5s"

      view |> element("#car-shadow-pause-option-custom") |> render_click()
      assert has_element?(view, "#car-shadow-pause-seconds")
      refute has_element?(view, "#car-shadow-pause-option-5[aria-pressed='true']")

      view
      |> element("#car-shadow-pause-seconds")
      |> render_change(%{"value" => "7.5"})

      assert view |> element("#car-shadow-pause-label") |> render() =~ "7.5s"

      view |> element("#car-repeat-sentence-toggle") |> render_click()
      assert has_element?(view, "#car-repeat-sentence-toggle[aria-checked='true']")

      view |> element("#car-repeat-story-toggle") |> render_click()
      assert has_element?(view, "#car-repeat-story-toggle[aria-checked='true']")
      assert has_element?(view, "#car-repeat-story-controls")

      view
      |> element("#car-repeat-story-count")
      |> render_change(%{"value" => "3"})

      assert has_element?(view, "#car-repeat-story-count[value='3']")

      view |> element("#car-start-button") |> render_click()

      assert has_element?(view, "#car-player")
      assert has_element?(view, "#car-control-bar")
      assert has_element?(view, "#car-play-button")
      assert has_element?(view, "#car-prev-sentence-button")
      assert has_element?(view, "#car-next-sentence-button")
      assert has_element?(view, "#car-prev-story-button")
      assert has_element?(view, "#car-next-story-button")

      assert has_element?(
               view,
               "#car-player[data-shadow-enabled='true'][data-shadow-pause-seconds='7.5'][data-repeat-sentence='true'][data-playing='true']"
             )

      assert view |> element("#car-current-zh-text") |> render() =~ sentence.zh_text
      assert view |> element("#car-current-story-title") |> render() =~ "Play Me"
    end

    test "auto-advances chapters, repeats stories, then moves to the next story", %{conn: conn} do
      story_one =
        story_fixture(%{
          title_en: "Story One",
          status: "published",
          hsk_level: 1
        })

      {chapter_one_a, _} = add_chapter(story_one, ["一甲。"])
      {chapter_one_b, _} = add_chapter(story_one, ["一乙。"])

      story_two =
        story_fixture(%{
          title_en: "Story Two",
          status: "published",
          hsk_level: 1
        })

      {chapter_two, _} = add_chapter(story_two, ["二甲。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story_one.id}") |> render_click()
      view |> element("#car-story-option-#{story_two.id}") |> render_click()
      view |> element("#car-continue-button") |> render_click()
      view |> element("#car-repeat-story-toggle") |> render_click()

      view
      |> element("#car-repeat-story-count")
      |> render_change(%{"value" => "2"})

      view |> element("#car-start-button") |> render_click()

      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_one_a.id}']")
      assert view |> element("#car-story-progress") |> render() =~ "1/2"
      assert view |> element("#car-story-play-progress") |> render() =~ "1/2"
      assert view |> element("#car-chapter-progress") |> render() =~ "1/2"

      # First chapter ends, advances to chapter two of the same story.
      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_one_a.id)})
      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_one_b.id}']")
      assert view |> element("#car-chapter-progress") |> render() =~ "2/2"
      assert view |> element("#car-story-play-progress") |> render() =~ "1/2"

      # Story end repeats the same story from chapter one.
      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_one_b.id)})
      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_one_a.id}']")
      assert view |> element("#car-story-progress") |> render() =~ "1/2"
      assert view |> element("#car-story-play-progress") |> render() =~ "2/2"

      # Second full play finishes and moves to story two.
      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_one_a.id)})
      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_one_b.id)})

      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_two.id}']")
      assert view |> element("#car-story-progress") |> render() =~ "2/2"
      assert view |> element("#car-story-play-progress") |> render() =~ "1/2"
      assert view |> element("#car-current-story-title") |> render() =~ "Story Two"

      # Stale chapter-ended events are ignored.
      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_one_a.id)})
      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_two.id}']")

      # Story two repeats twice, then the queue finishes.
      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_two.id)})
      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_two.id}']")
      assert view |> element("#car-story-play-progress") |> render() =~ "2/2"

      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_two.id)})
      assert has_element?(view, "#car-finished")
      refute has_element?(view, "#car-player")
    end

    test "control bar navigates sentences, stories, and toggles play/pause", %{conn: conn} do
      story_one =
        story_fixture(%{
          title_en: "Controls One",
          status: "published",
          hsk_level: 1
        })

      {chapter_one_a, [first_sentence, second_sentence]} =
        add_chapter(story_one, ["一一。", "一二。"])

      {chapter_one_b, _} = add_chapter(story_one, ["一三。"])

      story_two =
        story_fixture(%{
          title_en: "Controls Two",
          status: "published",
          hsk_level: 1
        })

      {chapter_two, _} = add_chapter(story_two, ["二一。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story_one.id}") |> render_click()
      view |> element("#car-story-option-#{story_two.id}") |> render_click()
      view |> element("#car-continue-button") |> render_click()
      view |> element("#car-start-button") |> render_click()

      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_one_a.id}']")
      assert view |> element("#car-current-zh-text") |> render() =~ first_sentence.zh_text
      assert has_element?(view, "#car-prev-sentence-button[disabled]")

      # Hook sentence-change event updates the highlighted sentence.
      render_hook(view, "car_sentence_changed", %{
        "chapter_id" => to_string(chapter_one_a.id),
        "sentence_id" => to_string(second_sentence.id)
      })

      assert view |> element("#car-sentence-progress") |> render() =~ "2/2"
      assert view |> element("#car-current-zh-text") |> render() =~ second_sentence.zh_text

      view |> element("#car-prev-sentence-button") |> render_click()
      assert view |> element("#car-sentence-progress") |> render() =~ "1/2"
      assert view |> element("#car-current-zh-text") |> render() =~ first_sentence.zh_text

      # Next sentence crosses into the next chapter.
      view |> element("#car-next-sentence-button") |> render_click()
      assert view |> element("#car-sentence-progress") |> render() =~ "2/2"

      view |> element("#car-next-sentence-button") |> render_click()
      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_one_b.id}']")
      assert view |> element("#car-chapter-progress") |> render() =~ "2/2"

      # Previous sentence crosses back to the previous chapter's last sentence.
      view |> element("#car-prev-sentence-button") |> render_click()
      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_one_a.id}']")
      assert view |> element("#car-sentence-progress") |> render() =~ "2/2"

      # Next/previous story controls jump between selected stories.
      view |> element("#car-next-story-button") |> render_click()
      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_two.id}']")
      assert view |> element("#car-story-progress") |> render() =~ "2/2"

      view |> element("#car-prev-story-button") |> render_click()
      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_one_a.id}']")
      assert view |> element("#car-story-progress") |> render() =~ "1/2"

      # Pause/resume control toggles playing state.
      assert has_element?(view, "#car-player[data-playing='true']")
      view |> element("#car-play-button") |> render_click()
      assert has_element?(view, "#car-player[data-playing='false']")
      view |> element("#car-play-button") |> render_click()
      assert has_element?(view, "#car-player[data-playing='true']")
    end
  end
end
