defmodule LanguageAppWeb.PracticeLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Practice
  alias LanguageApp.Practice.Assessment
  alias LanguageApp.Practice.Assessment.Fake
  alias LanguageApp.Practice.WordAudio
  alias LanguageApp.Storage.Local

  setup do
    start_supervised!(Fake)
    Fake.reset()
    :ok
  end

  defp entries_for_level_one do
    first =
      dictionary_entry_fixture(%{
        simplified: "你好",
        pinyin: "nǐ hǎo",
        definitions: ["hello", "hi"],
        hsk_level: 1,
        frequency_rank: 1
      })

    second =
      dictionary_entry_fixture(%{
        simplified: "谢谢",
        pinyin: "xiè xie",
        definitions: ["thank you"],
        hsk_level: 1,
        frequency_rank: 2
      })

    %{first: first, second: second}
  end

  defp sentence_with_tokens(attrs \\ %{}) do
    story = story_fixture(%{status: "published", hsk_level: 1})
    chapter = chapter_fixture(story)

    sentence =
      sentence_fixture(
        chapter,
        Map.merge(
          %{
            zh_text: "你好，世界！",
            pinyin: "nǐ hǎo, shì jiè!",
            en_text: "Hello, world!",
            audio_url: "audio/lesson/sentence.mp3"
          },
          Map.new(attrs)
        )
      )

    token_fixture(sentence, %{
      position: 0,
      surface: "你好",
      pinyin: "nǐ hǎo",
      char_start: 0,
      char_end: 2,
      start_ms: 0,
      end_ms: 400
    })

    token_fixture(sentence, %{
      position: 1,
      surface: "世界",
      pinyin: "shì jiè",
      char_start: 3,
      char_end: 5,
      start_ms: 400,
      end_ms: 800
    })

    LanguageApp.Practice.get_practice_sentence(sentence.id)
  end

  defp practice_path(mode, level, item_id, opts \\ []) do
    query =
      [
        mode: mode,
        level: level,
        id: item_id,
        attempt: opts[:attempt],
        details: if(opts[:details], do: "true")
      ]
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    "/practice?" <> query
  end

  defp practice_query(path) do
    path
    |> URI.parse()
    |> Map.get(:query)
    |> Kernel.||("")
    |> URI.decode_query()
  end

  defp element_href(view, selector) do
    html = view |> element(selector) |> render()
    [_, href] = Regex.run(~r/href="([^"]+)"/, html)
    String.replace(href, "&amp;", "&")
  end

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/practice")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture()}
    end

    test "renders the compact one-page practice shell with item card and recorder/chart hooks",
         %{
           conn: conn,
           user: user
         } do
      %{first: first} = entries_for_level_one()

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/practice?level=1")

      assert has_element?(view, "#practice-page[data-mode='words'][data-level='1']")
      assert view |> element("#practice-page") |> render() =~ "overflow-hidden"
      assert has_element?(view, "#nav-practice[href='/practice'][aria-current='page']")
      assert has_element?(view, "#practice-feedback-region")
      assert view |> element("#practice-feedback-region") |> render() =~ "overflow-y-auto"

      # Selection and microphone setup are moved to /practice/setup to save space.
      refute has_element?(view, "#practice-mode-tabs")
      refute has_element?(view, "#practice-level-filters")
      refute has_element?(view, "#practice-mic-select")
      refute has_element?(view, "#practice-mic-level")
      refute has_element?(view, "#practice-item-list")

      setup_href = element_href(view, "#practice-setup-link")
      assert URI.parse(setup_href).path == "/practice/setup"

      assert practice_query(setup_href) == %{
               "mode" => "words",
               "level" => "1",
               "id" => to_string(first.id)
             }

      assert view |> element("#practice-word-hanzi") |> render() =~ "你好"
      assert view |> element("#practice-word-pinyin") |> render() =~ "nǐ hǎo"
      assert view |> element("#practice-word-hsk") |> render() =~ "HSK 1"
      assert view |> element("#practice-word-position") |> render() =~ "1 / 2"
      refute has_element?(view, "#practice-word-definitions")

      assert has_element?(
               view,
               "#practice-recorder[phx-hook='PitchRecorder'][phx-update='ignore'][data-kind='word'][data-target-id='#{first.id}'][data-max-duration-ms='15000'][data-assess-url='/practice/assess']"
             )

      assert has_element?(view, "#practice-record-button[data-state='idle']")
      assert has_element?(view, "#practice-record-idle-content")
      assert has_element?(view, "#practice-record-stop-content[hidden]")
      assert has_element?(view, "#practice-cancel-button[hidden]")
      refute has_element?(view, "#practice-listen-button")
      assert has_element?(view, "#practice-model-audio")
      assert has_element?(view, "#practice-chart[phx-hook='PitchChart'][phx-update='ignore']")

      assert has_element?(
               view,
               "#practice-recorder-context[data-kind='word'][data-target-id='#{first.id}']"
             )

      refute has_element?(view, "#practice-result")
    end

    test "canonicalizes invalid URL params and restores item state on reload", %{
      conn: conn,
      user: user
    } do
      %{first: first, second: second} = entries_for_level_one()

      {:ok, view, _html} =
        conn
        |> log_in_user(user)
        |> live("/practice?mode=bogus&level=99&id=999&attempt=999&details=true")

      # Invalid params are normalized to the canonical words/HSK 1/first-item state.
      assert has_element?(view, "#practice-page[data-mode='words'][data-level='1']")
      assert view |> element("#practice-word-hanzi") |> render() =~ "你好"
      refute has_element?(view, "#practice-result")

      # The canonical URL can be shared/reloaded directly.
      {:ok, canonical_view, _html} =
        conn |> log_in_user(user) |> live(practice_path("words", 1, first.id))

      assert canonical_view |> element("#practice-word-hanzi") |> render() =~ "你好"

      item_path = practice_path("words", 1, second.id)
      {:ok, restored, _html} = conn |> log_in_user(user) |> live(item_path)

      assert restored |> element("#practice-word-hanzi") |> render() =~ "谢谢"
      assert restored |> element("#practice-word-position") |> render() =~ "2 / 2"
    end

    test "shows defs and model audio when enabled", %{conn: conn, user: user} do
      %{first: first} = entries_for_level_one()

      {:ok, _settings} =
        LanguageApp.Settings.update_user_settings(user.id, %{show_english: true})

      {:ok, _contour} =
        Practice.upsert_reference_contour(%{
          target_kind: "word",
          target_key: "dictionary_entry:#{first.id}",
          text: "你好",
          audio_storage_key: "audio/words/nihao.mp3"
        })

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("words", 1, first.id))

      assert view |> element("#practice-word-definitions") |> render() =~ "hello"
      refute has_element?(view, "#practice-listen-button[disabled]")

      src = view |> element("#practice-model-audio") |> render()
      assert src =~ "/uploads/audio/words/nihao.mp3"
    end

    test "word model audio loads asynchronously and is reused from cache", %{
      conn: conn,
      user: user
    } do
      entry = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", hsk_level: 1})
      prefix = "test-live-word-audio-#{System.unique_integer([:positive])}"
      storage_key = "#{prefix}/word-#{entry.id}.mp3"
      parent = self()

      old_config = Application.get_env(:language_app, WordAudio)
      old_key = System.get_env("AZURE_SPEECH_KEY")
      old_region = System.get_env("AZURE_SPEECH_REGION")

      on_exit(fn ->
        restore_env(WordAudio, old_config)
        restore_env_var("AZURE_SPEECH_KEY", old_key)
        restore_env_var("AZURE_SPEECH_REGION", old_region)
        File.rm_rf(Path.join(Local.root(), prefix))
      end)

      plug = fn conn ->
        send(parent, {:azure_request, conn.method, conn.request_path})

        conn
        |> Plug.Conn.put_resp_content_type("audio/mpeg")
        |> Plug.Conn.send_resp(200, :binary.copy("M", 600))
      end

      Application.put_env(:language_app, WordAudio,
        auto_generate: true,
        api_key: "live-azure-key",
        region: "eastasia",
        voice: "zh-CN-XiaoxiaoNeural",
        storage_key: storage_key,
        req_options: [plug: plug]
      )

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("words", 1, entry.id))

      render_async(view)

      assert has_element?(view, "#practice-listen-button:not([disabled])")

      audio_html = view |> element("#practice-model-audio") |> render()
      assert audio_html =~ "/uploads/#{storage_key}"
      assert audio_html =~ "data-playback-speed"

      assert_receive {:azure_request, "POST", "/cognitiveservices/v1"}

      assert Practice.get_reference_contour("word", "dictionary_entry:#{entry.id}").audio_storage_key ==
               storage_key

      # New session for the same word uses the cached contour and does not call Azure again.
      {:ok, view2, _html} =
        build_conn() |> log_in_user(user) |> live(practice_path("words", 1, entry.id))

      assert has_element?(view2, "#practice-listen-button:not([disabled])")
      assert view2 |> element("#practice-model-audio") |> render() =~ "/uploads/#{storage_key}"
      refute_receive {:azure_request, _, _}, 100
    end

    test "word model audio failure hides the Listen button while practice still works", %{
      conn: conn,
      user: user
    } do
      entry = dictionary_entry_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", hsk_level: 1})
      parent = self()

      old_config = Application.get_env(:language_app, WordAudio)

      on_exit(fn -> restore_env(WordAudio, old_config) end)

      plug = fn conn ->
        send(parent, :azure_failed)
        Plug.Conn.send_resp(conn, 503, "unavailable")
      end

      Application.put_env(:language_app, WordAudio,
        auto_generate: true,
        api_key: "live-azure-key",
        region: "eastasia",
        req_options: [plug: plug]
      )

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("words", 1, entry.id))

      render_async(view)

      assert_receive :azure_failed
      refute has_element?(view, "#practice-listen-button")
      assert has_element?(view, "#practice-word-card")
      assert has_element?(view, "#practice-record-button")
    end

    test "next/prev updates the item, patches the URL, and reload restores it", %{
      conn: conn,
      user: user
    } do
      %{first: first, second: second} = entries_for_level_one()

      _level_two =
        dictionary_entry_fixture(%{
          simplified: "学习",
          pinyin: "xué xí",
          definitions: ["to study"],
          hsk_level: 2,
          frequency_rank: 1
        })

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("words", 1, first.id))

      assert view |> element("#practice-word-hanzi") |> render() =~ "你好"

      view |> element("#practice-next-button") |> render_click()
      next_path = assert_patch(view)

      assert practice_query(next_path) == %{
               "mode" => "words",
               "level" => "1",
               "id" => to_string(second.id)
             }

      assert view |> element("#practice-word-hanzi") |> render() =~ "谢谢"
      assert view |> element("#practice-word-position") |> render() =~ "2 / 2"
      assert has_element?(view, "#practice-prev-button:not([disabled])")

      {:ok, restored, _html} = conn |> log_in_user(user) |> live(next_path)
      assert restored |> element("#practice-word-hanzi") |> render() =~ "谢谢"

      restored |> element("#practice-prev-button") |> render_click()
      prev_path = assert_patch(restored)
      assert practice_query(prev_path)["id"] == to_string(first.id)
      assert restored |> element("#practice-word-hanzi") |> render() =~ "你好"

      # Previous at the first item never wraps around to the last item.
      render_hook(restored, "prev_item", %{})
      assert restored |> element("#practice-word-hanzi") |> render() =~ "你好"

      {:ok, empty_view, _html} =
        conn |> log_in_user(user) |> live(practice_path("words", 9, nil))

      assert has_element?(empty_view, "#practice-empty")
      refute has_element?(empty_view, "#practice-word-card")
      summary_html = empty_view |> element("#practice-set-summary") |> render()
      assert summary_html =~ "HSK 9"
      refute summary_html =~ "1/0"
    end

    test "sentence mode renders the compact sentence card, model audio, and recorder attrs", %{
      conn: conn,
      user: user
    } do
      entries_for_level_one()
      sentence = sentence_with_tokens()
      story = sentence.chapter.story

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("sentences", 1, sentence.id))

      assert has_element?(view, "#practice-page[data-mode='sentences']")
      assert has_element?(view, "#practice-sentence-card")
      assert view |> element("#practice-sentence-hanzi") |> render() =~ "你好，世界！"

      assert view |> element("#practice-sentence-pinyin") |> render() =~ "nǐ hǎo"
      refute has_element?(view, "#practice-sentence-english")

      assert view |> element("#practice-sentence-story") |> render() =~ story.title_en
      assert view |> element("#practice-sentence-hsk") |> render() =~ "HSK 1"
      assert view |> element("#practice-sentence-chapter") |> render() =~ "Ch. 1"
      assert view |> element("#practice-sentence-position") |> render() =~ "1 / 1"

      audio_html = view |> element("#practice-model-audio-sentence") |> render()
      assert audio_html =~ "/uploads/audio/lesson/sentence.mp3"
      refute has_element?(view, "#practice-listen-button-sentence[disabled]")

      assert has_element?(
               view,
               "#practice-recorder[data-kind='sentence'][data-target-id='#{sentence.id}'][data-max-duration-ms='30000']"
             )

      assert has_element?(
               view,
               "#practice-recorder-context[data-kind='sentence'][data-target-id='#{sentence.id}'][data-max-duration-ms='30000']"
             )

      assert has_element?(view, "#practice-chart[phx-hook='PitchChart']")
      refute has_element?(view, "#practice-result")
    end

    test "sentence assessment_ready renders compact summary, expandable scrollable details, chart push, and restores from URL",
         %{
           conn: conn,
           user: user
         } do
      sentence = sentence_with_tokens()

      assert {:ok, payload} =
               Practice.assess_sentence(
                 user,
                 sentence,
                 "sentence-audio",
                 "sentence.webm",
                 "audio/webm"
               )

      assert payload.assessable == true

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("sentences", 1, sentence.id))

      view |> render_hook("assessment_ready", %{"attempt_id" => payload.attempt_id})
      result_path = assert_patch(view)

      assert practice_query(result_path) == %{
               "mode" => "sentences",
               "level" => "1",
               "id" => to_string(sentence.id),
               "attempt" => to_string(payload.attempt_id)
             }

      attempt_id = payload.attempt_id

      assert_push_event(view, "pitch_chart", %{
        attempt_id: ^attempt_id,
        spans: [
          %{index: 0, hanzi: "你", policy_outcome: "accepted_variant"},
          %{index: 1},
          %{index: 2},
          %{index: 3}
        ]
      })

      assert has_element?(view, "#practice-result[data-kind='sentence'][data-assessable='true']")
      assert has_element?(view, "#practice-overall-compact")
      assert has_element?(view, "#practice-details-toggle[aria-expanded='false']")
      assert view |> element("#practice-result-details") |> render() =~ "hidden"
      assert has_element?(view, "#practice-result-details.hidden")
      assert view |> element("#practice-score-fluency") |> render() =~ "89"
      assert has_element?(view, "#practice-score-overall")
      assert has_element?(view, "#practice-score-tone")

      assert has_element?(
               view,
               "#practice-char-0[data-outcome='accepted_variant'][data-token-position='0']"
             )

      assert has_element?(view, "#practice-char-1[data-outcome='exact'][data-token-position='0']")
      assert has_element?(view, "#practice-char-2[data-outcome='exact'][data-token-position='1']")
      assert has_element?(view, "#practice-char-3[data-outcome='exact'][data-token-position='1']")
      assert has_element?(view, "#practice-syllable-0")

      chips = view |> element("#practice-sentence-characters") |> render()
      assert chips =~ "你"
      assert chips =~ "好"
      assert chips =~ "世"
      assert chips =~ "界"
      assert chips =~ "，"
      assert chips =~ "！"

      chip0 = view |> element("#practice-char-0") |> render()
      assert chip0 =~ "ní"
      assert chip0 =~ "3→2"
      refute chip0 =~ "rose"

      assert view |> element("#practice-sandhi-note-0") |> render() =~
               "Third-tone sandhi: nǐ hǎo → ní hǎo"

      assert has_element?(view, "#practice-next-sentence-button")
      refute has_element?(view, "#practice-next-word-button")

      # Expanding details updates the URL and makes the feedback region scrollable.
      view |> element("#practice-details-toggle") |> render_click()
      details_path = assert_patch(view)
      assert practice_query(details_path)["details"] == "true"
      assert has_element?(view, "#practice-details-toggle[aria-expanded='true']")
      refute has_element?(view, "#practice-result-details.hidden")
      assert view |> element("#practice-feedback-region") |> render() =~ "overflow-y-auto"

      # Reloading the URL restores the attempt result and expanded details.
      {:ok, restored, _html} = conn |> log_in_user(user) |> live(details_path)
      assert has_element?(restored, "#practice-result[data-kind='sentence']")
      assert has_element?(restored, "#practice-details-toggle[aria-expanded='true']")
      refute has_element?(restored, "#practice-result-details.hidden")

      view |> element("#practice-retry-button") |> render_click()
      retry_path = assert_patch(view)
      refute Map.has_key?(practice_query(retry_path), "attempt")
      refute Map.has_key?(practice_query(retry_path), "details")
      refute has_element?(view, "#practice-result")
    end

    test "sentence next/prev updates the item", %{conn: conn, user: user} do
      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      first =
        sentence_fixture(chapter, %{
          zh_text: "第一句。",
          pinyin: "dì yī jù.",
          en_text: "First sentence."
        })

      second =
        sentence_fixture(chapter, %{
          zh_text: "第二句。",
          pinyin: "dì èr jù.",
          en_text: "Second sentence."
        })

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("sentences", 1, first.id))

      assert view |> element("#practice-sentence-hanzi") |> render() =~ "第一句。"
      view |> element("#practice-next-button") |> render_click()
      next_path = assert_patch(view)
      assert practice_query(next_path)["id"] == to_string(second.id)
      assert view |> element("#practice-sentence-hanzi") |> render() =~ "第二句。"
      assert view |> element("#practice-sentence-position") |> render() =~ "2 / 2"

      view |> element("#practice-prev-button") |> render_click()
      prev_path = assert_patch(view)
      assert practice_query(prev_path)["id"] == to_string(first.id)
      assert view |> element("#practice-sentence-hanzi") |> render() =~ "第一句。"
    end

    test "sentence without audio_url disables listen", %{conn: conn, user: user} do
      sentence =
        sentence_with_tokens(%{audio_url: nil, zh_text: "没有声音。", pinyin: "méi yǒu shēng yīn."})

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("sentences", 1, sentence.id))

      assert has_element?(view, "#practice-listen-button-sentence[disabled]")
      refute view |> element("#practice-model-audio-sentence") |> render() =~ "uploads"
    end

    test "sentence pinyin respects pinyin_mode and show_english settings", %{
      conn: conn,
      user: user
    } do
      sentence = sentence_with_tokens()

      {:ok, _settings} =
        LanguageApp.Settings.update_user_settings(user.id, %{
          pinyin_mode: "off",
          show_english: true
        })

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("sentences", 1, sentence.id))

      refute has_element?(view, "#practice-sentence-pinyin")
      assert view |> element("#practice-sentence-english") |> render() =~ "Hello, world!"
    end

    test "sentence unassessable result shows friendly incomplete_reading copy with no scores", %{
      conn: conn,
      user: user
    } do
      sentence = sentence_with_tokens()

      Fake.set(
        assess: [
          %{
            assessable?: false,
            reason: "incomplete_reading",
            scores: %{
              overall: nil,
              pronunciation: nil,
              initial: nil,
              final: nil,
              tone: nil,
              fluency: nil,
              integrity: nil
            }
          }
        ]
      )

      assert {:ok, payload} =
               Practice.assess_sentence(
                 user,
                 sentence,
                 "sentence-audio",
                 "sentence.webm",
                 "audio/webm"
               )

      assert payload.assessable == false

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("sentences", 1, sentence.id))

      view |> render_hook("assessment_ready", %{"attempt_id" => payload.attempt_id})
      assert_patch(view)

      assert has_element?(view, "#practice-result[data-kind='sentence'][data-assessable='false']")
      assert has_element?(view, "#practice-unassessable-message")
      assert view |> element("#practice-unassessable-copy") |> render() =~ "whole text"
      refute has_element?(view, "#practice-score-overall")
      refute has_element?(view, "#practice-score-fluency")
      refute view |> element("#practice-result") |> render() =~ "rose"
    end

    test "assessment_ready renders the accepted word result compactly, sandhi note, and pushes chart data",
         %{
           conn: conn,
           user: user
         } do
      %{first: first} = entries_for_level_one()

      assert {:ok, payload} =
               Practice.assess_word(user, first, "audio-bytes", "nihao.webm", "audio/webm")

      assert payload.assessable == true

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("words", 1, first.id))

      view |> render_hook("assessment_ready", %{"attempt_id" => payload.attempt_id})
      assert_patch(view)

      attempt_id = payload.attempt_id

      assert_push_event(view, "pitch_chart", %{
        attempt_id: ^attempt_id,
        duration_ms: 1000,
        spans: [%{index: 0, hanzi: "你", policy_outcome: "accepted_variant"} | _]
      })

      assert has_element?(view, "#practice-result[data-assessable='true']")
      assert has_element?(view, "#practice-overall-compact")
      assert has_element?(view, "#practice-details-toggle[aria-expanded='false']")
      assert has_element?(view, "#practice-score-overall")
      assert has_element?(view, "#practice-score-pronunciation")
      assert has_element?(view, "#practice-score-tone")
      assert has_element?(view, "#practice-score-initial")
      assert has_element?(view, "#practice-score-final")
      assert has_element?(view, "#practice-syllable-0[data-outcome='accepted_variant']")
      assert has_element?(view, "#practice-syllable-1[data-outcome='exact']")
      assert has_element?(view, "#practice-sandhi-notes")
      assert has_element?(view, "#practice-tip")
      assert has_element?(view, "#practice-test-mode-notice")

      row = view |> element("#practice-syllable-0") |> render()
      assert row =~ "Accepted"
      assert row =~ "expected 3 → heard 2"
      assert row =~ "Third-tone sandhi accepted"
      refute row =~ "rose"

      assert view |> element("#practice-sandhi-note-0") |> render() =~
               "Third-tone sandhi: nǐ hǎo → ní hǎo"

      assert view |> element("#practice-syllable-chip-1") |> render() =~ "Correct"

      view |> element("#practice-retry-button") |> render_click()
      assert_patch(view)
      refute has_element?(view, "#practice-result")
    end

    test "unassessable result renders a friendly message with no score cards", %{
      conn: conn,
      user: user
    } do
      %{first: first} = entries_for_level_one()
      Fake.set(assess: [Fake.fixture(:unassessable)])

      assert {:ok, payload} =
               Practice.assess_word(user, first, "audio-bytes", "nihao.webm", "audio/webm")

      assert payload.assessable == false

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("words", 1, first.id))

      view |> render_hook("assessment_ready", %{"attempt_id" => payload.attempt_id})
      assert_patch(view)

      assert has_element?(view, "#practice-result[data-assessable='false']")
      assert has_element?(view, "#practice-unassessable-message")
      assert view |> element("#practice-unassessable-copy") |> render() =~ "hear anything"
      refute has_element?(view, "#practice-score-overall")
      refute has_element?(view, "#practice-syllable-0")
      refute view |> element("#practice-result") |> render() =~ "rose"
    end

    test "assessment_ready ignores attempts owned by another user", %{
      conn: conn,
      user: user
    } do
      %{first: first} = entries_for_level_one()
      other_user = user_fixture()

      assert {:ok, payload} =
               Practice.assess_word(other_user, first, "audio-bytes", "nihao.webm", "audio/webm")

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(practice_path("words", 1, first.id))

      view |> render_hook("assessment_ready", %{"attempt_id" => payload.attempt_id})

      refute has_element?(view, "#practice-result")
    end

    test "shows the disabled notice and disables recording when assessment is unavailable", %{
      conn: conn,
      user: user
    } do
      entries_for_level_one()

      original = Application.get_env(:language_app, Assessment)
      original_env = System.get_env("TONEPERFECT_API_KEY")

      on_exit(fn ->
        Application.put_env(:language_app, Assessment, original)

        if original_env do
          System.put_env("TONEPERFECT_API_KEY", original_env)
        else
          System.delete_env("TONEPERFECT_API_KEY")
        end
      end)

      Application.put_env(
        :language_app,
        Assessment,
        Keyword.merge(original, adapter: Assessment.TonePerfect, api_key: nil)
      )

      System.delete_env("TONEPERFECT_API_KEY")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/practice")

      assert has_element?(view, "#practice-disabled-notice")
      assert has_element?(view, "#practice-record-button[disabled]")
      assert has_element?(view, "#practice-word-card")
    end
  end

  defp restore_env(module, nil), do: Application.delete_env(:language_app, module)
  defp restore_env(module, value), do: Application.put_env(:language_app, module, value)

  defp restore_env_var(name, nil), do: System.delete_env(name)
  defp restore_env_var(name, value), do: System.put_env(name, value)
end
