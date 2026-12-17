defmodule LanguageAppWeb.ReaderLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Library, Repo, Settings, Vocabulary}
  alias LanguageApp.Settings.UserSettings

  defp published_story(attrs \\ %{}) do
    story_fixture(
      Map.merge(
        %{
          status: "published",
          hsk_level: 1,
          title_zh: "我也会做饭",
          title_en: "I Can Cook Too"
        },
        Map.new(attrs)
      )
    )
  end

  defp basic_story do
    story = published_story()
    chapter = chapter_fixture(story, %{title_zh: "第一章", title_en: "Breakfast"})

    entry1 =
      dictionary_entry_fixture(%{
        simplified: "你好",
        pinyin: "nǐ hǎo",
        definitions: ["hello", "hi"],
        hsk_level: 1
      })

    entry2 =
      dictionary_entry_fixture(%{
        simplified: "世界",
        pinyin: "shì jiè",
        definitions: ["world"],
        hsk_level: 2
      })

    sentence =
      sentence_fixture(chapter, %{
        zh_text: "你好，世界！",
        pinyin: "nǐ hǎo, shì jiè!",
        en_text: "Hello, world!",
        audio_url: "audio/hello.mp3",
        audio_start_ms: 0,
        audio_end_ms: 2000
      })

    token1 =
      token_fixture(sentence, %{
        position: 0,
        surface: "你好",
        pinyin: "nǐ hǎo",
        dictionary_entry_id: entry1.id,
        hsk_level: 1,
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 400
      })

    token2 =
      token_fixture(sentence, %{
        position: 1,
        surface: "世界",
        pinyin: "shì jiè",
        dictionary_entry_id: entry2.id,
        hsk_level: 2,
        char_start: 3,
        char_end: 5,
        start_ms: 400,
        end_ms: 1200
      })

    %{
      story: story,
      chapter: chapter,
      sentence: sentence,
      entry1: entry1,
      entry2: entry2,
      token1: token1,
      token2: token2
    }
  end

  describe "mounting and access" do
    test "redirects missing stories to the library with a flash", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/", flash: flash}}} = live(conn, ~p"/stories/999999")
      assert flash["error"] =~ "Story not found"
    end

    test "redirects draft stories to the library with a flash", %{conn: conn} do
      draft = story_fixture(%{status: "draft", title_zh: "草稿"})

      assert {:error, {:redirect, %{to: "/", flash: flash}}} =
               live(conn, ~p"/stories/#{draft.id}")

      assert flash["error"] =~ "Story not found"
    end

    test "renders a published story with chapters, tokens, gaps, and plain fallback", %{
      conn: conn
    } do
      %{story: story, chapter: chapter, sentence: sentence, token1: token1, token2: token2} =
        basic_story()

      _chapter_two = chapter_fixture(story, %{title_zh: "第二章", title_en: "Dinner"})

      plain_sentence =
        sentence_fixture(chapter, %{
          zh_text: "没有词。",
          pinyin: "méi yǒu cí.",
          en_text: "No tokens.",
          audio_url: nil
        })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-page")
      assert has_element?(view, "#reader-top-bar")
      assert has_element?(view, "#reader-back-link[href='/']")
      assert view |> element("#reader-story-title") |> render() =~ "我也会做饭"
      assert view |> element("#reader-story-title-en") |> render() =~ "I Can Cook Too"
      assert view |> element("#reader-progress-label") |> render() =~ "1/2"
      assert has_element?(view, "#reader-settings-button")

      # Chapter tabs and position
      assert has_element?(view, "#chapter-tabs")
      assert has_element?(view, "#chapter-tab-#{chapter.id}[aria-selected='true']")
      assert view |> element("#reader-chapter-position") |> render() =~ "Chapter 1 / 2"

      # Tokenized sentence with grapheme-offset gaps preserved
      sentence_html = view |> element("#sentence-#{sentence.id}") |> render()
      assert sentence_html =~ "你好"
      assert sentence_html =~ "世界"
      assert sentence_html =~ "，"
      assert sentence_html =~ "！"
      {first_pos, _} = :binary.match(sentence_html, "你好")
      {second_pos, _} = :binary.match(sentence_html, "世界")
      assert first_pos < second_pos

      assert has_element?(
               view,
               "#token-#{token1.id}[data-token-id='#{token1.id}'][data-start-ms='0'][data-end-ms='400'][data-tone='3']"
             )

      assert has_element?(
               view,
               "#token-#{token2.id}[data-token-id='#{token2.id}'][data-start-ms='400'][data-end-ms='1200'][data-tone='4']"
             )

      # Fallback sentence without tokens renders plain zh_text
      plain_html = view |> element("#sentence-#{plain_sentence.id}") |> render()
      assert plain_html =~ "没有词。"
      refute has_element?(view, "#sentence-#{plain_sentence.id} [data-token-id]")
    end

    test "renders empty states for stories without chapters or sentences", %{conn: conn} do
      empty_story = published_story(%{title_zh: "空故事"})

      {:ok, empty_view, _html} = live(conn, ~p"/stories/#{empty_story.id}")
      assert has_element?(empty_view, "#reader-empty-story")
      refute has_element?(empty_view, "#audio-player")

      story = published_story(%{title_zh: "空章节"})
      _chapter = chapter_fixture(story)

      {:ok, chapter_view, _html} = live(conn, ~p"/stories/#{story.id}")
      assert has_element?(chapter_view, "#reader-empty-chapter-body")
      refute has_element?(chapter_view, "#audio-player")
    end
  end

  describe "display settings" do
    test "toggles pinyin, English, tone colors, font size, and theme and persists for signed-in users",
         %{conn: conn} do
      user = user_fixture()

      %{story: story, sentence: sentence, entry2: entry2, token1: token1, token2: token2} =
        basic_story()

      # Mark "世界" known so smart pinyin hides it.
      {:ok, _} = Vocabulary.mark_word(user.id, entry2.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#reader-page[data-pinyin-mode='smart'][data-show-english='false'][data-tone-colors='true'][data-theme='dark'][data-font-size='medium']"
             )

      # Smart pinyin: unknown word shows pinyin, known word hides it.
      assert view |> element("#token-#{token1.id}-pinyin") |> render() =~ "nǐ hǎo"
      assert has_element?(view, "#token-#{token1.id}-pinyin[aria-hidden='false']")
      refute view |> element("#token-#{token2.id}-pinyin") |> render() =~ "shì jiè"
      assert has_element?(view, "#token-#{token2.id}-pinyin[aria-hidden='true']")

      # Tone colors on: tone 3 (amber) token uses its tone class.
      assert view |> element("#token-#{token1.id}") |> render() =~ "text-amber-600"

      # English hidden by default.
      refute has_element?(view, "#sentence-#{sentence.id}-en")

      # Open settings sheet.
      view |> element("#reader-settings-button") |> render_click()
      assert has_element?(view, "#reader-settings-sheet")
      assert has_element?(view, "#reader-settings-close")

      # Full pinyin shows pinyin for the known word too.
      view |> element("#pinyin-mode-full") |> render_click()
      assert has_element?(view, "#reader-page[data-pinyin-mode='full']")
      assert view |> element("#token-#{token2.id}-pinyin") |> render() =~ "shì jiè"
      assert Settings.get_user_settings(user.id).pinyin_mode == "full"

      # Off hides all pinyin without removing the pinyin slot.
      view |> element("#pinyin-mode-off") |> render_click()
      assert has_element?(view, "#reader-page[data-pinyin-mode='off']")
      refute view |> element("#token-#{token1.id}-pinyin") |> render() =~ "nǐ hǎo"
      assert has_element?(view, "#token-#{token1.id}-pinyin[aria-hidden='true']")
      assert Settings.get_user_settings(user.id).pinyin_mode == "off"

      # Show English toggles translation below sentences.
      view |> element("#show-english-toggle") |> render_click()
      assert has_element?(view, "#reader-page[data-show-english='true']")
      assert view |> element("#sentence-#{sentence.id}-en") |> render() =~ "Hello, world!"
      assert Settings.get_user_settings(user.id).show_english == true

      # Tone colors toggle removes tone classes.
      view |> element("#tone-colors-toggle") |> render_click()
      assert has_element?(view, "#reader-page[data-tone-colors='false']")
      refute view |> element("#token-#{token1.id}") |> render() =~ "text-amber-600"
      assert Settings.get_user_settings(user.id).tone_colors == false

      # Font size updates live and persists.
      view |> element("#font-size-large") |> render_click()
      assert has_element?(view, "#reader-page[data-font-size='large']")
      assert view |> element("#sentence-#{sentence.id}") |> render() =~ "text-3xl"
      assert Settings.get_user_settings(user.id).font_size == "large"

      # Theme update pushes set-theme to the layout hook and persists.
      view |> element("#theme-warm") |> render_click()
      assert has_element?(view, "#reader-page[data-theme='warm']")
      assert_push_event(view, "set-theme", %{theme: "warm"})
      assert Settings.get_user_settings(user.id).theme == "warm"

      view |> element("#reader-settings-close") |> render_click()
      refute has_element?(view, "#reader-settings-sheet")
    end

    test "guests get live session-only settings and a sign-in note", %{conn: conn} do
      %{story: story, token1: token1} = basic_story()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      view |> element("#reader-settings-button") |> render_click()
      assert has_element?(view, "#reader-settings-guest-note")

      view |> element("#theme-light") |> render_click()
      assert has_element?(view, "#reader-page[data-theme='light']")
      assert_push_event(view, "set-theme", %{theme: "light"})

      view |> element("#pinyin-mode-off") |> render_click()
      assert has_element?(view, "#reader-page[data-pinyin-mode='off']")
      refute view |> element("#token-#{token1.id}-pinyin") |> render() =~ "nǐ hǎo"

      view |> element("#font-size-xlarge") |> render_click()
      assert has_element?(view, "#reader-page[data-font-size='xlarge']")

      assert Repo.aggregate(UserSettings, :count, :id) == 0
    end

    test "playback speed updates via settings sheet and player button, persisting for signed-in users",
         %{conn: conn} do
      user = user_fixture()
      %{story: story} = basic_story()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert view |> element("#audio-speed-button") |> render() =~ "1×"

      view |> element("#reader-settings-button") |> render_click()
      view |> element("#speed-option-0-75") |> render_click()

      assert has_element?(view, "#reader-page[data-playback-speed='0.75']")
      assert has_element?(view, "#audio-player[data-speed='0.75']")
      assert view |> element("#audio-speed-button") |> render() =~ "0.75×"
      assert Settings.get_user_settings(user.id).playback_speed == 0.75

      view |> element("#reader-settings-close") |> render_click()
      view |> element("#audio-speed-button") |> render_click()

      assert has_element?(view, "#audio-player[data-speed='1.0']")
      assert Settings.get_user_settings(user.id).playback_speed == 1.0
    end
  end

  describe "word sheet" do
    test "shows definitions and marks words for signed-in users, persisting status", %{
      conn: conn
    } do
      user = user_fixture()
      %{story: story, entry1: entry1, token1: token1, token2: token2} = basic_story()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      view |> element("#token-#{token1.id}") |> render_click()

      assert has_element?(view, "#word-sheet")
      assert view |> element("#word-sheet-surface") |> render() =~ "你好"
      assert view |> element("#word-sheet-pinyin") |> render() =~ "nǐ hǎo"
      assert view |> element("#word-sheet-hsk") |> render() =~ "HSK 1"
      definitions = view |> element("#word-sheet-definitions") |> render()
      assert definitions =~ "hello"
      assert definitions =~ "hi"
      assert has_element?(view, "#mark-learning-button")
      assert has_element?(view, "#mark-known-button")
      assert has_element?(view, "#mark-needs-practice-button")

      view |> element("#mark-known-button") |> render_click()

      assert has_element?(view, "#flash-info")
      assert Vocabulary.get_user_progress(user.id, entry1.id).status == "known"
      assert has_element?(view, "#token-#{token1.id}[data-status='known']")
      assert view |> element("#word-sheet-status") |> render() =~ "Known"
      assert has_element?(view, "#mark-known-button[aria-pressed='true']")

      view |> element("#mark-needs-practice-button") |> render_click()

      assert Vocabulary.get_user_progress(user.id, entry1.id).status == "needs_practice"
      assert has_element?(view, "#token-#{token1.id}[data-status='needs_practice']")
      assert view |> element("#word-sheet-status") |> render() =~ "Needs practice"
      assert has_element?(view, "#mark-needs-practice-button[aria-pressed='true']")

      view |> element("#mark-learning-button") |> render_click()
      assert Vocabulary.get_user_progress(user.id, entry1.id).status == "learning"
      assert has_element?(view, "#token-#{token1.id}[data-status='learning']")

      view |> element("#word-sheet-close") |> render_click()
      refute has_element?(view, "#word-sheet")

      # A different token opens the sheet with its own definition and status.
      view |> element("#token-#{token2.id}") |> render_click()
      assert has_element?(view, "#word-sheet")
      assert view |> element("#word-sheet-surface") |> render() =~ "世界"
      assert view |> element("#word-sheet-definitions") |> render() =~ "world"
      assert view |> element("#word-sheet-status") |> render() =~ "Not saved yet"
      assert has_element?(view, "#mark-known-button")
    end

    test "handles a token with no dictionary entry rendering no definition", %{conn: conn} do
      story = published_story()
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{zh_text: "你好", audio_url: "audio/plain.mp3"})

      token =
        token_fixture(sentence, %{
          position: 0,
          surface: "你好",
          pinyin: "nǐ hǎo",
          char_start: 0,
          char_end: 2,
          start_ms: 0,
          end_ms: 500
        })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      view |> element("#token-#{token.id}") |> render_click()
      assert has_element?(view, "#word-sheet")
      assert has_element?(view, "#word-sheet-no-definition")
      assert view |> element("#word-sheet-surface") |> render() =~ "你好"
    end

    test "guests see definitions plus a sign-in prompt instead of mark buttons", %{conn: conn} do
      %{story: story, token1: token1} = basic_story()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      view |> element("#token-#{token1.id}") |> render_click()

      assert has_element?(view, "#word-sheet")
      assert view |> element("#word-sheet-definitions") |> render() =~ "hello"
      assert has_element?(view, "#word-sheet-sign-in")
      assert has_element?(view, "#word-sheet-sign-in-link[href='/users/log-in']")
      refute has_element?(view, "#mark-known-button")
      refute has_element?(view, "#mark-learning-button")
      refute has_element?(view, "#mark-needs-practice-button")
    end
  end

  describe "chapters and reading progress" do
    test "chapter tabs switch content, show position, and update progress", %{
      conn: conn
    } do
      user = user_fixture()
      story = published_story()
      chapter_one = chapter_fixture(story, %{title_zh: "第一章", title_en: "First"})
      chapter_two = chapter_fixture(story, %{title_zh: "第二章", title_en: "Second"})

      sentence_one =
        sentence_fixture(chapter_one, %{
          zh_text: "第一句。",
          en_text: "First sentence.",
          audio_url: "audio/c1-s1.mp3"
        })

      sentence_two =
        sentence_fixture(chapter_two, %{
          zh_text: "第二句。",
          en_text: "Second sentence.",
          audio_url: "audio/c2-s1.mp3"
        })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(view, "#sentence-#{sentence_one.id}")
      refute has_element?(view, "#sentence-#{sentence_two.id}")
      assert has_element?(view, "#chapter-tab-#{chapter_one.id}[aria-selected='true']")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_one.id
      assert progress.sentence_id == sentence_one.id
      assert progress.percent_complete == 50.0

      view |> element("#chapter-tab-#{chapter_two.id}") |> render_click()

      assert has_element?(view, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
      assert has_element?(view, "#chapter-tab-#{chapter_one.id}[aria-selected='false']")
      assert view |> element("#reader-chapter-position") |> render() =~ "Chapter 2 / 2"
      assert view |> element("#reader-progress-label") |> render() =~ "2/2"
      assert has_element?(view, "#sentence-#{sentence_two.id}")
      refute has_element?(view, "#sentence-#{sentence_one.id}")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_two.id
      assert progress.sentence_id == sentence_two.id
      assert progress.percent_complete == 100.0
      assert %DateTime{} = progress.last_read_at
    end

    test "resumes from saved progress for signed-in users on mount", %{
      conn: conn
    } do
      user = user_fixture()
      story = published_story()
      chapter_one = chapter_fixture(story, %{title_en: "First"})
      chapter_two = chapter_fixture(story, %{title_en: "Second"})

      sentence_two =
        sentence_fixture(chapter_two, %{
          zh_text: "继续读。",
          audio_url: "audio/resume.mp3"
        })

      {:ok, _} =
        Library.update_user_story_progress(user.id, story.id, %{
          chapter_id: chapter_two.id,
          sentence_id: sentence_two.id,
          percent_complete: 80.0
        })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(view, "#sentence-#{sentence_two.id}")
      assert has_element?(view, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
      refute has_element?(view, "#chapter-tab-#{chapter_one.id}[aria-selected='true']")
      assert has_element?(view, "#reader-page[data-chapter-id='#{chapter_two.id}']")
    end

    test "guests do not write reading progress", %{conn: conn} do
      %{story: story} = basic_story()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")
      assert has_element?(view, "#reader-page")

      assert Repo.aggregate(LanguageApp.Library.UserStoryProgress, :count, :id) == 0
    end
  end

  describe "audio player" do
    setup do
      story = published_story()
      chapter = chapter_fixture(story, %{title_zh: "第一章", title_en: "Chapter One"})

      entry =
        dictionary_entry_fixture(%{
          simplified: "早上",
          pinyin: "zǎo shang",
          definitions: ["morning"],
          hsk_level: 1
        })

      sentence_one =
        sentence_fixture(chapter, %{
          zh_text: "早上好。",
          en_text: "Good morning.",
          audio_url: "audio/s1.mp3",
          audio_start_ms: 0,
          audio_end_ms: 2000
        })

      sentence_two =
        sentence_fixture(chapter, %{
          zh_text: "吃早饭。",
          en_text: "Eat breakfast.",
          audio_url: "audio/s2.mp3",
          audio_start_ms: 0,
          audio_end_ms: 1500
        })

      token_one =
        token_fixture(sentence_one, %{
          position: 0,
          surface: "早上",
          pinyin: "zǎo shang",
          dictionary_entry_id: entry.id,
          hsk_level: 1,
          char_start: 0,
          char_end: 2,
          start_ms: 0,
          end_ms: 600
        })

      token_two =
        token_fixture(sentence_two, %{
          position: 0,
          surface: "吃",
          pinyin: "chī",
          hsk_level: 1,
          char_start: 0,
          char_end: 1,
          start_ms: 100,
          end_ms: 500
        })

      %{
        story: story,
        chapter: chapter,
        sentence_one: sentence_one,
        sentence_two: sentence_two,
        token_one: token_one,
        token_two: token_two
      }
    end

    test "exposes server-rendered controls, signed audio URL, timings, and updates progress on play",
         %{
           conn: conn,
           story: story,
           sentence_one: sentence_one,
           sentence_two: sentence_two
         } do
      user = user_fixture()
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#audio-player[data-audio-url^='/uploads/audio/s1.mp3?'][data-has-audio='true'][data-playing='false'][data-sentence-id='#{sentence_one.id}'][data-sentence-start-ms='0']"
             )

      assert has_element?(view, "#reader-audio[src^='/uploads/audio/s1.mp3?']")
      refute has_element?(view, "#audio-missing")
      assert has_element?(view, "#audio-play-button")
      refute has_element?(view, "#audio-play-button[disabled]")
      assert has_element?(view, "#audio-prev-button[disabled]")
      refute has_element?(view, "#audio-next-button[disabled]")
      assert view |> element("#audio-sentence-label") |> render() =~ "1/2"
      assert view |> element("#audio-chapter-label") |> render() =~ "Chapter 1/1"
      assert view |> element("#audio-time-total") |> render() =~ "0:02"
      assert has_element?(view, "#audio-progress")

      # Playing toggles state and persists reading progress.
      view |> element("#audio-play-button") |> render_click()
      assert has_element?(view, "#audio-player[data-playing='true']")
      assert Library.get_user_story_progress(user.id, story.id).sentence_id == sentence_one.id

      # Next sentence updates URL and persists the new position.
      view |> element("#audio-next-button") |> render_click()

      assert has_element?(
               view,
               "#audio-player[data-audio-url^='/uploads/audio/s2.mp3?'][data-sentence-id='#{sentence_two.id}'][data-playing='true']"
             )

      assert view |> element("#audio-sentence-label") |> render() =~ "2/2"
      assert view |> element("#audio-time-total") |> render() =~ "0:01"
      assert Library.get_user_story_progress(user.id, story.id).sentence_id == sentence_two.id
      refute has_element?(view, "#audio-next-button:not([disabled])")

      # Previous sentence returns to the first sentence.
      view |> element("#audio-prev-button") |> render_click()
      assert has_element?(view, "#audio-player[data-sentence-id='#{sentence_one.id}']")
      assert Library.get_user_story_progress(user.id, story.id).sentence_id == sentence_one.id

      # Clicking a sentence selects and plays it.
      view |> element("#sentence-#{sentence_two.id}") |> render_click()

      assert has_element?(
               view,
               "#audio-player[data-sentence-id='#{sentence_two.id}'][data-playing='true']"
             )

      # audio_ended advances to the next sentence while playing.
      view |> element("#audio-prev-button") |> render_click()
      view |> render_hook("audio_ended", %{"sentence_id" => sentence_one.id})

      assert has_element?(
               view,
               "#audio-player[data-sentence-id='#{sentence_two.id}'][data-playing='true']"
             )

      # audio_ended on the last sentence stops playback.
      view |> render_hook("audio_ended", %{"sentence_id" => sentence_two.id})
      assert has_element?(view, "#audio-player[data-playing='false']")

      # Stale audio_ended events for another sentence are ignored.
      view |> render_hook("audio_ended", %{"sentence_id" => sentence_one.id})

      assert has_element?(
               view,
               "#audio-player[data-sentence-id='#{sentence_two.id}'][data-playing='false']"
             )

      # toggle_play restarts and persists progress.
      view |> render_hook("toggle_play", %{})
      assert has_element?(view, "#audio-player[data-playing='true']")
      assert Library.get_user_story_progress(user.id, story.id).sentence_id == sentence_two.id
    end

    test "resolves chapter audio fallback with sentence offsets", %{conn: conn} do
      story = published_story()
      chapter = chapter_fixture(story, %{audio_url: "audio/chapter-one.mp3"})

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "你好。",
          en_text: "Hello.",
          audio_url: nil,
          audio_start_ms: 1000,
          audio_end_ms: 3000
        })

      token_fixture(sentence, %{
        position: 0,
        surface: "你好",
        pinyin: "nǐ hǎo",
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 800
      })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#audio-player[data-audio-url^='/uploads/audio/chapter-one.mp3?'][data-sentence-start-ms='1000']"
             )

      assert has_element?(view, "#reader-audio[src^='/uploads/audio/chapter-one.mp3?']")
      assert view |> element("#audio-time-total") |> render() =~ "0:02"
      refute has_element?(view, "#audio-missing")
    end

    test "handles missing audio with disabled controls and a message", %{conn: conn} do
      story = published_story()
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "没有声音。",
          en_text: "No sound.",
          audio_url: nil,
          audio_start_ms: nil,
          audio_end_ms: nil
        })

      token_fixture(sentence, %{
        position: 0,
        surface: "没有",
        pinyin: "méi yǒu",
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 300
      })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(view, "#audio-missing")
      assert has_element?(view, "#audio-player[data-has-audio='false']")
      assert has_element?(view, "#audio-play-button[disabled]")
      assert has_element?(view, "#audio-prev-button[disabled]")
      assert has_element?(view, "#audio-next-button[disabled]")
      refute has_element?(view, "#reader-audio[src]")

      # toggle_play is a no-op without audio.
      view |> render_hook("toggle_play", %{})
      assert has_element?(view, "#audio-player[data-playing='false']")
    end
  end
end
