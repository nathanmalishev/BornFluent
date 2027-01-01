defmodule LanguageAppWeb.ReaderLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Accounts, CustomStories, Library, Repo, Settings, Vocabulary}
  alias LanguageApp.Content.{WordLookup, Workers.LookupWordDefinitionsWorker}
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

  defp basic_story(attrs \\ %{}) do
    story = published_story(attrs)

    chapter =
      chapter_fixture(story, %{
        title_zh: "第一章",
        title_en: "Breakfast",
        audio_url: "audio/hello.mp3",
        audio_duration_ms: 2000
      })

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

  defp two_chapter_story do
    story = published_story()

    chapter_one =
      chapter_fixture(story, %{
        title_zh: "第一章",
        title_en: "First",
        audio_url: "audio/stream-1.mp3",
        audio_duration_ms: 2000
      })

    chapter_two =
      chapter_fixture(story, %{
        title_zh: "第二章",
        title_en: "Second",
        audio_url: "audio/stream-2.mp3",
        audio_duration_ms: 1500
      })

    sentence_one =
      sentence_fixture(chapter_one, %{
        zh_text: "第一句。",
        en_text: "First sentence.",
        audio_start_ms: 0,
        audio_end_ms: 2000
      })

    sentence_two =
      sentence_fixture(chapter_two, %{
        zh_text: "第二句。",
        en_text: "Second sentence.",
        audio_start_ms: 500,
        audio_end_ms: 1500
      })

    token_one =
      token_fixture(sentence_one, %{
        position: 0,
        surface: "第一",
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 600
      })

    token_two =
      token_fixture(sentence_two, %{
        position: 0,
        surface: "第二",
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 500
      })

    %{
      story: story,
      chapter_one: chapter_one,
      chapter_two: chapter_two,
      sentence_one: sentence_one,
      sentence_two: sentence_two,
      token_one: token_one,
      token_two: token_two
    }
  end

  defp french_reader_story do
    story =
      published_story(%{
        language_code: "fr",
        title_zh: "Bonjour à Paris",
        title_en: "Hello in Paris"
      })

    chapter =
      chapter_fixture(story, %{
        title_zh: "Chapitre un",
        title_en: "Bonjour",
        audio_url: "audio/fr-bonjour.mp3",
        audio_duration_ms: 2000
      })

    entry =
      dictionary_entry_fixture(%{
        language_code: "fr",
        simplified: "bonjour",
        pinyin: "",
        definitions: ["hello"],
        hsk_level: 1
      })

    sentence =
      sentence_fixture(chapter, %{
        zh_text: "Bonjour, comment ça va ?",
        pinyin: "",
        en_text: "Hello, how are you?",
        audio_url: "audio/fr-bonjour.mp3",
        audio_start_ms: 0,
        audio_end_ms: 2000
      })

    token =
      token_fixture(sentence, %{
        position: 0,
        surface: "Bonjour",
        lemma: "bonjour",
        pinyin: "",
        dictionary_entry_id: entry.id,
        hsk_level: 1,
        char_start: 0,
        char_end: 7,
        start_ms: 0,
        end_ms: 700
      })

    %{story: story, chapter: chapter, sentence: sentence, entry: entry, token: token}
  end

  defp spanish_reader_story do
    story =
      published_story(%{
        language_code: "es",
        title_zh: "Historia en español",
        title_en: "Spanish Story"
      })

    chapter =
      chapter_fixture(story, %{
        title_zh: "Capítulo uno",
        title_en: "Hola",
        audio_url: "audio/es-hola.mp3",
        audio_duration_ms: 2000
      })

    entry =
      dictionary_entry_fixture(%{
        language_code: "es",
        simplified: "hola",
        pinyin: "hola",
        definitions: ["hello"],
        hsk_level: 1
      })

    sentence =
      sentence_fixture(chapter, %{
        zh_text: "Hola, ¿cómo estás?",
        pinyin: "Hola, ¿cómo estás?",
        en_text: "Hello, how are you?",
        audio_url: "audio/es-hola.mp3",
        audio_start_ms: 0,
        audio_end_ms: 2000
      })

    token =
      token_fixture(sentence, %{
        position: 0,
        surface: "Hola",
        lemma: "hola",
        pinyin: "hola",
        dictionary_entry_id: entry.id,
        hsk_level: 1,
        char_start: 0,
        char_end: 4,
        start_ms: 0,
        end_ms: 700
      })

    %{story: story, chapter: chapter, sentence: sentence, entry: entry, token: token}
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

      view |> element("#reader-settings-button") |> render_click()
      view |> element("#continuous-reading-toggle") |> render_click()
      view |> element("#reader-settings-close") |> render_click()

      assert has_element?(view, "#reader-page")
      assert has_element?(view, "#reader-top-bar.sticky.top-0")
      assert has_element?(view, "#reader-back-link[href='/']")
      refute has_element?(view, "#reader-story-title")
      refute has_element?(view, "#reader-story-title-en")
      refute has_element?(view, "#bottom-nav")
      refute has_element?(view, "#site-footer")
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

    test "shows a speaker badge for character dialogue but not narration", %{conn: conn} do
      %{story: story, chapter: chapter, sentence: narrator_sentence} = basic_story()

      mom_sentence =
        sentence_fixture(chapter, %{
          zh_text: "早上好，妈妈！",
          pinyin: "Zǎoshang hǎo, māma!",
          en_text: "Good morning, Mom!",
          speaker: "妈妈"
        })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(view, "#sentence-#{mom_sentence.id}-speaker")
      assert view |> element("#sentence-#{mom_sentence.id}-speaker") |> render() =~ "妈妈"
      refute has_element?(view, "#sentence-#{narrator_sentence.id}-speaker")
      assert view |> element("#sentence-#{mom_sentence.id}") |> render() =~ "data-speaker=\"妈妈\""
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

  describe "custom story terms gate" do
    test "guests must accept the terms before reading or listening to a custom story", %{
      conn: conn
    } do
      %{story: story} = basic_story(%{source: "custom"})

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-terms-gate")
      assert has_element?(view, "#reader-terms-form[action='/terms/accept']")
      assert has_element?(view, "#reader-terms-checkbox[required]")
      assert has_element?(view, "#reader-terms-link[href='/terms#custom-stories']")
      refute has_element?(view, "#reader-content")
      refute has_element?(view, "#audio-player")

      conn =
        post(conn, ~p"/terms/accept", %{
          "terms_accepted" => "true",
          "return_to" => "/stories/#{story.id}"
        })

      assert redirected_to(conn) == "/stories/#{story.id}"

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-content")
      assert has_element?(view, "#audio-player")
      refute has_element?(view, "#reader-terms-gate")
    end

    test "signed-in users accept terms inline and then see the custom story", %{
      conn: conn
    } do
      user = user_fixture()
      %{story: story, entry1: entry1, token1: token1} = basic_story(%{source: "custom"})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-terms-gate")
      assert has_element?(view, "#reader-terms-form[phx-submit='accept_terms']")
      refute has_element?(view, "#reader-content")
      refute has_element?(view, "#audio-player")
      refute has_element?(view, "#dictionary-card-store")
      refute Accounts.terms_accepted?(Accounts.get_user(user.id))

      view |> form("#reader-terms-form", %{"terms_accepted" => "true"}) |> render_submit()

      assert has_element?(view, "#flash-info")
      assert has_element?(view, "#reader-content")
      assert has_element?(view, "#audio-player")
      refute has_element?(view, "#reader-terms-gate")

      assert has_element?(
               view,
               "#token-#{token1.id}[data-card-key='e#{entry1.id}|你好|nǐ hǎo']"
             )

      assert has_element?(
               view,
               "#dictionary-card-store [data-dictionary-card='e#{entry1.id}|你好|nǐ hǎo']"
             )

      assert Accounts.terms_accepted?(Accounts.get_user(user.id))
    end

    test "signed-in accepted users can upvote a custom story from the reader", %{
      conn: conn
    } do
      user = user_fixture()
      {:ok, user} = Accounts.accept_terms(user)
      %{story: story} = basic_story(%{source: "custom"})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-upvote-button[aria-pressed='false']")
      assert has_element?(view, "#reader-upvote-count", "0")

      view |> element("#reader-upvote-button") |> render_click()

      assert has_element?(view, "#reader-upvote-button[aria-pressed='true']")
      assert has_element?(view, "#reader-upvote-count", "1")
      assert CustomStories.upvoted?(story.id, user.id)

      view |> element("#reader-upvote-button") |> render_click()

      assert has_element?(view, "#reader-upvote-button[aria-pressed='false']")
      assert has_element?(view, "#reader-upvote-count", "0")
      refute CustomStories.upvoted?(story.id, user.id)
    end

    test "word params on a gated custom story canonicalize without leaking definitions", %{
      conn: conn
    } do
      %{story: story, token1: token1} = basic_story(%{source: "custom"})
      canonical = "/stories/#{story.id}"

      assert {:error, {:live_redirect, %{to: ^canonical}}} =
               live(conn, ~p"/stories/#{story.id}?word=#{token1.id}")

      {:ok, view, _html} = live(conn, canonical)

      assert has_element?(view, "#reader-terms-gate")
      refute has_element?(view, "#word-sheet")
      refute has_element?(view, "#dictionary-card-store")

      render_patch(view, "/stories/#{story.id}?word=#{token1.id}")
      assert_patch(view, canonical)
      assert has_element?(view, "#reader-terms-gate")
      refute has_element?(view, "#word-sheet")
      refute has_element?(view, "#dictionary-card-store")
    end

    test "seed stories do not show the custom terms gate or upvote button", %{conn: conn} do
      %{story: story} = basic_story()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      refute has_element?(view, "#reader-terms-gate")
      refute has_element?(view, "#reader-upvote-button")
      assert has_element?(view, "#reader-content")
      assert has_element?(view, "#audio-player")
    end
  end

  describe "language reading aid" do
    test "French reader renders French text and English without reading-aid overlays or controls",
         %{conn: conn} do
      user = user_fixture()

      {:ok, _} =
        Settings.update_user_settings(user.id, %{show_english: true, pinyin_mode: "full"})

      %{story: story, sentence: sentence, token: token} = french_reader_story()

      {:ok, view, _html} = conn |> log_in_user(user) |> live("/fr/stories/#{story.id}")

      assert has_element?(view, "#reader-page[data-pinyin-mode='off']")
      assert has_element?(view, "#reader-back-link[href='/fr']")

      sentence_html = view |> element("#sentence-#{sentence.id}") |> render()
      assert sentence_html =~ "Bonjour"
      assert sentence_html =~ "comment ça va ?"
      assert view |> element("#sentence-#{sentence.id}-en") |> render() =~ "Hello, how are you?"

      assert has_element?(view, "#token-#{token.id}[data-token-id='#{token.id}']")
      assert view |> element("#token-#{token.id}") |> render() =~ "Bonjour"
      refute has_element?(view, "#token-#{token.id}-pinyin")
      refute has_element?(view, "#token-#{token.id}[data-pinyin]")
      refute has_element?(view, "#token-#{token.id}[data-tone]")

      view |> element("#reader-settings-button") |> render_click()
      assert has_element?(view, "#reader-settings-sheet")
      refute has_element?(view, "#pinyin-mode-off")
      refute has_element?(view, "#pinyin-mode-smart")
      refute has_element?(view, "#pinyin-mode-full")
      refute has_element?(view, "#tone-colors-toggle")
      refute view |> element("#reader-settings-sheet") |> render() =~ "Reading aid"
      assert has_element?(view, "#show-english-toggle")
    end

    test "Chinese and Spanish readers still show reading aid overlays and controls", %{
      conn: conn
    } do
      %{story: zh_story, token1: zh_token} = basic_story()
      {:ok, zh_view, _html} = live(conn, ~p"/stories/#{zh_story.id}")
      assert has_element?(zh_view, "#token-#{zh_token.id}-pinyin")
      zh_view |> element("#reader-settings-button") |> render_click()
      assert has_element?(zh_view, "#pinyin-mode-full")
      zh_view |> element("#reader-settings-close") |> render_click()

      spanish = spanish_reader_story()
      {:ok, es_view, _html} = live(conn, "/es/stories/#{spanish.story.id}")
      assert has_element?(es_view, "#reader-page[data-pinyin-mode='smart']")
      assert has_element?(es_view, "#token-#{spanish.token.id}-pinyin")
      es_view |> element("#reader-settings-button") |> render_click()
      assert has_element?(es_view, "#pinyin-mode-full")
      assert es_view |> element("#reader-settings-sheet") |> render() =~ "Stress marks"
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
               "#reader-page[data-pinyin-mode='smart'][data-show-english='false'][data-tone-colors='true'][data-font-size='medium'][data-auto-scroll='true'][data-shadow-reading='false'][data-shadow-pause-seconds='3.0'][data-repeat-sentence='false']"
             )

      assert has_element?(view, "#audio-player[data-auto-scroll='true']")

      assert has_element?(
               view,
               "#audio-player[data-shadow-reading='false'][data-shadow-pause-seconds='3.0']"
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
      # Avoid `phx-value-value`: LiveView's JS extractMeta overwrites it with
      # the button's native (empty) `value` property before pushing the event.
      assert has_element?(view, "#pinyin-mode-full[phx-value-setting='full']")
      refute has_element?(view, "[phx-value-value]")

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

      # Auto-scroll defaults on and can be turned off in the reader sheet.
      view |> element("#auto-scroll-toggle") |> render_click()
      assert has_element?(view, "#reader-page[data-auto-scroll='false']")
      assert has_element?(view, "#audio-player[data-auto-scroll='false']")
      assert has_element?(view, "#auto-scroll-toggle[aria-checked='false']")
      assert Settings.get_user_settings(user.id).auto_scroll == false

      # Shadow reading toggles on, reveals pause controls, and persists changes.
      refute has_element?(view, "#shadow-pause-controls")
      view |> element("#shadow-reading-toggle") |> render_click()
      assert has_element?(view, "#reader-page[data-shadow-reading='true']")
      assert has_element?(view, "#audio-player[data-shadow-reading='true']")
      assert has_element?(view, "#shadow-reading-toggle[aria-checked='true']")
      assert has_element?(view, "#shadow-pause-controls")
      assert Settings.get_user_settings(user.id).shadow_reading == true

      view |> element("#shadow-pause-option-5") |> render_click()
      assert has_element?(view, "#reader-page[data-shadow-pause-seconds='5.0']")
      assert has_element?(view, "#audio-player[data-shadow-pause-seconds='5.0']")
      assert has_element?(view, "#shadow-pause-option-5[aria-pressed='true']")
      assert view |> element("#settings-shadow-pause-label") |> render() =~ "5s"
      assert Settings.get_user_settings(user.id).shadow_pause_seconds == 5.0
      refute has_element?(view, "#shadow-pause-seconds")

      # Browser button clicks include an empty "value" param; phx-value-seconds wins.
      render_hook(view, "set_shadow_pause", %{
        "value" => "",
        "preset" => "true",
        "seconds" => "8.0"
      })

      assert has_element?(view, "#reader-page[data-shadow-pause-seconds='8.0']")
      assert Settings.get_user_settings(user.id).shadow_pause_seconds == 8.0

      view |> element("#shadow-pause-option-5") |> render_click()
      assert Settings.get_user_settings(user.id).shadow_pause_seconds == 5.0

      view |> element("#shadow-pause-option-custom") |> render_click()
      assert has_element?(view, "#shadow-pause-option-custom[aria-pressed='true']")
      refute has_element?(view, "#shadow-pause-option-5[aria-pressed='true']")
      assert has_element?(view, "#shadow-pause-seconds[value='5']")

      view
      |> element("#shadow-pause-form")
      |> render_change(%{"seconds" => "7.5"})

      assert has_element?(view, "#reader-page[data-shadow-pause-seconds='7.5']")
      assert has_element?(view, "#audio-player[data-shadow-pause-seconds='7.5']")
      assert has_element?(view, "#shadow-pause-option-custom[aria-pressed='true']")
      assert view |> element("#settings-shadow-pause-label") |> render() =~ "7.5s"
      assert Settings.get_user_settings(user.id).shadow_pause_seconds == 7.5

      # Out-of-range custom pauses are ignored without persisting.
      view
      |> element("#shadow-pause-form")
      |> render_change(%{"seconds" => "99"})

      assert has_element?(view, "#reader-page[data-shadow-pause-seconds='7.5']")
      assert Settings.get_user_settings(user.id).shadow_pause_seconds == 7.5

      # Repeat sentence reveals its pause length controls and persists changes.
      refute has_element?(view, "#repeat-pause-controls")
      view |> element("#repeat-sentence-toggle") |> render_click()
      assert has_element?(view, "#repeat-sentence-toggle[aria-checked='true']")
      assert has_element?(view, "#repeat-pause-controls")
      assert has_element?(view, "#audio-player[data-repeat-sentence='true']")
      assert Settings.get_user_settings(user.id).repeat_sentence == true

      view |> element("#repeat-pause-option-5") |> render_click()
      assert has_element?(view, "#reader-page[data-repeat-pause-seconds='5.0']")
      assert has_element?(view, "#audio-player[data-repeat-pause-seconds='5.0']")
      assert has_element?(view, "#repeat-pause-option-5[aria-pressed='true']")
      assert view |> element("#settings-repeat-pause-label") |> render() =~ "5s"
      assert Settings.get_user_settings(user.id).repeat_pause_seconds == 5.0

      view |> element("#repeat-pause-option-custom") |> render_click()
      assert has_element?(view, "#repeat-pause-option-custom[aria-pressed='true']")
      assert has_element?(view, "#repeat-pause-seconds[value='5']")

      view
      |> element("#repeat-pause-form")
      |> render_change(%{"seconds" => "6.5"})

      assert has_element?(view, "#audio-player[data-repeat-pause-seconds='6.5']")
      assert view |> element("#settings-repeat-pause-label") |> render() =~ "6.5s"
      assert Settings.get_user_settings(user.id).repeat_pause_seconds == 6.5

      view
      |> element("#repeat-pause-form")
      |> render_change(%{"seconds" => "99"})

      assert has_element?(view, "#audio-player[data-repeat-pause-seconds='6.5']")
      assert Settings.get_user_settings(user.id).repeat_pause_seconds == 6.5

      # Theme update pushes set-theme to the layout hook and persists.
      view |> element("#theme-warm") |> render_click()
      refute has_element?(view, "#reader-page[data-theme]")
      assert_push_event(view, "set-theme", %{theme: "warm"})
      assert Settings.get_user_settings(user.id).theme == "warm"

      view |> element("#reader-settings-close") |> render_click()
      refute has_element?(view, "#reader-settings-sheet")
    end

    test "the player bar translation logo toggles English quickly and persists", %{
      conn: conn
    } do
      user = user_fixture(%{username: "player_translate_user"})
      %{story: story, sentence: sentence} = basic_story()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#audio-translate-button[aria-pressed='false'] img[src='/images/logo-mark.svg']"
             )

      refute has_element?(view, "#sentence-#{sentence.id}-en")

      view |> element("#audio-translate-button") |> render_click()

      assert has_element?(view, "#reader-page[data-show-english='true']")
      assert has_element?(view, "#audio-translate-button[aria-pressed='true']")
      assert view |> element("#sentence-#{sentence.id}-en") |> render() =~ "Hello, world!"
      assert Settings.get_user_settings(user.id).show_english == true

      view |> element("#audio-translate-button") |> render_click()

      assert has_element?(view, "#reader-page[data-show-english='false']")
      assert has_element?(view, "#audio-translate-button[aria-pressed='false']")
      refute has_element?(view, "#sentence-#{sentence.id}-en")
      assert Settings.get_user_settings(user.id).show_english == false
    end

    test "guests get live session-only settings and a sign-in note", %{conn: conn} do
      %{story: story, token1: token1} = basic_story()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      view |> element("#reader-settings-button") |> render_click()
      assert has_element?(view, "#reader-settings-guest-note")

      view |> element("#theme-light") |> render_click()
      refute has_element?(view, "#reader-page[data-theme]")
      assert_push_event(view, "set-theme", %{theme: "light"})

      view |> element("#pinyin-mode-off") |> render_click()
      assert has_element?(view, "#reader-page[data-pinyin-mode='off']")
      refute view |> element("#token-#{token1.id}-pinyin") |> render() =~ "nǐ hǎo"

      view |> element("#font-size-xlarge") |> render_click()
      assert has_element?(view, "#reader-page[data-font-size='xlarge']")

      view |> element("#auto-scroll-toggle") |> render_click()
      assert has_element?(view, "#reader-page[data-auto-scroll='false']")
      assert has_element?(view, "#audio-player[data-auto-scroll='false']")

      view |> element("#shadow-reading-toggle") |> render_click()
      assert has_element?(view, "#reader-page[data-shadow-reading='true']")
      assert has_element?(view, "#audio-player[data-shadow-reading='true']")

      view |> element("#shadow-pause-option-8") |> render_click()
      assert has_element?(view, "#reader-page[data-shadow-pause-seconds='8.0']")
      assert has_element?(view, "#audio-player[data-shadow-pause-seconds='8.0']")
      refute has_element?(view, "#shadow-pause-seconds")

      view |> element("#shadow-pause-option-custom") |> render_click()
      assert has_element?(view, "#shadow-pause-seconds[value='8']")

      view
      |> element("#shadow-pause-form")
      |> render_change(%{"seconds" => "4"})

      assert has_element?(view, "#reader-page[data-shadow-pause-seconds='4.0']")

      assert Repo.aggregate(UserSettings, :count, :id) == 0
    end

    test "playback speed updates via settings sheet and audio speed menu, persisting for signed-in users",
         %{conn: conn} do
      user = user_fixture()
      %{story: story} = basic_story()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert view |> element("#audio-speed-button") |> render() =~ "1×"
      assert has_element?(view, "#audio-speed-menu")
      assert has_element?(view, "#audio-speed-option-0-5")
      assert has_element?(view, "#audio-speed-option-0-75")
      assert has_element?(view, "#audio-speed-option-1-0")
      assert has_element?(view, "#audio-speed-option-1-25")
      assert has_element?(view, "#audio-speed-option-1-5")
      assert has_element?(view, "#audio-speed-option-2-0")

      view |> element("#reader-settings-button") |> render_click()
      view |> element("#speed-option-0-75") |> render_click()

      assert has_element?(view, "#reader-page[data-playback-speed='0.75']")
      assert has_element?(view, "#audio-player[data-speed='0.75']")
      assert view |> element("#audio-speed-button") |> render() =~ "0.75×"
      assert Settings.get_user_settings(user.id).playback_speed == 0.75

      view |> element("#reader-settings-close") |> render_click()
      view |> element("#audio-speed-option-1-5") |> render_click()

      assert has_element?(view, "#audio-player[data-speed='1.5']")
      assert view |> element("#audio-speed-button") |> render() =~ "1.5×"
      assert Settings.get_user_settings(user.id).playback_speed == 1.5
    end
  end

  describe "word sheet" do
    test "shows definitions and marks words for signed-in users, persisting status", %{
      conn: conn
    } do
      user = user_fixture()

      %{story: story, sentence: sentence, entry1: entry1, token1: token1, token2: token2} =
        basic_story()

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
      progress = Vocabulary.get_user_progress(user.id, entry1.id)
      assert progress.status == "known"
      assert progress.reference_sentence_id == sentence.id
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

    test "stays alive when a definition lookup job finishes", %{conn: conn} do
      %{story: story, entry1: entry1, token1: token1} = basic_story()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")
      assert has_element?(view, "#reader-content")

      ref = Process.monitor(view.pid)

      :telemetry.execute(
        [:oban, :job, :stop],
        %{},
        %{
          job: %Oban.Job{
            worker: inspect(LookupWordDefinitionsWorker),
            args: %{"entry_ids" => [entry1.id]}
          },
          state: :success,
          result: {:ok, %{updated_ids: [], unresolved_ids: [entry1.id]}}
        }
      )

      _ = :sys.get_state(view.pid)
      refute_receive {:DOWN, ^ref, :process, _, _}, 50
      assert has_element?(view, "#token-#{token1.id}")
    end

    test "queues a definition lookup when opening an undefined word and refreshes when it arrives",
         %{
           conn: conn
         } do
      %{story: story, entry1: entry1, token1: token1} = basic_story()
      {:ok, _} = Vocabulary.update_dictionary_entry(entry1, %{definitions: []})

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")
      view |> element("#token-#{token1.id}") |> render_click()

      assert has_element?(view, "#word-sheet-no-definition")
      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert job.args["entry_ids"] == [entry1.id]

      {:ok, _} =
        Vocabulary.update_dictionary_entry(Vocabulary.get_dictionary_entry!(entry1.id), %{
          definitions: ["hello", "hi"],
          pinyin: "nǐ hǎo",
          hsk_level: 1
        })

      assert :ok = WordLookup.broadcast_updated([entry1.id])
      _ = :sys.get_state(view.pid)

      assert view |> element("#word-sheet-definitions") |> render() =~ "hello"
      refute has_element?(view, "#word-sheet-no-definition")
    end

    test "refreshes cached tokens after close/broadcast while preserving token pronunciation", %{
      conn: conn
    } do
      %{story: story, entry1: entry1, token1: token1} = basic_story()

      {:ok, _} =
        Vocabulary.update_dictionary_entry(entry1, %{
          definitions: [],
          pinyin: "entry-headword-reading"
        })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")
      view |> element("#token-#{token1.id}") |> render_click()
      assert has_element?(view, "#word-sheet-no-definition")
      assert view |> element("#word-sheet-pinyin") |> render() =~ "nǐ hǎo"

      view |> element("#word-sheet-close") |> render_click()
      refute has_element?(view, "#word-sheet")

      {:ok, _} =
        Vocabulary.update_dictionary_entry(Vocabulary.get_dictionary_entry!(entry1.id), %{
          definitions: ["hello", "hi"],
          pinyin: "updated-entry-reading"
        })

      assert :ok = WordLookup.broadcast_updated([entry1.id])
      _ = :sys.get_state(view.pid)

      view |> element("#token-#{token1.id}") |> render_click()
      assert view |> element("#word-sheet-definitions") |> render() =~ "hello"
      assert view |> element("#word-sheet-pinyin") |> render() =~ "nǐ hǎo"

      assert view |> element("#token-#{token1.id}-pinyin") |> render() =~ "nǐ hǎo"
      refute view |> element("#token-#{token1.id}-pinyin") |> render() =~ "updated-entry-reading"
    end

    test "rebuilds inline pronunciation segments when a blank token reading is filled", %{
      conn: conn
    } do
      story = published_story()
      chapter = chapter_fixture(story)

      entry =
        dictionary_entry_fixture(%{simplified: "苹果", pinyin: "", definitions: [], hsk_level: 1})

      sentence = sentence_fixture(chapter, %{zh_text: "苹果"})

      token =
        token_fixture(sentence, %{
          position: 0,
          surface: "苹果",
          pinyin: "",
          dictionary_entry_id: entry.id,
          hsk_level: 1,
          char_start: 0,
          char_end: 2
        })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")
      view |> element("#token-#{token.id}") |> render_click()

      {:ok, _} =
        Vocabulary.update_dictionary_entry(Vocabulary.get_dictionary_entry!(entry.id), %{
          pinyin: "píng guǒ",
          definitions: ["apple"],
          hsk_level: 1
        })

      assert :ok = WordLookup.broadcast_updated([entry.id])
      _ = :sys.get_state(view.pid)

      assert view |> element("#word-sheet-pinyin") |> render() =~ "píng guǒ"
      assert view |> element("#token-#{token.id}-pinyin") |> render() =~ "píng guǒ"

      card_html =
        view
        |> element("#dictionary-card-store [data-dictionary-card='e#{entry.id}|苹果|píng guǒ']")
        |> render()

      assert card_html =~ "píng guǒ"
      assert card_html =~ "apple"

      breakdown_html =
        view
        |> element(
          "#dictionary-card-store [data-dictionary-card='e#{entry.id}|苹果|píng guǒ'] [data-character-breakdown]"
        )
        |> render()

      assert breakdown_html =~ "píng"
      assert breakdown_html =~ "guǒ"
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

      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: false})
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

      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: false})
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

  describe "chapter switching controls" do
    test "renders previous/next chapter buttons, disables boundaries, and switches chapters resetting playback",
         %{conn: conn} do
      user = user_fixture()
      story = published_story()
      chapter_one = chapter_fixture(story, %{title_en: "First", audio_url: "audio/ch1.mp3"})
      chapter_two = chapter_fixture(story, %{title_en: "Second", audio_url: "audio/ch2.mp3"})
      chapter_three = chapter_fixture(story, %{title_en: "Third", audio_url: "audio/ch3.mp3"})

      sentence_one =
        sentence_fixture(chapter_one, %{
          zh_text: "一。",
          audio_start_ms: 0,
          audio_end_ms: 1000
        })

      sentence_two =
        sentence_fixture(chapter_two, %{
          zh_text: "二。",
          audio_start_ms: 0,
          audio_end_ms: 1000
        })

      sentence_two_b =
        sentence_fixture(chapter_two, %{
          zh_text: "二二。",
          audio_start_ms: 1000,
          audio_end_ms: 2000
        })

      sentence_three =
        sentence_fixture(chapter_three, %{
          zh_text: "三。",
          audio_start_ms: 0,
          audio_end_ms: 1000
        })

      for sentence <- [sentence_one, sentence_two, sentence_two_b, sentence_three] do
        token_fixture(sentence, %{
          position: 0,
          surface: String.first(sentence.zh_text),
          char_start: 0,
          char_end: 1,
          start_ms: 0,
          end_ms: 400
        })
      end

      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: false})
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#chapter-prev-button[disabled][aria-label='Previous chapter']"
             )

      assert has_element?(view, "#chapter-next-button[aria-label='Next chapter']")
      refute has_element?(view, "#chapter-next-button[disabled]")

      # Manual chapter switching stops playback and resets to the first sentence.
      view |> element("#audio-play-button") |> render_click()
      assert has_element?(view, "#audio-player[data-playing='true']")

      view |> element("#chapter-next-button") |> render_click()

      assert has_element?(view, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
      assert has_element?(view, "#sentence-#{sentence_two.id}[data-current='true']")
      refute has_element?(view, "#sentence-#{sentence_one.id}")

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_two.id}'][data-audio-url^='/uploads/audio/ch2.mp3?'][data-playing='false'][data-seek-ms='0']"
             )

      assert has_element?(view, "#chapter-prev-button:not([disabled])")
      refute has_element?(view, "#chapter-next-button[disabled]")

      # prev_chapter / next_chapter events switch chapters and ignore boundaries.
      view |> render_hook("next_chapter", %{})

      assert has_element?(view, "#chapter-tab-#{chapter_three.id}[aria-selected='true']")
      assert has_element?(view, "#chapter-next-button[disabled]")
      assert has_element?(view, "#chapter-prev-button:not([disabled])")

      view |> render_hook("next_chapter", %{})
      assert has_element?(view, "#chapter-tab-#{chapter_three.id}[aria-selected='true']")

      view |> render_hook("prev_chapter", %{})
      assert has_element?(view, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")

      view |> render_hook("prev_chapter", %{})
      assert has_element?(view, "#chapter-tab-#{chapter_one.id}[aria-selected='true']")
      assert has_element?(view, "#chapter-prev-button[disabled]")

      view |> render_hook("prev_chapter", %{})
      assert has_element?(view, "#chapter-tab-#{chapter_one.id}[aria-selected='true']")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_one.id
      assert progress.sentence_id == sentence_one.id
    end

    test "renders swipe and horizontally scrollable snap tab hooks", %{conn: conn} do
      %{story: story} = basic_story()
      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      view |> element("#reader-settings-button") |> render_click()
      view |> element("#continuous-reading-toggle") |> render_click()
      view |> element("#reader-settings-close") |> render_click()

      assert has_element?(view, "#reader-content[phx-hook$='ChapterSwipe']")
      assert has_element?(view, "#reader-content.touch-pan-y")
      assert has_element?(view, "#chapter-tabs[phx-hook$='ChapterTabs']")

      tabs_html = view |> element("#chapter-tabs") |> render()
      assert tabs_html =~ "touch-pan-x"
      assert tabs_html =~ "overflow-x-auto"
      assert tabs_html =~ "snap-x"
      assert tabs_html =~ "snap-start"
    end
  end

  describe "audio player" do
    setup do
      story = published_story()

      chapter =
        chapter_fixture(story, %{
          title_zh: "第一章",
          title_en: "Chapter One",
          audio_url: "audio/chapter-one.mp3",
          audio_duration_ms: 4000
        })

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
          audio_start_ms: 1000,
          audio_end_ms: 2500
        })

      sentence_two =
        sentence_fixture(chapter, %{
          zh_text: "吃早饭。",
          en_text: "Eat breakfast.",
          audio_url: "audio/s2.mp3",
          audio_start_ms: 2500,
          audio_end_ms: 4000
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

    test "exposes a shadow pause at every full stop across multi-sentence blocks", %{
      conn: conn
    } do
      user = user_fixture()
      story = published_story(%{title_en: "Full Stop Story", title_zh: "句号故事"})

      chapter =
        chapter_fixture(story, %{
          title_zh: "第一章",
          title_en: "Chapter One",
          audio_url: "audio/full-stop.mp3",
          audio_duration_ms: 4000
        })

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "第一句。第二句！",
          en_text: "First sentence. Second sentence!",
          audio_url: "audio/full-stop.mp3",
          audio_start_ms: 1000,
          audio_end_ms: 3000
        })

      token_fixture(sentence, %{
        position: 0,
        surface: "第一句",
        char_start: 0,
        char_end: 3,
        start_ms: 0,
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

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#sentence-#{sentence.id}[data-pause-points='1520,2520'][data-pause-segments='1000:1520,2000:2520']"
             )

      refute has_element?(view, "#audio-player[data-repeat-sentence='true']")

      view |> element("#reader-settings-button") |> render_click()
      view |> element("#shadow-reading-toggle") |> render_click()
      view |> element("#repeat-sentence-toggle") |> render_click()
      view |> element("#repeat-pause-option-custom") |> render_click()
      view |> element("#repeat-pause-form") |> render_change(%{"seconds" => "4.5"})
      view |> element("#reader-settings-close") |> render_click()

      assert has_element?(view, "#audio-player[data-shadow-reading='true']")
      assert has_element?(view, "#audio-player[data-repeat-sentence='true']")
      assert has_element?(view, "#audio-player[data-repeat-pause-seconds='4.5']")
      assert has_element?(view, "#reader-page[data-repeat-sentence='true']")
      assert Settings.get_user_settings(user.id).repeat_sentence == true

      assert has_element?(
               view,
               "#sentence-#{sentence.id}[data-pause-points='1520,2520'][data-pause-segments='1000:1520,2000:2520']"
             )

      # Reloading restores the persisted shadow/repeat settings and pause timings.
      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(reloaded, "#audio-player[data-shadow-reading='true']")
      assert has_element?(reloaded, "#audio-player[data-repeat-sentence='true']")
      assert has_element?(reloaded, "#audio-player[data-repeat-pause-seconds='4.5']")

      assert has_element?(
               reloaded,
               "#sentence-#{sentence.id}[data-pause-points='1520,2520'][data-pause-segments='1000:1520,2000:2520']"
             )
    end

    test "exposes chapter audio, absolute timings, word timeline, and play/sentence seeking", %{
      conn: conn,
      story: story,
      chapter: chapter,
      sentence_one: sentence_one,
      sentence_two: sentence_two,
      token_one: token_one,
      token_two: token_two
    } do
      user = user_fixture()
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#audio-player[data-audio-url^='/uploads/audio/chapter-one.mp3?'][data-chapter-id='#{chapter.id}'][data-chapter-index='0'][data-chapter-count='1'][data-has-audio='true'][data-playing='false'][data-seek-ms='0'][data-seek-request='0'][data-duration-ms='4000'][data-speed='1.0']"
             )

      assert has_element?(view, "#reader-audio[src^='/uploads/audio/chapter-one.mp3?']")
      refute has_element?(view, "#audio-missing")
      assert has_element?(view, "#audio-play-button")
      refute has_element?(view, "#audio-play-button[disabled]")

      assert has_element?(view, "#audio-prev-button[aria-label='Previous word']")
      assert has_element?(view, "#audio-next-button[aria-label='Next word']")
      assert has_element?(view, "#audio-prev-10-button[aria-label='Previous line']")
      assert has_element?(view, "#audio-next-10-button[aria-label='Next line']")
      refute has_element?(view, "#audio-prev-button[disabled]")
      refute has_element?(view, "#audio-next-button[disabled]")
      refute has_element?(view, "#audio-prev-10-button[disabled]")
      refute has_element?(view, "#audio-next-10-button[disabled]")
      refute view |> element("#audio-prev-10-button") |> render() =~ ">10<"
      refute view |> element("#audio-next-10-button") |> render() =~ ">10<"

      assert has_element?(view, "#audio-progress[aria-label='Seek by word']")
      refute has_element?(view, "#audio-progress[disabled]")

      assert view |> element("#audio-chapter-label") |> render() =~ "Chapter 1/1"
      assert has_element?(view, "#audio-word-label")
      assert view |> element("#audio-word-current") |> render() =~ "1"
      assert view |> element("#audio-word-total") |> render() =~ "2"
      assert view |> element("#audio-current-word") |> render() =~ "早上"

      refute has_element?(view, "#audio-time-current")
      refute has_element?(view, "#audio-time-total")
      refute has_element?(view, "#audio-sentence-label")

      # Sentence and token timings are chapter-absolute (nonzero sentence offsets).
      assert has_element?(
               view,
               "#sentence-#{sentence_one.id}[data-start-ms='1000'][data-end-ms='2500']"
             )

      assert has_element?(
               view,
               "#sentence-#{sentence_two.id}[data-start-ms='2500'][data-end-ms='4000']"
             )

      assert has_element?(
               view,
               "#token-#{token_one.id}[data-token-id='#{token_one.id}'][data-start-ms='1000'][data-end-ms='1600'][data-word-index='1'][data-sentence-id='#{sentence_one.id}']"
             )

      assert has_element?(
               view,
               "#token-#{token_two.id}[data-token-id='#{token_two.id}'][data-start-ms='2600'][data-end-ms='3000'][data-word-index='2'][data-sentence-id='#{sentence_two.id}']"
             )

      # Play/pause toggles state and persists reading progress.
      view |> element("#audio-play-button") |> render_click()
      assert has_element?(view, "#audio-player[data-playing='true']")

      assert Library.get_user_story_progress(user.id, story.id).sentence_id == sentence_one.id

      # Clicking a sentence seeks within the single chapter audio and plays it.
      view |> element("#sentence-#{sentence_two.id}") |> render_click()

      assert has_element?(
               view,
               "#audio-player[data-audio-url^='/uploads/audio/chapter-one.mp3?'][data-playing='true'][data-seek-ms='2500'][data-seek-request='1']"
             )

      assert has_element?(view, "#sentence-#{sentence_two.id}[data-current='true']")
      assert has_element?(view, "#reader-audio[src^='/uploads/audio/chapter-one.mp3?']")
      assert view |> element("#audio-word-current") |> render() =~ "2"
      assert view |> element("#audio-current-word") |> render() =~ "吃"

      assert Library.get_user_story_progress(user.id, story.id).sentence_id == sentence_two.id

      view |> element("#sentence-#{sentence_one.id}") |> render_click()

      assert has_element?(
               view,
               "#audio-player[data-playing='true'][data-seek-ms='1000'][data-seek-request='2']"
             )

      assert view |> element("#audio-word-current") |> render() =~ "1"
      assert Library.get_user_story_progress(user.id, story.id).sentence_id == sentence_one.id
    end

    test "computes sentence end fallback and excludes untimed tokens from the word timeline", %{
      conn: conn
    } do
      story = published_story()

      chapter =
        chapter_fixture(story, %{
          audio_url: "audio/chapter-fallback.mp3",
          audio_duration_ms: 3000
        })

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "你好世界",
          audio_start_ms: 1000,
          audio_end_ms: nil
        })

      timed_one =
        token_fixture(sentence, %{
          position: 0,
          surface: "你好",
          char_start: 0,
          char_end: 2,
          start_ms: 0,
          end_ms: 400
        })

      untimed =
        token_fixture(sentence, %{
          position: 1,
          surface: "世",
          char_start: 2,
          char_end: 3,
          start_ms: nil,
          end_ms: nil
        })

      timed_two =
        token_fixture(sentence, %{
          position: 2,
          surface: "界",
          char_start: 3,
          char_end: 4,
          start_ms: 500,
          end_ms: 900
        })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#sentence-#{sentence.id}[data-start-ms='1000'][data-end-ms='1900']"
             )

      assert has_element?(
               view,
               "#token-#{timed_one.id}[data-start-ms='1000'][data-end-ms='1400'][data-word-index='1']"
             )

      assert has_element?(
               view,
               "#token-#{timed_two.id}[data-start-ms='1500'][data-end-ms='1900'][data-word-index='2']"
             )

      refute has_element?(view, "#token-#{untimed.id}[data-start-ms]")
      refute has_element?(view, "#token-#{untimed.id}[data-end-ms]")
      refute has_element?(view, "#token-#{untimed.id}[data-word-index]")

      assert view |> element("#audio-word-total") |> render() =~ "2"

      assert has_element?(
               view,
               "#audio-player[data-audio-url^='/uploads/audio/chapter-fallback.mp3?'][data-duration-ms='3000']"
             )
    end

    test "handles missing chapter audio with disabled controls and a message even when sentence clips exist",
         %{conn: conn} do
      story = published_story()
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "没有声音。",
          en_text: "No sound.",
          audio_url: "audio/sentence-only.mp3",
          audio_start_ms: 0,
          audio_end_ms: 300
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

      assert has_element?(
               view,
               "#audio-missing",
               "Audio isn't available for this chapter."
             )

      assert has_element?(
               view,
               "#audio-player[data-has-audio='false'][data-audio-url='']"
             )

      assert has_element?(view, "#audio-play-button[disabled]")
      assert has_element?(view, "#audio-prev-button[disabled]")
      assert has_element?(view, "#audio-next-button[disabled]")
      assert has_element?(view, "#audio-prev-10-button[disabled]")
      assert has_element?(view, "#audio-next-10-button[disabled]")
      assert has_element?(view, "#audio-progress[disabled]")
      refute has_element?(view, "#reader-audio[src]")

      # toggle_play and play_sentence are no-ops without chapter audio.
      view |> render_hook("toggle_play", %{})
      assert has_element?(view, "#audio-player[data-playing='false']")

      view |> element("#sentence-#{sentence.id}") |> render_click()
      assert has_element?(view, "#audio-player[data-playing='false']")
    end

    test "handles a chapter with no timed tokens with zero words and disabled word controls", %{
      conn: conn
    } do
      story = published_story()

      chapter =
        chapter_fixture(story, %{
          audio_url: "audio/no-timings.mp3",
          audio_duration_ms: 1000
        })

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "你好。",
          audio_start_ms: 0,
          audio_end_ms: 1000
        })

      token =
        token_fixture(sentence, %{
          position: 0,
          surface: "你好",
          char_start: 0,
          char_end: 2,
          start_ms: nil,
          end_ms: nil
        })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#audio-player[data-has-audio='true'][data-audio-url^='/uploads/audio/no-timings.mp3?']"
             )

      assert view |> element("#audio-word-current") |> render() =~ "0"
      assert view |> element("#audio-word-total") |> render() =~ "0"
      assert view |> element("#audio-current-word") |> render() =~ "—"
      refute has_element?(view, "#audio-play-button[disabled]")
      assert has_element?(view, "#audio-prev-button[disabled]")
      assert has_element?(view, "#audio-next-button[disabled]")
      assert has_element?(view, "#audio-prev-10-button[disabled]")
      assert has_element?(view, "#audio-next-10-button[disabled]")
      assert has_element?(view, "#audio-progress[disabled]")
      refute has_element?(view, "#token-#{token.id}[data-start-ms]")
      refute has_element?(view, "#token-#{token.id}[data-word-index]")
    end

    test "audio_ended auto-advances to the next chapter, ignores stale chapters, and stops at the last chapter",
         %{conn: conn} do
      user = user_fixture()
      story = published_story()

      chapter_one =
        chapter_fixture(story, %{
          title_en: "First",
          audio_url: "audio/c1.mp3",
          audio_duration_ms: 2000
        })

      chapter_two =
        chapter_fixture(story, %{
          title_en: "Second",
          audio_url: "audio/c2.mp3",
          audio_duration_ms: 3000
        })

      sentence_one =
        sentence_fixture(chapter_one, %{
          zh_text: "第一句。",
          audio_start_ms: 0,
          audio_end_ms: 2000
        })

      sentence_two =
        sentence_fixture(chapter_two, %{
          zh_text: "第二句。",
          audio_start_ms: 500,
          audio_end_ms: 1500
        })

      sentence_three =
        sentence_fixture(chapter_two, %{
          zh_text: "第三句。",
          audio_start_ms: 1500,
          audio_end_ms: 3000
        })

      token_fixture(sentence_one, %{
        position: 0,
        surface: "第一",
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 500
      })

      token_two =
        token_fixture(sentence_two, %{
          position: 0,
          surface: "第二",
          char_start: 0,
          char_end: 2,
          start_ms: 0,
          end_ms: 400
        })

      token_three =
        token_fixture(sentence_three, %{
          position: 0,
          surface: "第三",
          char_start: 0,
          char_end: 2,
          start_ms: 100,
          end_ms: 600
        })

      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: false})
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      view |> element("#audio-play-button") |> render_click()

      assert has_element?(
               view,
               "#audio-player[data-playing='true'][data-audio-url^='/uploads/audio/c1.mp3?']"
             )

      # Stale chapter end events are ignored.
      view |> render_hook("audio_ended", %{"chapter_id" => to_string(chapter_two.id)})

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_one.id}'][data-playing='true']"
             )

      # End of chapter 1 auto-advances to chapter 2 and keeps playing from the start.
      view |> render_hook("audio_ended", %{"chapter_id" => to_string(chapter_one.id)})

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_two.id}'][data-chapter-index='1'][data-audio-url^='/uploads/audio/c2.mp3?'][data-playing='true'][data-seek-ms='0']"
             )

      assert has_element?(view, "#reader-audio[src^='/uploads/audio/c2.mp3?']")
      assert has_element?(view, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
      assert has_element?(view, "#sentence-#{sentence_two.id}[data-current='true']")
      refute has_element?(view, "#sentence-#{sentence_one.id}")

      assert has_element?(
               view,
               "#token-#{token_two.id}[data-start-ms='500'][data-end-ms='900'][data-word-index='1']"
             )

      assert view |> element("#audio-word-total") |> render() =~ "2"
      assert view |> element("#audio-word-current") |> render() =~ "1"

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_two.id
      assert progress.sentence_id == sentence_two.id
      assert progress.percent_complete == 66.7

      # End of the last chapter stops playback and persists 100% completion.
      view |> render_hook("audio_ended", %{"chapter_id" => to_string(chapter_two.id)})

      assert has_element?(
               view,
               "#audio-player[data-playing='false'][data-chapter-id='#{chapter_two.id}']"
             )

      assert has_element?(view, "#sentence-#{sentence_three.id}[data-current='true']")

      assert has_element?(
               view,
               "#token-#{token_three.id}[data-start-ms='1600'][data-end-ms='2100'][data-word-index='2']"
             )

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_two.id
      assert progress.sentence_id == sentence_three.id
      assert progress.percent_complete == 100.0
      assert %DateTime{} = progress.completed_at

      # Stale chapter events are still ignored after moving on.
      view |> render_hook("audio_ended", %{"chapter_id" => to_string(chapter_one.id)})

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_two.id}'][data-playing='false']"
             )
    end

    test "sentence_changed updates current sentence and progress without reloading chapter audio",
         %{
           conn: conn
         } do
      user = user_fixture()
      story = published_story()

      chapter =
        chapter_fixture(story, %{
          audio_url: "audio/chapter-sync.mp3",
          audio_duration_ms: 3000
        })

      sentence_one =
        sentence_fixture(chapter, %{
          zh_text: "第一句。",
          audio_start_ms: 0,
          audio_end_ms: 1500
        })

      sentence_two =
        sentence_fixture(chapter, %{
          zh_text: "第二句。",
          audio_start_ms: 1500,
          audio_end_ms: 3000
        })

      token_fixture(sentence_one, %{
        position: 0,
        surface: "第一",
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 500
      })

      token_fixture(sentence_two, %{
        position: 0,
        surface: "第二",
        char_start: 0,
        char_end: 2,
        start_ms: 0,
        end_ms: 500
      })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      view |> element("#audio-play-button") |> render_click()

      assert has_element?(
               view,
               "#audio-player[data-audio-url^='/uploads/audio/chapter-sync.mp3?'][data-playing='true'][data-seek-ms='0'][data-seek-request='0']"
             )

      view
      |> render_hook("sentence_changed", %{
        "chapter_id" => to_string(chapter.id),
        "sentence_id" => to_string(sentence_two.id)
      })

      assert has_element?(view, "#sentence-#{sentence_two.id}[data-current='true']")
      refute has_element?(view, "#sentence-#{sentence_one.id}[data-current='true']")
      assert has_element?(view, "#reader-page[data-sentence-id='#{sentence_two.id}']")

      assert has_element?(
               view,
               "#audio-player[data-audio-url^='/uploads/audio/chapter-sync.mp3?'][data-playing='true'][data-seek-ms='0'][data-seek-request='0']"
             )

      assert has_element?(view, "#reader-audio[src^='/uploads/audio/chapter-sync.mp3?']")
      assert view |> element("#audio-word-current") |> render() =~ "2"

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter.id
      assert progress.sentence_id == sentence_two.id
      assert progress.percent_complete == 100.0

      # Stale chapter sentence_changed events are ignored.
      view
      |> render_hook("sentence_changed", %{
        "chapter_id" => "999999",
        "sentence_id" => to_string(sentence_one.id)
      })

      assert has_element?(view, "#sentence-#{sentence_two.id}[data-current='true']")
      assert Library.get_user_story_progress(user.id, story.id).sentence_id == sentence_two.id
    end
  end

  describe "continuous reading" do
    test "defaults to whole-story reading and toggles/persists from the reader settings sheet",
         %{conn: conn} do
      user = user_fixture()

      %{
        story: story,
        chapter_one: chapter_one,
        chapter_two: chapter_two,
        sentence_one: sentence_one,
        sentence_two: sentence_two
      } = two_chapter_story()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-page[data-continuous-reading='true']")
      assert has_element?(view, "#sentence-#{sentence_one.id}")
      assert has_element?(view, "#sentence-#{sentence_two.id}")
      assert has_element?(view, "#reader-chapter-#{chapter_one.id}")
      assert has_element?(view, "#reader-chapter-#{chapter_two.id}")
      refute has_element?(view, "#chapter-tabs")

      view |> element("#reader-settings-button") |> render_click()

      assert has_element?(view, "#continuous-reading-toggle[aria-checked='true']")
      view |> element("#continuous-reading-toggle") |> render_click()

      assert has_element?(view, "#reader-page[data-continuous-reading='false']")
      assert Settings.get_user_settings(user.id).continuous_reading == false
      assert has_element?(view, "#continuous-reading-toggle[aria-checked='false']")
      assert has_element?(view, "#sentence-#{sentence_one.id}")
      refute has_element?(view, "#sentence-#{sentence_two.id}")
      assert has_element?(view, "#chapter-tabs")

      view |> element("#continuous-reading-toggle") |> render_click()

      assert has_element?(view, "#reader-page[data-continuous-reading='true']")
      assert Settings.get_user_settings(user.id).continuous_reading == true
      assert has_element?(view, "#continuous-reading-toggle[aria-checked='true']")

      assert has_element?(view, "#sentence-#{sentence_one.id}")
      assert has_element?(view, "#sentence-#{sentence_two.id}")
      assert has_element?(view, "#reader-chapter-#{chapter_one.id}")
      assert has_element?(view, "#reader-chapter-#{chapter_two.id}")
      assert has_element?(view, "#reader-chapter-title-#{chapter_one.id}", "第一章")
      assert has_element?(view, "#reader-chapter-title-#{chapter_two.id}", "第二章")
      refute has_element?(view, "#chapter-tabs")
      refute has_element?(view, "#chapter-prev-button")
      refute has_element?(view, "#chapter-next-button")

      view |> element("#reader-settings-close") |> render_click()

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_one.id}'][data-audio-url^='/uploads/audio/stream-1.mp3?']"
             )

      # Clicking a sentence in a later chapter switches the audio and keeps the whole story visible.
      view |> element("#sentence-#{sentence_two.id}") |> render_click()

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_two.id}'][data-audio-url^='/uploads/audio/stream-2.mp3?'][data-playing='true'][data-seek-ms='500']"
             )

      assert has_element?(view, "#sentence-#{sentence_two.id}[data-current='true']")
      assert has_element?(view, "#sentence-#{sentence_one.id}")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_two.id
      assert progress.sentence_id == sentence_two.id
    end

    test "audio runs through chapters on the same page and stops at the end", %{conn: conn} do
      user = user_fixture()

      %{
        story: story,
        chapter_one: chapter_one,
        chapter_two: chapter_two,
        sentence_one: sentence_one,
        sentence_two: sentence_two
      } = two_chapter_story()

      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: true})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-page[data-continuous-reading='true']")
      assert has_element?(view, "#sentence-#{sentence_one.id}")
      assert has_element?(view, "#sentence-#{sentence_two.id}")

      view |> element("#audio-play-button") |> render_click()

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_one.id}'][data-playing='true']"
             )

      view |> render_hook("audio_ended", %{"chapter_id" => to_string(chapter_one.id)})

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_two.id}'][data-audio-url^='/uploads/audio/stream-2.mp3?'][data-chapter-index='1'][data-playing='true'][data-seek-ms='0']"
             )

      assert has_element?(view, "#sentence-#{sentence_two.id}[data-current='true']")
      assert has_element?(view, "#sentence-#{sentence_one.id}")
      assert has_element?(view, "#reader-chapter-#{chapter_one.id}")
      assert has_element?(view, "#reader-chapter-#{chapter_two.id}")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_two.id
      assert progress.sentence_id == sentence_two.id

      view |> render_hook("audio_ended", %{"chapter_id" => to_string(chapter_two.id)})

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_two.id}'][data-playing='false']"
             )

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.sentence_id == sentence_two.id
      assert progress.percent_complete == 100.0
      assert %DateTime{} = progress.completed_at
    end

    test "guests default to whole-story reading and can toggle it for the session without persisting",
         %{conn: conn} do
      %{story: story, sentence_two: sentence_two} = two_chapter_story()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-page[data-continuous-reading='true']")
      assert has_element?(view, "#sentence-#{sentence_two.id}")
      refute has_element?(view, "#chapter-tabs")

      view |> element("#reader-settings-button") |> render_click()
      assert has_element?(view, "#continuous-reading-toggle[aria-checked='true']")

      view |> element("#continuous-reading-toggle") |> render_click()

      assert has_element?(view, "#reader-page[data-continuous-reading='false']")
      assert has_element?(view, "#continuous-reading-toggle[aria-checked='false']")
      refute has_element?(view, "#sentence-#{sentence_two.id}")
      assert has_element?(view, "#chapter-tabs")

      view |> element("#continuous-reading-toggle") |> render_click()

      assert has_element?(view, "#reader-page[data-continuous-reading='true']")
      assert has_element?(view, "#continuous-reading-toggle[aria-checked='true']")
      assert has_element?(view, "#sentence-#{sentence_two.id}")
      refute has_element?(view, "#chapter-tabs")
      assert Repo.aggregate(UserSettings, :count, :id) == 0
    end

    test "word stepping crosses chapter boundaries in whole-story mode", %{conn: conn} do
      user = user_fixture()

      %{
        story: story,
        chapter_one: chapter_one,
        chapter_two: chapter_two,
        sentence_one: sentence_one,
        sentence_two: sentence_two
      } = two_chapter_story()

      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: true})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(
               view,
               "#audio-player[data-continuous-reading='true'][data-can-step-prev='false'][data-can-step-next='true']"
             )

      view |> element("#audio-play-button") |> render_click()

      view
      |> render_hook("step_words_across_chapters", %{
        "chapter_id" => to_string(chapter_one.id),
        "index" => 0,
        "delta" => 10
      })

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_two.id}'][data-chapter-index='1'][data-playing='true'][data-seek-ms='500'][data-seek-request='1'][data-continuous-reading='true'][data-can-step-prev='true'][data-can-step-next='false']"
             )

      assert has_element?(view, "#sentence-#{sentence_two.id}[data-current='true']")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_two.id
      assert progress.sentence_id == sentence_two.id

      view
      |> render_hook("step_words_across_chapters", %{
        "chapter_id" => to_string(chapter_two.id),
        "index" => 0,
        "delta" => -10
      })

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_one.id}'][data-chapter-index='0'][data-playing='true'][data-seek-ms='0'][data-seek-request='2'][data-continuous-reading='true'][data-can-step-prev='false'][data-can-step-next='true']"
             )

      assert has_element?(view, "#sentence-#{sentence_one.id}[data-current='true']")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_one.id
      assert progress.sentence_id == sentence_one.id
    end

    test "line stepping crosses chapter boundaries in whole-story mode", %{conn: conn} do
      user = user_fixture()

      %{
        story: story,
        chapter_one: chapter_one,
        chapter_two: chapter_two,
        sentence_one: sentence_one,
        sentence_two: sentence_two
      } = two_chapter_story()

      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: true})

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      view |> element("#audio-play-button") |> render_click()

      view
      |> render_hook("step_lines_across_chapters", %{
        "chapter_id" => to_string(chapter_one.id),
        "direction" => 1
      })

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_two.id}'][data-chapter-index='1'][data-playing='true'][data-seek-ms='500'][data-seek-request='1']"
             )

      assert has_element?(view, "#sentence-#{sentence_two.id}[data-current='true']")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_two.id
      assert progress.sentence_id == sentence_two.id

      view
      |> render_hook("step_lines_across_chapters", %{
        "chapter_id" => to_string(chapter_two.id),
        "direction" => -1
      })

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_one.id}'][data-chapter-index='0'][data-playing='true'][data-seek-ms='0'][data-seek-request='2']"
             )

      assert has_element?(view, "#sentence-#{sentence_one.id}[data-current='true']")

      progress = Library.get_user_story_progress(user.id, story.id)
      assert progress.chapter_id == chapter_one.id
      assert progress.sentence_id == sentence_one.id
    end

    test "ignores cross-chapter step events when whole-story mode is off or the chapter is stale",
         %{conn: conn} do
      user = user_fixture()

      %{
        story: story,
        chapter_one: chapter_one,
        chapter_two: chapter_two
      } = two_chapter_story()

      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: false})
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      view
      |> render_hook("step_words_across_chapters", %{
        "chapter_id" => to_string(chapter_one.id),
        "index" => 0,
        "delta" => 10
      })

      view
      |> render_hook("step_lines_across_chapters", %{
        "chapter_id" => to_string(chapter_one.id),
        "direction" => 1
      })

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_one.id}'][data-chapter-index='0']"
             )

      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: true})
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      view
      |> render_hook("step_words_across_chapters", %{
        "chapter_id" => to_string(chapter_two.id),
        "index" => 0,
        "delta" => 10
      })

      view
      |> render_hook("step_lines_across_chapters", %{
        "chapter_id" => to_string(chapter_two.id),
        "direction" => 1
      })

      assert has_element?(
               view,
               "#audio-player[data-chapter-id='#{chapter_one.id}'][data-chapter-index='0']"
             )
    end
  end

  describe "hover dictionary" do
    test "token click patches ?word=, reload restores the sheet, and back/forward follows the URL",
         %{
           conn: conn
         } do
      %{story: story, entry1: entry1, token1: token1, token2: token2} = basic_story()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-page[phx-hook='HoverDictionary']")
      assert has_element?(view, "#token-#{token1.id}[data-card-key='e#{entry1.id}|你好|nǐ hǎo']")

      view |> element("#token-#{token1.id}") |> render_click()
      assert_patch(view, "/stories/#{story.id}?word=#{token1.id}")

      assert has_element?(view, "#word-sheet")
      assert view |> element("#word-sheet-surface") |> render() =~ "你好"

      {:ok, reloaded, _html} = live(conn, ~p"/stories/#{story.id}?word=#{token1.id}")
      assert has_element?(reloaded, "#word-sheet")
      assert reloaded |> element("#word-sheet-surface") |> render() =~ "你好"

      reloaded |> element("#word-sheet-close") |> render_click()
      assert_patch(reloaded, "/stories/#{story.id}")
      refute has_element?(reloaded, "#word-sheet")

      # Browser back/forward style live patches restore/clear the sheet.
      render_patch(view, "/stories/#{story.id}")
      refute has_element?(view, "#word-sheet")

      render_patch(view, "/stories/#{story.id}?word=#{token2.id}")
      assert has_element?(view, "#word-sheet")
      assert view |> element("#word-sheet-surface") |> render() =~ "世界"
    end

    test "canonicalizes invalid or unknown word params back to the story URL", %{conn: conn} do
      %{story: story} = basic_story()
      canonical = "/stories/#{story.id}"

      # An invalid param on the initial request canonicalizes via redirect.
      assert {:error, {:live_redirect, %{to: ^canonical}}} =
               live(conn, ~p"/stories/#{story.id}?word=bogus")

      assert {:error, {:live_redirect, %{to: ^canonical}}} =
               live(conn, ~p"/stories/#{story.id}?word=999999")

      # An invalid param on a live patch canonicalizes back to the story URL.
      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      render_patch(view, "/stories/#{story.id}?word=bogus")
      refute has_element?(view, "#word-sheet")
      assert_patch(view, canonical)
    end

    test "renders hidden hover cards with definitions and character breakdown", %{
      conn: conn
    } do
      %{story: story, entry1: entry1, entry2: entry2} = basic_story()
      seed_breakdown_cedict_entries()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      card_selector = "#dictionary-card-store [data-dictionary-card='e#{entry1.id}|你好|nǐ hǎo']"

      assert has_element?(view, card_selector)
      assert has_element?(view, card_selector <> " [data-character-breakdown]")
      assert has_element?(view, card_selector <> " [data-breakdown-char='你']")
      assert has_element?(view, card_selector <> " [data-breakdown-char='好']")
      assert has_element?(view, card_selector <> " [data-component-meaning]")

      assert has_element?(
               view,
               "#dictionary-card-store [data-dictionary-card='e#{entry2.id}|世界|shì jiè']"
             )

      card_html = view |> element(card_selector) |> render()
      assert card_html =~ "你好"
      assert card_html =~ "nǐ hǎo"
      assert card_html =~ "hello"
      assert card_html =~ "you"
      assert card_html =~ "good"
      assert card_html =~ "Radical"
      assert card_html =~ "woman"
      assert card_html =~ "son"
    end

    test "word sheet includes character and component breakdown", %{conn: conn} do
      %{story: story, token1: token1} = basic_story()
      seed_breakdown_cedict_entries()

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}?word=#{token1.id}")

      assert has_element?(view, "#word-sheet [data-word-sheet-scroll]")
      assert has_element?(view, "#word-sheet-breakdown[data-character-breakdown='true']")
      assert has_element?(view, "#word-sheet-char-0[data-breakdown-char='你']")
      assert has_element?(view, "#word-sheet-char-1[data-breakdown-char='好']")
      assert has_element?(view, "#word-sheet-breakdown [data-component-meaning]")
      assert has_element?(view, "#word-sheet #word-sheet-close")
      refute has_element?(view, "[data-word-sheet-scroll] #word-sheet-close")

      breakdown = view |> element("#word-sheet-breakdown") |> render()
      assert breakdown =~ "nǐ"
      assert breakdown =~ "hǎo"
      assert breakdown =~ "you"
      assert breakdown =~ "good"
      assert breakdown =~ "Radical"
      assert breakdown =~ "女"
      assert breakdown =~ "子"
      assert breakdown =~ "woman"
      assert breakdown =~ "son"
    end

    test "hover cards exist for tokens without a dictionary entry", %{conn: conn} do
      story = published_story()
      chapter = chapter_fixture(story)
      sentence = sentence_fixture(chapter, %{zh_text: "你好"})

      token =
        token_fixture(sentence, %{
          position: 0,
          surface: "你好",
          pinyin: "nǐ hǎo",
          char_start: 0,
          char_end: 2
        })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(view, "#token-#{token.id}[data-card-key='s|你好|nǐ hǎo']")

      assert has_element?(
               view,
               "#dictionary-card-store [data-dictionary-card='s|你好|nǐ hǎo']"
             )

      card_html =
        view
        |> element("#dictionary-card-store [data-dictionary-card='s|你好|nǐ hǎo']")
        |> render()

      assert card_html =~ "No definition available."

      view |> element("#token-#{token.id}") |> render_click()
      assert has_element?(view, "#word-sheet-no-definition")
    end

    test "hover cards reflect word status changes", %{conn: conn} do
      user = user_fixture()
      %{story: story, entry1: entry1, token1: token1} = basic_story()
      seed_breakdown_cedict_entries()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")
      card_selector = "#dictionary-card-store [data-dictionary-card='e#{entry1.id}|你好|nǐ hǎo']"

      refute has_element?(view, card_selector <> " [data-word-status='known']")

      view |> element("#token-#{token1.id}") |> render_click()
      view |> element("#mark-known-button") |> render_click()

      assert has_element?(view, card_selector <> " [data-word-status='known']")
    end

    test "hover cards refresh when async definitions arrive", %{conn: conn} do
      %{story: story, entry1: entry1} = basic_story()
      {:ok, _} = Vocabulary.update_dictionary_entry(entry1, %{definitions: []})
      entry = Vocabulary.get_dictionary_entry!(entry1.id)

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")
      card_selector = "#dictionary-card-store [data-dictionary-card='e#{entry.id}|你好|nǐ hǎo']"

      refute view |> element(card_selector) |> render() =~ "hello fresh"

      {:ok, _} = Vocabulary.update_dictionary_entry(entry, %{definitions: ["hello fresh"]})
      assert :ok = WordLookup.broadcast_updated([entry.id])
      _ = :sys.get_state(view.pid)

      assert view |> element(card_selector) |> render() =~ "hello fresh"
    end

    test "broadcasts for character dictionary dependencies refresh hover cards", %{conn: conn} do
      story = published_story()
      chapter = chapter_fixture(story)

      word_entry =
        dictionary_entry_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          hsk_level: 1
        })

      char_entry =
        dictionary_entry_fixture(%{
          simplified: "好",
          pinyin: "",
          definitions: [],
          hsk_level: 3
        })

      cedict_entry_fixture(%{
        traditional: "好",
        simplified: "好",
        pinyin: "hǎo",
        pinyin_numbered: "hao3",
        definitions: ["cedict good"]
      })

      sentence = sentence_fixture(chapter, %{zh_text: "你好"})

      token_fixture(sentence, %{
        position: 0,
        surface: "你好",
        pinyin: "nǐ hǎo",
        dictionary_entry_id: word_entry.id,
        hsk_level: 1,
        char_start: 0,
        char_end: 2
      })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      card_selector =
        "#dictionary-card-store [data-dictionary-card='e#{word_entry.id}|你好|nǐ hǎo']"

      assert view |> element(card_selector) |> render() =~ "cedict good"

      {:ok, _} =
        Vocabulary.update_dictionary_entry(char_entry, %{
          pinyin: "hǎo",
          definitions: ["fresh meaning"]
        })

      assert :ok = WordLookup.broadcast_updated([char_entry.id])
      _ = :sys.get_state(view.pid)

      card_html = view |> element(card_selector) |> render()
      assert card_html =~ "fresh meaning"
      assert card_html =~ "HSK 3"
      refute card_html =~ "cedict good"
    end

    test "definition broadcasts refresh an open sheet for a non-rendered chapter token", %{
      conn: conn
    } do
      story = published_story()
      chapter_one = chapter_fixture(story, %{title_zh: "第一章"})
      chapter_two = chapter_fixture(story, %{title_zh: "第二章"})

      entry =
        dictionary_entry_fixture(%{
          simplified: "世界",
          pinyin: "shì jiè",
          definitions: ["old world"],
          hsk_level: 1
        })

      sentence_one = sentence_fixture(chapter_one, %{zh_text: "你好"})

      token_fixture(sentence_one, %{
        position: 0,
        surface: "你好",
        pinyin: "nǐ hǎo",
        char_start: 0,
        char_end: 2
      })

      sentence_two = sentence_fixture(chapter_two, %{zh_text: "世界"})

      token_two =
        token_fixture(sentence_two, %{
          position: 0,
          surface: "世界",
          pinyin: "shì jiè",
          dictionary_entry_id: entry.id,
          hsk_level: 1,
          char_start: 0,
          char_end: 2
        })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}?word=#{token_two.id}")

      assert view |> element("#word-sheet-definitions") |> render() =~ "old world"

      view |> element("#reader-settings-button") |> render_click()
      view |> element("#continuous-reading-toggle") |> render_click()

      refute has_element?(view, "#sentence-#{sentence_two.id}")
      assert has_element?(view, "#word-sheet")

      {:ok, _} =
        Vocabulary.update_dictionary_entry(entry, %{definitions: ["new world"]})

      assert :ok = WordLookup.broadcast_updated([entry.id])
      _ = :sys.get_state(view.pid)

      assert view |> element("#word-sheet-definitions") |> render() =~ "new world"
    end

    test "reloading a ?word= link queues missing definition lookup", %{conn: conn} do
      %{story: story, entry1: entry1, token1: token1} = basic_story()
      {:ok, _} = Vocabulary.update_dictionary_entry(entry1, %{definitions: []})

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}?word=#{token1.id}")

      assert has_element?(view, "#word-sheet")
      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert job.args["entry_ids"] == [entry1.id]
    end

    test "multi-chapter ?word= deep links switch to the token's chapter", %{conn: conn} do
      user = user_fixture()
      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: false})

      %{
        story: story,
        chapter_two: chapter_two,
        sentence_two: sentence_two,
        token_two: token_two
      } = two_chapter_story()

      {:ok, view, _html} =
        conn
        |> log_in_user(user)
        |> live(~p"/stories/#{story.id}?word=#{token_two.id}")

      assert has_element?(view, "#word-sheet")
      assert view |> element("#word-sheet-surface") |> render() =~ "第二"
      assert has_element?(view, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
      assert has_element?(view, "#sentence-#{sentence_two.id}")
    end

    test "navigating to another chapter clears ?word=", %{conn: conn} do
      user = user_fixture()
      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: false})
      %{story: story, chapter_two: chapter_two, token_one: token_one} = two_chapter_story()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      view |> element("#token-#{token_one.id}") |> render_click()
      assert_patch(view, "/stories/#{story.id}?word=#{token_one.id}")
      assert has_element?(view, "#word-sheet")

      view |> element("#chapter-next-button") |> render_click()
      assert_patch(view, "/stories/#{story.id}")
      refute has_element?(view, "#word-sheet")
      assert has_element?(view, "#chapter-tab-#{chapter_two.id}[aria-selected='true']")
    end

    test "word selection and closing preserve the literal /zh route prefix", %{conn: conn} do
      %{story: story, token1: token1} = basic_story()

      {:ok, view, _html} = live(conn, "/zh/stories/#{story.id}")

      view |> element("#token-#{token1.id}") |> render_click()
      assert_patch(view, "/zh/stories/#{story.id}?word=#{token1.id}")
      assert has_element?(view, "#word-sheet")

      view |> element("#word-sheet-close") |> render_click()
      assert_patch(view, "/zh/stories/#{story.id}")
      refute has_element?(view, "#word-sheet")
    end

    test "moving sentences and closing without a selection keep the URL canonical", %{
      conn: conn
    } do
      %{story: story, chapter: chapter, token1: token1} = basic_story()

      second_sentence = sentence_fixture(chapter, %{zh_text: "第二句。"})

      token_fixture(second_sentence, %{
        position: 0,
        surface: "第二",
        char_start: 0,
        char_end: 2
      })

      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      render_hook(view, "select_token", %{"token-id" => "999999"})
      refute has_element?(view, "#word-sheet")

      view |> element("#token-#{token1.id}") |> render_click()
      assert_patch(view, "/stories/#{story.id}?word=#{token1.id}")

      render_hook(view, "next_sentence", %{})
      assert_patch(view, "/stories/#{story.id}")
      refute has_element?(view, "#word-sheet")

      render_hook(view, "close_word_sheet", %{})
      refute has_element?(view, "#word-sheet")
    end

    test "hover card store only contains cards for rendered sentences", %{conn: conn} do
      user = user_fixture()
      {:ok, _} = Settings.update_user_settings(user.id, %{continuous_reading: false})
      %{story: story} = two_chapter_story()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/stories/#{story.id}")

      assert has_element?(view, "#dictionary-card-store [data-dictionary-card='s|第一|nǐ hǎo']")
      refute has_element?(view, "#dictionary-card-store [data-dictionary-card='s|第二|nǐ hǎo']")

      view |> element("#chapter-next-button") |> render_click()

      assert has_element?(view, "#dictionary-card-store [data-dictionary-card='s|第二|nǐ hǎo']")
      refute has_element?(view, "#dictionary-card-store [data-dictionary-card='s|第一|nǐ hǎo']")

      view |> element("#reader-settings-button") |> render_click()
      view |> element("#continuous-reading-toggle") |> render_click()
      view |> element("#reader-settings-close") |> render_click()

      assert has_element?(view, "#dictionary-card-store [data-dictionary-card='s|第一|nǐ hǎo']")
      assert has_element?(view, "#dictionary-card-store [data-dictionary-card='s|第二|nǐ hǎo']")
    end

    defp seed_breakdown_cedict_entries do
      cedict_entry_fixture(%{
        traditional: "你",
        simplified: "你",
        pinyin: "nǐ",
        pinyin_numbered: "ni3",
        definitions: ["you"]
      })

      cedict_entry_fixture(%{
        traditional: "好",
        simplified: "好",
        pinyin: "hǎo",
        pinyin_numbered: "hao3",
        definitions: ["good", "well"]
      })

      cedict_entry_fixture(%{
        traditional: "女",
        simplified: "女",
        pinyin: "nǚ",
        pinyin_numbered: "nv3",
        definitions: ["female", "woman"]
      })

      cedict_entry_fixture(%{
        traditional: "子",
        simplified: "子",
        pinyin: "zǐ",
        pinyin_numbered: "zi3",
        definitions: ["son", "child"]
      })
    end
  end

  describe "theme scope" do
    test "reader page does not override the root html theme with a nested data-theme", %{
      conn: conn
    } do
      %{story: story} = basic_story()
      {:ok, view, _html} = live(conn, ~p"/stories/#{story.id}")

      assert has_element?(view, "#reader-page")
      refute has_element?(view, "#reader-page[data-theme]")
      refute render(view) =~ ~s(data-theme="light")
      refute render(view) =~ ~s(data-theme="dark")
      refute render(view) =~ ~s(data-theme="warm")
    end
  end
end
