defmodule LanguageAppWeb.CarModeLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  defp preload_urls(view) do
    view
    |> element("#car-preload-targets")
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("[data-car-preload-audio-url]")
    |> LazyHTML.attribute("data-car-preload-audio-url")
  end

  defp add_chapter(story, texts, attrs \\ %{}, sentence_attrs \\ %{}) do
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
        sentence_fixture(
          chapter,
          Map.merge(
            %{
              zh_text: zh_text,
              pinyin: "pinyin #{index}",
              en_text: "Sentence #{index + 1}",
              audio_start_ms: index * 2000,
              audio_end_ms: (index + 1) * 2000
            },
            Map.new(sentence_attrs)
          )
        )
      end)

    {chapter, sentences}
  end

  test "audio hook recognizes language-scoped car-mode paths" do
    source = File.read!("lib/language_app_web/live/car_mode_live.ex")

    assert source =~
             ~s(["/car-mode", "/zh/car-mode", "/ru/car-mode", "/es/car-mode", "/fr/car-mode"])
  end

  test "scoped car-mode patches preserve /zh, /ru, /es, and /fr prefixes and reload" do
    for {prefix, language_code} <- [{"/zh", "zh"}, {"/ru", "ru"}, {"/es", "es"}, {"/fr", "fr"}] do
      story =
        story_fixture(%{
          language_code: language_code,
          title_en: "Scoped Path Story",
          title_zh: "路径故事",
          status: "published",
          hsk_level: 1
        })

      add_chapter(story, ["第一句。"])

      {:ok, view, _html} = live(build_conn(), "#{prefix}/car-mode")
      view |> element("#car-story-option-#{story.id}") |> render_click()
      selection_path = assert_patch(view)
      assert String.starts_with?(selection_path, "#{prefix}/car-mode?")

      view |> element("#car-continue-button") |> render_click()
      options_path = assert_patch(view)
      assert String.starts_with?(options_path, "#{prefix}/car-mode?")

      {:ok, restored, _html} = live(build_conn(), options_path)
      assert has_element?(restored, "#car-mode-options")

      assert {:error, {:live_redirect, %{to: canonical_path}}} =
               live(build_conn(), "#{prefix}/car-mode?stories[]=#{story.id}&step=select")

      assert String.starts_with?(canonical_path, "#{prefix}/car-mode?")
    end
  end

  describe "car mode (/car-mode)" do
    test "French car mode lists CEFR categories and French stories only", %{conn: conn} do
      french =
        story_fixture(%{
          language_code: "fr",
          title_en: "French Drive",
          title_zh: "Histoire française",
          status: "published",
          source: "seed",
          hsk_level: 1
        })

      add_chapter(french, ["Bonjour tout le monde."])

      spanish =
        story_fixture(%{
          language_code: "es",
          title_en: "Spanish Drive",
          title_zh: "Historia española",
          status: "published",
          source: "seed",
          hsk_level: 1
        })

      add_chapter(spanish, ["Hola a todos."])

      {:ok, view, _html} = live(conn, "/fr/car-mode")

      assert has_element?(view, "#car-mode-home-link[href='/fr']")
      assert has_element?(view, "#car-story-option-#{french.id}")
      refute has_element?(view, "#car-story-option-#{spanish.id}")
      assert view |> element("#car-category-hsk-1") |> render() =~ "A1"
      refute view |> element("#car-category-hsk-1") |> render() =~ "HSK"
      refute has_element?(view, "#car-category-hsk-7")
    end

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

    test "paginates and searches stories from the selection toolbar", %{conn: conn} do
      stories =
        for index <- 1..8 do
          story =
            story_fixture(%{
              title_en: "Story #{index}",
              title_zh: "故事#{index}",
              status: "published",
              hsk_level: 1
            })

          add_chapter(story, ["第#{index}句。"])
          story
        end

      unique_story = Enum.at(stories, 7)

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      assert has_element?(view, "#car-story-page-label", "Page 1 of 2")
      assert has_element?(view, "#car-continue-button[disabled]")
      assert has_element?(view, "#car-story-prev-page[disabled]")
      refute has_element?(view, "#car-story-next-page[disabled]")

      view |> element("#car-story-next-page") |> render_click()
      assert has_element?(view, "#car-story-page-label", "Page 2 of 2")
      assert has_element?(view, "#car-story-prev-page:not([disabled])")
      assert has_element?(view, "#car-story-next-page[disabled]")

      view |> element("#car-story-search-form") |> render_change(%{"search" => "Story 8"})
      assert has_element?(view, "#car-story-page-label", "Page 1 of 1")
      assert has_element?(view, "#car-story-option-#{unique_story.id}")
      refute has_element?(view, "#car-story-option-#{Enum.at(stories, 0).id}")

      view |> element("#car-story-option-#{unique_story.id}") |> render_click()
      assert has_element?(view, "#car-continue-button:not([disabled])")
      assert view |> element("#car-selected-count") |> render() =~ "1 story selected"

      view |> element("#car-story-search-form") |> render_change(%{"search" => "zzz-no-match"})
      assert has_element?(view, "#car-stories-search-empty")

      view |> element("#car-clear-story-search") |> render_click()
      assert has_element?(view, "#car-story-page-label", "Page 1 of 2")
    end

    test "persists selection, options, playback screen, and position in the URL", %{conn: conn} do
      story =
        story_fixture(%{
          title_en: "Reload Story",
          title_zh: "重载故事",
          status: "published",
          hsk_level: 1
        })

      {chapter, [_first_sentence, second_sentence]} =
        add_chapter(story, ["第一句。", "第二句。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story.id}") |> render_click()
      select_path = assert_patch(view)

      {:ok, restored_select, _html} = live(conn, select_path)

      assert has_element?(
               restored_select,
               "#car-story-option-#{story.id}[aria-pressed='true']"
             )

      view |> element("#car-continue-button") |> render_click()
      assert_patch(view)
      view |> element("#car-english-mode-toggle") |> render_click()
      assert_patch(view)
      view |> element("#car-english-mode-pause-option-5") |> render_click()
      options_path = assert_patch(view)

      {:ok, restored_options, _html} = live(conn, options_path)

      assert has_element?(restored_options, "#car-mode-options")
      assert has_element?(restored_options, "#car-english-mode-toggle[aria-checked='true']")

      assert has_element?(
               restored_options,
               "#car-english-mode-pause-option-5[aria-pressed='true']"
             )

      view |> element("#car-start-button") |> render_click()
      play_path = assert_patch(view)
      assert play_path =~ "step=play"
      assert play_path =~ "stories=#{story.id}"
      assert play_path =~ "shadow=1"
      assert play_path =~ "pause=5"

      render_hook(view, "car_sentence_changed", %{
        "chapter_id" => to_string(chapter.id),
        "sentence_id" => to_string(second_sentence.id),
        "time_ms" => "2400"
      })

      sentence_path = assert_patch(view)
      assert sentence_path =~ "sentence=1"
      assert sentence_path =~ "t=2400"

      render_hook(view, "car_playback_position", %{
        "chapter_id" => to_string(chapter.id),
        "seek_request" => "1",
        "time_ms" => "2600"
      })

      position_path = assert_patch(view)
      assert position_path =~ "t=2600"

      {:ok, restored_play, _html} = live(conn, position_path)

      assert has_element?(
               restored_play,
               "#car-player[data-chapter-id='#{chapter.id}'][data-shadow-enabled='true'][data-english-mode='true'][data-shadow-pause-seconds='5.0'][data-english-mode-pause-seconds='5.0'][data-seek-ms='2600']"
             )

      assert restored_play |> element("#car-sentence-progress") |> render() =~ "2/2"

      assert restored_play |> element("#car-current-zh-text") |> render() =~
               second_sentence.zh_text
    end

    test "ignores structured query params and preserves precise speed and pause values", %{
      conn: conn
    } do
      story =
        story_fixture(%{
          title_en: "Precise Story",
          title_zh: "精确故事",
          status: "published",
          hsk_level: 1
        })

      add_chapter(story, ["第一句。"])

      {:error, {:live_redirect, %{to: normalized_path}}} =
        live(conn, "/car-mode?stories[]=1&step=select")

      refute normalized_path =~ "stories%5B%5D"
      {:ok, view, _html} = live(conn, normalized_path)
      assert has_element?(view, "#car-mode-title")
      refute has_element?(view, "#car-story-option-#{story.id}[aria-pressed='true']")

      {:error, {:live_redirect, %{to: canonical_path}}} =
        live(
          conn,
          "/car-mode?step=play&stories=#{story.id}&shadow=1&custom=1&pause=1.005&speed=0.251"
        )

      assert canonical_path =~ "speed=0.251"
      assert canonical_path =~ "pause=1.005"

      {:ok, restored_view, _html} = live(conn, canonical_path)

      assert has_element?(
               restored_view,
               "#car-player[data-speed='0.251'][data-shadow-pause-seconds='1.005']"
             )
    end

    test "restores the active story by ID when the playlist shrinks", %{conn: conn} do
      story_a = story_fixture(%{title_en: "Story A", status: "published", hsk_level: 1})
      story_b = story_fixture(%{title_en: "Story B", status: "published", hsk_level: 1})
      story_c = story_fixture(%{title_en: "Story C", status: "published", hsk_level: 1})

      {chapter_a, _} = add_chapter(story_a, ["甲。"])
      {chapter_b, _} = add_chapter(story_b, ["乙。"])
      {chapter_c, _} = add_chapter(story_c, ["丙。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story_a.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-story-option-#{story_b.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-story-option-#{story_c.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-continue-button") |> render_click()
      assert_patch(view)
      view |> element("#car-start-button") |> render_click()
      assert_patch(view)

      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_a.id}']")

      view |> element("#car-next-story-button") |> render_click()
      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_b.id}']")
      saved_path = assert_patch(view)
      assert saved_path =~ "story_id=#{story_b.id}"

      {:ok, _story_a} =
        LanguageApp.Library.system_update_story(story_a, %{status: "draft", published_at: nil})

      {:error, {:live_redirect, %{to: restored_path}}} = live(conn, saved_path)
      {:ok, restored_view, _html} = live(conn, restored_path)

      assert has_element?(restored_view, "#car-player[data-chapter-id='#{chapter_b.id}']")
      assert restored_view |> element("#car-current-story-title") |> render() =~ "Story B"
      assert restored_view |> element("#car-story-progress") |> render() =~ "1/2"
      refute has_element?(restored_view, "#car-player[data-chapter-id='#{chapter_c.id}']")
    end

    test "invalid story_id falls back without applying stale playback position", %{conn: conn} do
      story = story_fixture(%{title_en: "Fallback Story", status: "published", hsk_level: 1})
      {first_chapter, _} = add_chapter(story, ["第一句。", "第二句。"])
      {second_chapter, _} = add_chapter(story, ["第三句。", "第四句。"])

      url =
        "/car-mode?step=play&stories=#{story.id}&story=1&story_id=999999&chapter=1&sentence=1&t=1500&playing=1"

      {:error, {:live_redirect, %{to: canonical_path}}} = live(conn, url)
      {:ok, view, _html} = live(conn, canonical_path)

      assert has_element?(
               view,
               "#car-player[data-chapter-id='#{first_chapter.id}'][data-seek-ms='0'][data-playing='false']"
             )

      refute has_element?(view, "#car-player[data-chapter-id='#{second_chapter.id}']")
      assert view |> element("#car-sentence-progress") |> render() =~ "1/2"
    end

    test "reconciles matching fresh checkpoints and rejects invalid ones", %{conn: conn} do
      story = story_fixture(%{title_en: "Checkpoint Story", status: "published", hsk_level: 1})

      {chapter, [_first_sentence, second_sentence]} =
        add_chapter(story, ["第一句。", "第二句。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-continue-button") |> render_click()
      assert_patch(view)
      view |> element("#car-start-button") |> render_click()
      assert_patch(view)

      assert has_element?(view, "#car-player[data-seek-request='1'][data-seek-ms='0']")

      now = System.system_time(:millisecond)

      render_hook(view, "car_reconcile_checkpoint", %{
        "chapter_id" => to_string(chapter.id),
        "story_id" => to_string(story.id),
        "sentence_id" => to_string(second_sentence.id),
        "time_ms" => "2500",
        "playing" => "0",
        "saved_at" => now
      })

      reconcile_path = assert_patch(view)
      assert reconcile_path =~ "t=2500"
      assert reconcile_path =~ "playing=0"

      assert has_element?(
               view,
               "#car-player[data-seek-ms='2500'][data-playing='false'][data-seek-request='2']"
             )

      assert view |> element("#car-sentence-progress") |> render() =~ "2/2"

      # Older checkpoint cannot overwrite a newer accepted one.
      render_hook(view, "car_reconcile_checkpoint", %{
        "chapter_id" => to_string(chapter.id),
        "story_id" => to_string(story.id),
        "time_ms" => "3000",
        "playing" => "1",
        "saved_at" => now - 1000
      })

      assert has_element?(view, "#car-player[data-seek-ms='2500'][data-playing='false']")

      # Wrong chapter, wrong story, malformed, out-of-range, and stale timestamps are rejected.
      invalid_payloads = [
        %{
          "chapter_id" => to_string(chapter.id + 999),
          "story_id" => to_string(story.id),
          "time_ms" => "3000",
          "playing" => "1",
          "saved_at" => now + 10
        },
        %{
          "chapter_id" => to_string(chapter.id),
          "story_id" => to_string(story.id + 999),
          "time_ms" => "3000",
          "playing" => "1",
          "saved_at" => now + 20
        },
        %{
          "chapter_id" => to_string(chapter.id),
          "story_id" => to_string(story.id),
          "time_ms" => "not-a-number",
          "playing" => "1",
          "saved_at" => now + 30
        },
        %{
          "chapter_id" => to_string(chapter.id),
          "story_id" => to_string(story.id),
          "time_ms" => "999999",
          "playing" => "1",
          "saved_at" => now + 40
        },
        %{
          "chapter_id" => to_string(chapter.id),
          "story_id" => to_string(story.id),
          "time_ms" => "3000",
          "playing" => "1",
          "saved_at" => now - 25 * 60 * 60 * 1000
        }
      ]

      Enum.each(invalid_payloads, fn payload ->
        render_hook(view, "car_reconcile_checkpoint", payload)
      end)

      assert has_element?(view, "#car-player[data-seek-ms='2500'][data-playing='false']")

      # A newer matching checkpoint is accepted and moves playback forward.
      render_hook(view, "car_reconcile_checkpoint", %{
        "chapter_id" => to_string(chapter.id),
        "story_id" => to_string(story.id),
        "time_ms" => "3000",
        "playing" => "1",
        "saved_at" => now + 50
      })

      assert has_element?(
               view,
               "#car-player[data-seek-ms='3000'][data-playing='true'][data-seek-request='3']"
             )
    end

    test "position samples are only accepted for the applied seek request", %{conn: conn} do
      story = story_fixture(%{title_en: "Seek Tag Story", status: "published", hsk_level: 1})
      {chapter, _sentences} = add_chapter(story, ["第一句。", "第二句。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-continue-button") |> render_click()
      assert_patch(view)
      view |> element("#car-start-button") |> render_click()
      assert_patch(view)

      assert has_element?(view, "#car-player[data-seek-request='1'][data-seek-ms='0']")

      # Stale lower and future higher seek requests are ignored.
      render_hook(view, "car_playback_position", %{
        "chapter_id" => to_string(chapter.id),
        "seek_request" => "0",
        "time_ms" => "900"
      })

      assert has_element?(view, "#car-player[data-seek-ms='0']")

      render_hook(view, "car_playback_position", %{
        "chapter_id" => to_string(chapter.id),
        "seek_request" => "2",
        "time_ms" => "1000"
      })

      assert has_element?(view, "#car-player[data-seek-ms='0']")

      # Missing seek_request is rejected as well.
      render_hook(view, "car_playback_position", %{
        "chapter_id" => to_string(chapter.id),
        "time_ms" => "1100"
      })

      assert has_element?(view, "#car-player[data-seek-ms='0']")

      # Media seeks without a matching chapter identity are ignored.
      render_hook(view, "car_seek_to_ms", %{"time_ms" => "1800"})
      assert has_element?(view, "#car-player[data-seek-request='1'][data-seek-ms='0']")

      render_hook(view, "car_seek_to_ms", %{
        "chapter_id" => to_string(chapter.id + 999),
        "time_ms" => "1800"
      })

      assert has_element?(view, "#car-player[data-seek-request='1'][data-seek-ms='0']")

      render_hook(view, "car_seek_to_ms", %{
        "chapter_id" => to_string(chapter.id),
        "time_ms" => "1500"
      })

      assert_patch(view)
      assert has_element?(view, "#car-player[data-seek-request='2'][data-seek-ms='1500']")

      render_hook(view, "car_playback_position", %{
        "chapter_id" => to_string(chapter.id),
        "seek_request" => "1",
        "time_ms" => "1800"
      })

      assert has_element?(view, "#car-player[data-seek-ms='1500']")

      render_hook(view, "car_playback_position", %{
        "chapter_id" => to_string(chapter.id),
        "seek_request" => "2",
        "time_ms" => "2200"
      })

      position_path = assert_patch(view)
      assert position_path =~ "t=2200"
      assert has_element?(view, "#car-player[data-seek-ms='2200']")
    end

    test "media session events control playback idempotently and expose metadata", %{conn: conn} do
      story =
        story_fixture(%{
          title_en: "Media Story",
          title_zh: "媒体故事",
          status: "published",
          hsk_level: 1
        })

      {chapter, _sentences} =
        add_chapter(story, ["第一句。", "第二句。"], %{}, %{
          english_audio_url: "seed/audio/car-en/sentence-1-en.mp3"
        })

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-continue-button") |> render_click()
      assert_patch(view)
      view |> element("#car-start-button") |> render_click()
      assert_patch(view)

      assert has_element?(
               view,
               "#car-player[data-media-title='Media Story'][data-media-album='BornFluent'][data-media-chapter-index='0'][data-media-chapter-count='1']"
             )

      assert has_element?(view, "#car-player[data-media-artist='#{chapter.title_en} · 1/1']")

      assert has_element?(
               view,
               "#car-sentence-data [data-en-audio-url^='/uploads/seed/audio/car-en/sentence-1-en.mp3?']"
             )

      render_hook(view, "car_media_pause", %{})
      pause_path = assert_patch(view)
      assert pause_path =~ "playing=0"
      assert has_element?(view, "#car-player[data-playing='false']")

      # Repeating the same media command is idempotent (no toggle back).
      render_hook(view, "car_media_pause", %{})
      assert has_element?(view, "#car-player[data-playing='false']")

      render_hook(view, "car_media_play", %{})
      play_path = assert_patch(view)
      assert play_path =~ "playing=1"
      assert has_element?(view, "#car-player[data-playing='true']")

      render_hook(view, "car_seek_to_ms", %{
        "chapter_id" => to_string(chapter.id),
        "time_ms" => "1500"
      })

      seek_path = assert_patch(view)
      assert seek_path =~ "t=1500"
      assert has_element?(view, "#car-player[data-seek-ms='1500']")

      render_hook(view, "car_media_pause", %{})
      paused_at_seek_path = assert_patch(view)
      assert paused_at_seek_path =~ "playing=0"
      assert paused_at_seek_path =~ "t=1500"
    end

    test "english audio URL refresh validates chapter and sentence before signing", %{
      conn: conn
    } do
      story = story_fixture(%{title_en: "English Retry Story", status: "published", hsk_level: 1})
      key = "seed/audio/car-en/refresh-en.mp3"

      {chapter, [sentence]} =
        add_chapter(story, ["第一句。"], %{}, %{english_audio_url: key})

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-continue-button") |> render_click()
      assert_patch(view)
      view |> element("#car-start-button") |> render_click()
      assert_patch(view)

      assert has_element?(
               view,
               "#car-sentence-data [data-car-sentence-id='#{sentence.id}'][data-en-audio-key='#{key}'][data-en-audio-url^='/uploads/#{key}?']"
             )

      chapter_map = %{
        id: chapter.id,
        sentences: [%{id: sentence.id, english_audio_key: key}]
      }

      socket = %{assigns: %{step: :play, current_chapter: chapter_map}}

      valid_params = %{
        "chapter_id" => to_string(chapter.id),
        "sentence_id" => to_string(sentence.id),
        "key" => key
      }

      assert {:reply, %{url: fresh_url}, ^socket} =
               LanguageAppWeb.CarModeLive.handle_event(
                 "car_english_audio_url",
                 valid_params,
                 socket
               )

      assert fresh_url =~ "/uploads/#{key}?"

      for invalid_params <- [
            %{valid_params | "chapter_id" => to_string(chapter.id + 999)},
            %{valid_params | "sentence_id" => to_string(sentence.id + 999)},
            %{valid_params | "key" => "seed/audio/car-en/other.mp3"},
            Map.delete(valid_params, "key"),
            Map.delete(valid_params, "chapter_id")
          ] do
        assert {:reply, %{url: nil}, ^socket} =
                 LanguageAppWeb.CarModeLive.handle_event(
                   "car_english_audio_url",
                   invalid_params,
                   socket
                 )
      end

      wrong_step_socket = %{assigns: %{step: :options, current_chapter: chapter_map}}

      assert {:reply, %{url: nil}, ^wrong_step_socket} =
               LanguageAppWeb.CarModeLive.handle_event(
                 "car_english_audio_url",
                 valid_params,
                 wrong_step_socket
               )
    end

    test "options configure English mode pause, sentence repeat, story repeat, and start playback",
         %{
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
      token_fixture(sentence, %{start_ms: 50, end_ms: 900})

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story.id}") |> render_click()
      view |> element("#car-continue-button") |> render_click()

      assert has_element?(view, "#car-english-mode-toggle[aria-checked='false']")
      refute has_element?(view, "#car-english-mode-pause-controls")

      view |> element("#car-english-mode-toggle") |> render_click()
      assert has_element?(view, "#car-english-mode-toggle[aria-checked='true']")
      assert has_element?(view, "#car-english-mode-pause-controls")

      view |> element("#car-english-mode-pause-option-5") |> render_click()
      assert has_element?(view, "#car-english-mode-pause-option-5[aria-pressed='true']")
      assert view |> element("#car-english-mode-pause-label") |> render() =~ "5s"

      # Browser button clicks include an empty "value" param; phx-value-seconds wins.
      render_hook(view, "set_car_shadow_pause", %{
        "value" => "",
        "preset" => "true",
        "seconds" => "8.0"
      })

      assert has_element?(view, "#car-english-mode-pause-option-8[aria-pressed='true']")
      assert view |> element("#car-english-mode-pause-label") |> render() =~ "8s"

      view |> element("#car-english-mode-pause-option-5") |> render_click()
      assert has_element?(view, "#car-english-mode-pause-option-5[aria-pressed='true']")

      view |> element("#car-english-mode-pause-option-custom") |> render_click()
      assert has_element?(view, "#car-english-mode-pause-seconds")
      refute has_element?(view, "#car-english-mode-pause-option-5[aria-pressed='true']")

      view
      |> element("#car-english-mode-pause-form")
      |> render_change(%{"seconds" => "7.5"})

      assert view |> element("#car-english-mode-pause-label") |> render() =~ "7.5s"

      view
      |> element("#car-english-mode-pause-form")
      |> render_change(%{"seconds" => "99"})

      assert view |> element("#car-english-mode-pause-label") |> render() =~ "7.5s"

      # Turning English mode off hides the pause controls; turning it back on keeps the value.
      view |> element("#car-english-mode-toggle") |> render_click()
      assert has_element?(view, "#car-english-mode-toggle[aria-checked='false']")
      refute has_element?(view, "#car-english-mode-pause-controls")

      view |> element("#car-english-mode-toggle") |> render_click()
      assert has_element?(view, "#car-english-mode-toggle[aria-checked='true']")
      assert view |> element("#car-english-mode-pause-label") |> render() =~ "7.5s"

      view |> element("#car-repeat-sentence-toggle") |> render_click()
      assert has_element?(view, "#car-repeat-sentence-toggle[aria-checked='true']")

      view |> element("#car-repeat-story-toggle") |> render_click()
      assert has_element?(view, "#car-repeat-story-toggle[aria-checked='true']")
      assert has_element?(view, "#car-repeat-story-controls")

      view
      |> element("#car-repeat-story-form")
      |> render_change(%{"count" => "3"})

      assert has_element?(view, "#car-repeat-story-count[value='3']")

      view
      |> element("#car-repeat-story-form")
      |> render_change(%{"count" => "0"})

      assert has_element?(view, "#car-repeat-story-count[value='3']")

      view
      |> element("#car-repeat-story-form")
      |> render_change(%{"count" => "51"})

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
               "#car-player[data-shadow-enabled='true'][data-english-mode='true'][data-shadow-pause-seconds='7.5'][data-english-mode-pause-seconds='7.5'][data-repeat-sentence='true'][data-playing='true']"
             )

      assert view |> element("#car-current-zh-text") |> render() =~ sentence.zh_text
      assert view |> element("#car-current-story-title") |> render() =~ "Play Me"

      assert has_element?(
               view,
               "#car-sentence-data [data-car-sentence-id='#{sentence.id}'][data-en-text='Sentence 1'][data-boundary-ms='1020']"
             )
    end

    test "configures Shadow mode and Repeat pause timers and restores them", %{conn: conn} do
      story = story_fixture(%{title_en: "Timer Story", status: "published", hsk_level: 1})
      {_chapter, [sentence]} = add_chapter(story, ["第一句。"])
      token_fixture(sentence, %{start_ms: 50, end_ms: 900})

      {:ok, view, _html} = live(conn, ~p"/car-mode")
      view |> element("#car-story-option-#{story.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-continue-button") |> render_click()
      assert_patch(view)

      refute has_element?(view, "#car-shadow-pause-controls")
      view |> element("#car-shadow-mode-toggle") |> render_click()
      shadow_path = assert_patch(view)
      assert shadow_path =~ "shadow_mode=1"
      assert has_element?(view, "#car-shadow-mode-toggle[aria-checked='true']")
      assert has_element?(view, "#car-shadow-pause-controls")
      assert view |> element("#car-shadow-pause-label") |> render() =~ "3s"

      view |> element("#car-shadow-pause-option-5") |> render_click()
      assert_patch(view)
      assert has_element?(view, "#car-shadow-pause-option-5[aria-pressed='true']")
      assert view |> element("#car-shadow-pause-label") |> render() =~ "5s"

      refute has_element?(view, "#car-repeat-pause-controls")
      view |> element("#car-repeat-sentence-toggle") |> render_click()
      assert_patch(view)
      assert has_element?(view, "#car-repeat-sentence-toggle[aria-checked='true']")
      assert has_element?(view, "#car-repeat-pause-controls")
      assert view |> element("#car-repeat-pause-label") |> render() =~ "3s"

      view |> element("#car-repeat-pause-option-5") |> render_click()
      repeat_path = assert_patch(view)
      assert repeat_path =~ "repeat_pause=5"
      assert has_element?(view, "#car-repeat-pause-option-5[aria-pressed='true']")

      view |> element("#car-repeat-pause-option-custom") |> render_click()
      assert_patch(view)
      assert has_element?(view, "#car-repeat-pause-seconds")

      view
      |> element("#car-repeat-pause-form")
      |> render_change(%{"seconds" => "6.5"})

      custom_path = assert_patch(view)
      assert custom_path =~ "repeat_pause=6.5"
      assert view |> element("#car-repeat-pause-label") |> render() =~ "6.5s"

      render_hook(view, "set_car_repeat_pause", %{"seconds" => "99"})
      assert view |> element("#car-repeat-pause-label") |> render() =~ "6.5s"

      view |> element("#car-start-button") |> render_click()
      play_path = assert_patch(view)
      assert play_path =~ "shadow_mode=1"
      assert play_path =~ "repeat_pause=6.5"

      assert has_element?(
               view,
               "#car-player[data-shadow-mode='true'][data-shadow-pause-seconds='5.0'][data-repeat-sentence='true'][data-repeat-pause-seconds='6.5']"
             )

      {:ok, restored, _html} = live(conn, play_path)

      assert has_element?(
               restored,
               "#car-player[data-shadow-mode='true'][data-shadow-pause-seconds='5.0'][data-repeat-sentence='true'][data-repeat-pause-seconds='6.5']"
             )
    end

    test "pauses at every full stop inside a stored sentence block and keeps it on reload", %{
      conn: conn
    } do
      story = story_fixture(%{title_en: "Full Stop Car", status: "published", hsk_level: 1})
      {_chapter, [sentence]} = add_chapter(story, ["第一句。第二句！"])

      token_fixture(sentence, %{
        position: 0,
        surface: "第一句",
        char_start: 0,
        char_end: 3,
        start_ms: 50,
        end_ms: 400
      })

      token_fixture(sentence, %{
        position: 1,
        surface: "第二句",
        char_start: 4,
        char_end: 7,
        start_ms: 1000,
        end_ms: 1400
      })

      {:ok, view, _html} = live(conn, ~p"/car-mode")
      view |> element("#car-story-option-#{story.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-continue-button") |> render_click()
      assert_patch(view)
      view |> element("#car-english-mode-toggle") |> render_click()
      assert_patch(view)
      view |> element("#car-start-button") |> render_click()
      play_path = assert_patch(view)
      assert play_path =~ "step=play"
      assert play_path =~ "shadow=1"

      assert has_element?(
               view,
               "#car-sentence-data [data-car-sentence-id='#{sentence.id}'][data-boundary-ms='1520'][data-pause-points='520,1520']"
             )

      {:ok, reloaded, _html} = live(conn, play_path)

      assert has_element?(reloaded, "#car-player[data-shadow-enabled='true']")

      assert has_element?(
               reloaded,
               "#car-sentence-data [data-car-sentence-id='#{sentence.id}'][data-boundary-ms='1520'][data-pause-points='520,1520']"
             )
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
      |> element("#car-repeat-story-form")
      |> render_change(%{"count" => "2"})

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

    test "preloads the next chapter and the next story's first audio", %{conn: conn} do
      story_one = story_fixture(%{title_en: "Preload One", status: "published", hsk_level: 1})
      {chapter_one, _} = add_chapter(story_one, ["一甲。"])
      {chapter_two, _} = add_chapter(story_one, ["一乙。"])

      story_two = story_fixture(%{title_en: "Preload Two", status: "published", hsk_level: 1})
      {chapter_three, _} = add_chapter(story_two, ["二甲。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story_one.id}") |> render_click()
      view |> element("#car-story-option-#{story_two.id}") |> render_click()
      view |> element("#car-continue-button") |> render_click()
      view |> element("#car-start-button") |> render_click()

      current_url = LanguageApp.Storage.signed_get_url(chapter_one.audio_url)
      next_chapter_url = LanguageApp.Storage.signed_get_url(chapter_two.audio_url)
      next_story_url = LanguageApp.Storage.signed_get_url(chapter_three.audio_url)

      targets = preload_urls(view)
      assert next_chapter_url in targets
      assert next_story_url in targets
      refute current_url in targets

      # Once on the last chapter, the next story remains the lookahead target.
      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_one.id)})

      targets = preload_urls(view)
      refute next_chapter_url in targets
      assert next_story_url in targets
    end

    test "preloads the first chapter when a story is about to repeat", %{conn: conn} do
      story = story_fixture(%{title_en: "Repeat Preload", status: "published", hsk_level: 1})
      {chapter_one, _} = add_chapter(story, ["一章。"])
      {chapter_two, _} = add_chapter(story, ["二章。"])
      {chapter_three, _} = add_chapter(story, ["三章。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story.id}") |> render_click()
      view |> element("#car-continue-button") |> render_click()
      view |> element("#car-repeat-story-toggle") |> render_click()

      view
      |> element("#car-repeat-story-form")
      |> render_change(%{"count" => "2"})

      view |> element("#car-start-button") |> render_click()

      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_one.id)})
      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_two.id)})

      assert has_element?(view, "#car-player[data-chapter-id='#{chapter_three.id}']")

      first_chapter_url = LanguageApp.Storage.signed_get_url(chapter_one.audio_url)
      targets = preload_urls(view)
      assert first_chapter_url in targets
      refute LanguageApp.Storage.signed_get_url(chapter_three.audio_url) in targets
    end

    test "chapter-ended advance keeps English mode and repeat settings across chapters", %{
      conn: conn
    } do
      story = story_fixture(%{title_en: "Shadow Chapters", status: "published", hsk_level: 1})
      {chapter_one, _} = add_chapter(story, ["一甲。"])
      {chapter_two, _} = add_chapter(story, ["一乙。"])

      {:ok, view, _html} = live(conn, ~p"/car-mode")

      view |> element("#car-story-option-#{story.id}") |> render_click()
      assert_patch(view)
      view |> element("#car-continue-button") |> render_click()
      assert_patch(view)
      view |> element("#car-english-mode-toggle") |> render_click()
      assert_patch(view)
      view |> element("#car-repeat-sentence-toggle") |> render_click()
      assert_patch(view)
      view |> element("#car-start-button") |> render_click()
      assert_patch(view)

      assert has_element?(
               view,
               "#car-player[data-chapter-id='#{chapter_one.id}'][data-shadow-enabled='true'][data-english-mode='true'][data-repeat-sentence='true']"
             )

      render_hook(view, "car_chapter_ended", %{"chapter_id" => to_string(chapter_one.id)})
      assert_patch(view)

      assert has_element?(
               view,
               "#car-player[data-chapter-id='#{chapter_two.id}'][data-shadow-enabled='true'][data-english-mode='true'][data-repeat-sentence='true'][data-seek-ms='0']"
             )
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

      assert has_element?(
               view,
               "#car-player[data-chapter-id='#{chapter_one_a.id}'][data-english-mode='false']"
             )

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

    test "accepts english parameter alias and ignores invalid option values", %{conn: conn} do
      story = story_fixture(%{title_en: "Alias Story", status: "published", hsk_level: 1})
      add_chapter(story, ["第一句。"])

      url =
        "/car-mode?step=play&stories=#{story.id}&english=1&pause=6.5&repeat_sentence=1&repeat_story=1&repeat_count=3"

      {:error, {:live_redirect, %{to: canonical_path}}} = live(conn, url)
      assert canonical_path =~ "shadow=1"
      assert canonical_path =~ "pause=6.5"
      assert canonical_path =~ "repeat_sentence=1"
      assert canonical_path =~ "repeat_story=1"
      assert canonical_path =~ "repeat_count=3"

      {:ok, view, _html} = live(conn, canonical_path)

      assert has_element?(
               view,
               "#car-player[data-english-mode='true'][data-english-mode-pause-seconds='6.5'][data-repeat-sentence='true']"
             )

      assert view |> element("#car-story-play-progress") |> render() =~ "1/3"

      # Unknown aliases fall back to the legacy shadow param; invalid values keep defaults.
      invalid_url =
        "/car-mode?step=play&stories=#{story.id}&english=maybe&shadow=1&pause=99&repeat_count=0"

      {:error, {:live_redirect, %{to: fallback_path}}} = live(conn, invalid_url)
      # Invalid `english` falls back to the legacy shadow param.
      assert fallback_path =~ "shadow=1"
      refute fallback_path =~ "pause=99"
      refute fallback_path =~ "repeat_count=0"

      {:ok, fallback_view, _html} = live(conn, fallback_path)
      assert has_element?(fallback_view, "#car-player[data-english-mode='true']")

      off_url = "/car-mode?step=play&stories=#{story.id}&english=0"

      {:error, {:live_redirect, %{to: off_path}}} = live(conn, off_url)
      assert off_path =~ "shadow=0"

      {:ok, off_view, _html} = live(conn, off_path)
      assert has_element?(off_view, "#car-player[data-english-mode='false']")
    end
  end
end
