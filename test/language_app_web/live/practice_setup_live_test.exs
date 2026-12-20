defmodule LanguageAppWeb.PracticeSetupLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  defp word_fixture(attrs) do
    dictionary_entry_fixture(
      Map.merge(
        %{
          definitions: ["definition"],
          hsk_level: 1
        },
        Map.new(attrs)
      )
    )
  end

  defp setup_path(mode, level, item_id) do
    query =
      [mode: mode, level: level, id: item_id]
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)
      |> URI.encode_query()

    "/practice/setup?" <> query
  end

  defp path_query(path) do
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
      assert redirected_to(get(conn, ~p"/practice/setup")) == "/users/log-in"
    end
  end

  describe "signed in" do
    setup do
      %{user: user_fixture()}
    end

    test "renders selection, item picker, and microphone setup on the setup page", %{
      conn: conn,
      user: user
    } do
      first =
        word_fixture(%{
          simplified: "你好",
          pinyin: "nǐ hǎo",
          definitions: ["hello"],
          frequency_rank: 1
        })

      second =
        word_fixture(%{
          simplified: "谢谢",
          pinyin: "xiè xie",
          definitions: ["thank you"],
          frequency_rank: 2
        })

      {:ok, view, _html} =
        conn
        |> log_in_user(user)
        |> live(setup_path("words", 1, first.id))

      assert has_element?(view, "#practice-setup-page[data-mode='words'][data-level='1']")
      assert has_element?(view, "#nav-practice[href='/practice'][aria-current='page']")

      assert has_element?(view, "#practice-mode-words[aria-selected='true']")
      assert has_element?(view, "#practice-mode-sentences[aria-selected='false']")
      assert has_element?(view, "#practice-level-filters")
      assert has_element?(view, "#practice-level-1[aria-pressed='true']")
      assert has_element?(view, "#practice-item-list")
      assert has_element?(view, "#practice-item-#{first.id}[aria-current='true']")
      assert has_element?(view, "#practice-item-#{second.id}[aria-current='false']")

      first_href = element_href(view, "#practice-item-#{first.id}")
      assert URI.parse(first_href).path == "/practice"

      assert path_query(first_href) == %{
               "mode" => "words",
               "level" => "1",
               "id" => to_string(first.id)
             }

      back_href = element_href(view, "#practice-setup-back-link")
      assert URI.parse(back_href).path == "/practice"

      assert path_query(back_href) == %{
               "mode" => "words",
               "level" => "1",
               "id" => to_string(first.id)
             }

      assert has_element?(view, "#practice-mic-setup[phx-hook$='PracticeMicSetup']")
      assert has_element?(view, "#practice-mic-select")
      assert has_element?(view, "#practice-mic-test-button")
      assert has_element?(view, "#practice-mic-level")
      assert has_element?(view, "#practice-mic-level-bar")
      assert has_element?(view, "#practice-mic-setup-status")
      assert view |> element("#practice-mic-setup") |> render() =~ "TonePerfect"
    end

    test "mode and level changes patch setup URL and update items", %{conn: conn, user: user} do
      first =
        word_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", frequency_rank: 1})

      second =
        word_fixture(%{simplified: "学习", pinyin: "xué xí", hsk_level: 2, frequency_rank: 1})

      story = story_fixture(%{status: "published", hsk_level: 1})
      chapter = chapter_fixture(story)

      sentence =
        sentence_fixture(chapter, %{
          zh_text: "你好，世界！",
          pinyin: "nǐ hǎo, shì jiè!",
          en_text: "Hello, world!"
        })

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(setup_path("words", 1, first.id))

      view |> element("#practice-mode-sentences") |> render_click()
      sentence_path = assert_patch(view)

      assert path_query(sentence_path) == %{
               "mode" => "sentences",
               "level" => "1",
               "id" => to_string(sentence.id)
             }

      assert has_element?(view, "#practice-mode-sentences[aria-selected='true']")
      assert view |> element("#practice-item-#{sentence.id}") |> render() =~ "你好，世界！"

      view |> element("#practice-mode-words") |> render_click()
      words_path = assert_patch(view)
      assert path_query(words_path)["mode"] == "words"
      assert path_query(words_path)["id"] == to_string(first.id)

      view |> element("#practice-level-2") |> render_click()
      level_two_path = assert_patch(view)

      assert path_query(level_two_path) == %{
               "mode" => "words",
               "level" => "2",
               "id" => to_string(second.id)
             }

      assert has_element?(view, "#practice-item-#{second.id}")

      view |> element("#practice-level-9") |> render_click()
      empty_path = assert_patch(view)

      assert path_query(empty_path) == %{"mode" => "words", "level" => "9"}
      assert has_element?(view, "#practice-empty")
      refute has_element?(view, "#practice-item-list")
    end

    test "canonicalizes invalid setup params and the selected item link opens practice", %{
      conn: conn,
      user: user
    } do
      first =
        word_fixture(%{simplified: "你好", pinyin: "nǐ hǎo", frequency_rank: 1})

      second =
        word_fixture(%{simplified: "谢谢", pinyin: "xiè xie", frequency_rank: 2})

      {:ok, view, _html} =
        conn
        |> log_in_user(user)
        |> live("/practice/setup?mode=bogus&level=99&id=999")

      # Invalid params resolve to the canonical setup state.
      assert has_element?(view, "#practice-setup-page[data-mode='words'][data-level='1']")
      assert has_element?(view, "#practice-item-#{first.id}[aria-current='true']")

      {:ok, canonical_view, _html} =
        conn |> log_in_user(user) |> live(setup_path("words", 1, first.id))

      assert has_element?(canonical_view, "#practice-item-#{first.id}[aria-current='true']")

      second_href = element_href(view, "#practice-item-#{second.id}")
      assert URI.parse(second_href).path == "/practice"
      assert path_query(second_href)["id"] == to_string(second.id)

      {:ok, practice_view, _html} = conn |> log_in_user(user) |> live(second_href)
      assert practice_view |> element("#practice-word-hanzi") |> render() =~ "谢谢"
    end
  end
end
