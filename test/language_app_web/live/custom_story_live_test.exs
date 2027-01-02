defmodule LanguageAppWeb.CustomStoryLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Accounts, CustomStories, Library, Vocabulary}
  alias LanguageApp.Content.Workers.{GenerateAudioWorker, GenerateStoryWorker, VerifyStoryWorker}
  alias LanguageApp.ContentFixtures

  setup do
    ContentFixtures.insert_test_dictionary!()
    %{user: user_fixture()}
  end

  defp accept_terms!(user) do
    {:ok, user} = Accounts.accept_terms(user)
    user
  end

  defp give_credits!(user, credits) do
    {:ok, user} = Accounts.update_credits(user, credits)
    user
  end

  defp open_kind(view, kind) do
    view |> element("#custom-kind-#{kind}") |> render_click()
    view
  end

  describe "signed out" do
    test "redirects to the login page", %{conn: conn} do
      assert redirected_to(get(conn, ~p"/custom")) == "/users/log-in"
    end
  end

  describe "signed in" do
    test "my word list badge counts only saved words in the selected language", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)

      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "мама",
        pinyin: "ма́ма",
        definitions: ["mother"],
        hsk_level: 1
      })
      |> then(&Vocabulary.mark_word(user.id, &1.id, "known"))

      zh_entry = Vocabulary.get_dictionary_entry_by_simplified("学校", nil, language: "zh")
      {:ok, _} = Vocabulary.mark_word(user.id, zh_entry.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live("/ru/custom")
      open_kind(view, "word_list")
      form_html = view |> element("#custom-story-form") |> render()
      assert form_html =~ ~r/Prefer my word list\s*<span[^>]*>\s*1\s*<\/span>/
    end

    test "French custom story wizard uses CEFR levels and French copy", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)

      french_entry =
        dictionary_entry_fixture(%{
          language_code: "fr",
          simplified: "bonjour",
          pinyin: "",
          definitions: ["hello"],
          hsk_level: 1
        })

      zh_entry = Vocabulary.get_dictionary_entry_by_simplified("学校", nil, language: "zh")
      {:ok, _} = Vocabulary.mark_word(user.id, french_entry.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, zh_entry.id, "known")

      {:ok, view, _html} = conn |> log_in_user(user) |> live("/fr/custom")

      assert has_element?(view, "#custom-brand[href='/fr']")
      assert has_element?(view, "#custom-community-link[href='/fr/community']")
      assert has_element?(view, "#custom-kind-word_list[href='/fr/custom/new/word_list']")

      open_kind(view, "word_list")
      assert_patch(view, "/fr/custom/new/word_list")

      assert has_element?(view, "#custom-details-step")
      form_html = view |> element("#custom-story-form") |> render()

      assert form_html =~ ~r/Prefer my word list\s*<span[^>]*>\s*1\s*<\/span>/
      assert form_html =~ "CEFR level"
      assert form_html =~ "A1"
      assert form_html =~ "C2"
      refute form_html =~ "HSK"
      assert form_html =~ "Separate French words"
      assert has_element?(view, "#custom-hsk-level option[value='1']")
      assert has_element?(view, "#custom-hsk-level option[value='6']")
      refute has_element?(view, "#custom-hsk-level option[value='7']")
      refute has_element?(view, "#custom-hsk-level option[value='9']")

      assert has_element?(view, "#custom-word-list[placeholder='bonjour, mère, maison']")

      assert has_element?(
               view,
               "#custom-story-title[placeholder='My trip to Paris / Mon voyage à Paris']"
             )

      assert has_element?(view, "#custom-voice option[value='fr-FR-DeniseNeural']")
      assert has_element?(view, "#custom-voice option[value='fr-FR-EloiseNeural']")
      assert has_element?(view, "#custom-voice option[value='fr-FR-HenriNeural']")

      {:ok, prompt_view, _html} = conn |> log_in_user(user) |> live("/fr/custom/new/prompt")

      assert has_element?(
               prompt_view,
               "#custom-story-prompt[placeholder='A story about a student who gets lost in Paris and makes a new friend.']"
             )
    end

    test "step 1 offers three story kinds and step 2 has word list details", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      assert has_element?(view, "#custom-story-page")
      assert has_element?(view, "#custom-brand[href='/']")
      assert has_element?(view, "#custom-credits-balance", "150")
      assert has_element?(view, "#custom-kind-step")
      assert has_element?(view, "#custom-kind-prompt")
      assert has_element?(view, "#custom-kind-word_list")
      assert has_element?(view, "#custom-kind-known_words")
      assert has_element?(view, "#custom-community-link[href='/community']")
      refute has_element?(view, "#custom-story-form")

      open_kind(view, "word_list")

      assert has_element?(view, "#custom-details-step")
      assert has_element?(view, "#custom-details-back")
      assert has_element?(view, "#custom-story-form")
      assert has_element?(view, "#custom-story-title")
      assert has_element?(view, "#custom-word-list")
      assert has_element?(view, "#custom-hsk-level")
      assert has_element?(view, "#custom-voice")
      assert has_element?(view, "#custom-max-story-tokens[min='30'][max='500'][value='90']")
      assert has_element?(view, "#custom-story-submit:not([disabled])")

      for pref <- ~w(level my_words) do
        assert has_element?(view, "#custom-vocab-preference-#{pref}")
      end

      refute has_element?(view, "#custom-vocab-preference-known")
      refute has_element?(view, "#custom-vocab-preference-learning")
      assert has_element?(view, "#custom-vocab-preference-level[checked]")
      assert has_element?(view, "#custom-format-story[checked]")
      assert has_element?(view, "#custom-format-dialogue")
      assert view |> element("#custom-story-form") |> render() =~ "Story / Dialogue"
      assert view |> element("#custom-story-form") |> render() =~ "Main voice"
      assert has_element?(view, "#custom-voice option[value='zh-CN-XiaoxiaoNeural']")
      assert has_element?(view, "#custom-voice option[value='zh-CN-YunxiNeural']")
      assert has_element?(view, "#custom-hsk-level option[value='1']")
      assert has_element?(view, "#custom-hsk-level option[value='9']")
    end

    test "each wizard step is reachable at its own URL", %{conn: conn, user: user} do
      user = accept_terms!(user)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")
      assert has_element?(view, "#custom-kind-step")
      assert has_element?(view, "#custom-kind-prompt[href='/custom/new/prompt']")
      assert has_element?(view, "#custom-kind-word_list[href='/custom/new/word_list']")
      assert has_element?(view, "#custom-kind-known_words[href='/custom/new/known_words']")

      view |> element("#custom-kind-word_list") |> render_click()
      assert_patch(view, "/custom/new/word_list")
      assert has_element?(view, "#custom-details-step")

      view |> element("#custom-details-back") |> render_click()
      assert_patch(view, "/custom")
      assert has_element?(view, "#custom-kind-step")

      {:ok, details_view, _html} =
        conn |> log_in_user(user) |> live(~p"/custom/new/prompt")

      assert has_element?(details_view, "#custom-details-step")
      assert has_element?(details_view, "#custom-story-prompt")

      {:ok, stories_view, _html} =
        conn |> log_in_user(user) |> live(~p"/custom/stories")

      assert has_element?(stories_view, "#custom-stories-step")

      assert {:error, {:live_redirect, %{to: "/custom"}}} =
               conn |> log_in_user(user) |> live(~p"/custom/new/not-a-kind")
    end

    test "details form draft is kept in the URL and restored on reload", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live(~p"/custom/new/word_list")

      params = %{
        "title" => "My Trip",
        "format" => "dialogue",
        "word_list" => "学校 火星词",
        "hsk_level" => "2",
        "max_story_tokens" => "120",
        "vocab_preference" => "my_words",
        "voice" => "zh-CN-YunxiNeural"
      }

      view |> form("#custom-story-form", custom_story: params) |> render_change()

      path = assert_patch(view)
      assert String.starts_with?(path, "/custom/new/word_list?")
      query = URI.parse(path).query |> URI.decode_query()
      assert query["title"] == "My Trip"
      assert query["word_list"] == "学校 火星词"
      assert query["hsk_level"] == "2"
      assert query["max_story_tokens"] == "120"
      assert has_element?(view, "#custom-unrecognized-words", "火星词")

      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(path)
      assert has_element?(reloaded, "#custom-details-step")
      assert reloaded |> element("#custom-story-title") |> render() =~ "My Trip"
      assert reloaded |> element("#custom-word-list") |> render() =~ "学校 火星词"
      assert has_element?(reloaded, "#custom-hsk-level option[value='2'][selected]")
      assert has_element?(reloaded, "#custom-max-story-tokens[value='120']")
      assert has_element?(reloaded, "#custom-vocab-preference-my_words[checked]")
      assert has_element?(reloaded, "#custom-format-dialogue[checked]")
      assert has_element?(reloaded, "#custom-unrecognized-words", "火星词")
    end

    test "details back button returns to the story kind step", %{conn: conn, user: user} do
      user = accept_terms!(user)
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "prompt")

      assert has_element?(view, "#custom-details-step")
      assert has_element?(view, "#custom-story-prompt")
      refute has_element?(view, "#custom-word-list")

      view |> element("#custom-details-back") |> render_click()

      assert has_element?(view, "#custom-kind-step")
      refute has_element?(view, "#custom-details-step")
    end

    test "requires accepting the custom-story terms before showing the wizard", %{
      conn: conn,
      user: user
    } do
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      assert has_element?(view, "#custom-terms-gate")
      assert has_element?(view, "#custom-terms-form")
      assert has_element?(view, "#custom-terms-checkbox[required]")
      assert has_element?(view, "#custom-terms-link[href='/terms#custom-stories']")
      refute has_element?(view, "#custom-kind-step")
      refute has_element?(view, "#custom-story-form")
      refute Accounts.terms_accepted?(Accounts.get_user(user.id))

      # Forged submit event is rejected while unaccepted.
      render_submit(view, "submit", %{
        "custom_story" => %{
          "word_list" => "学校",
          "hsk_level" => "1",
          "vocab_preference" => "level",
          "voice" => "zh-CN-XiaoxiaoNeural"
        }
      })

      assert has_element?(view, "#flash-error")
      assert CustomStories.list_user_requests(user.id) == []
      assert all_enqueued(worker: GenerateStoryWorker) == []

      # Submitting without the checkbox ticked keeps the gate closed.
      render_submit(view, "accept_terms", %{})
      assert has_element?(view, "#flash-error")
      assert has_element?(view, "#custom-terms-gate")
      refute Accounts.terms_accepted?(Accounts.get_user(user.id))

      view |> form("#custom-terms-form", %{"terms_accepted" => "true"}) |> render_submit()

      assert has_element?(view, "#flash-info")
      assert has_element?(view, "#custom-kind-step")
      refute has_element?(view, "#custom-story-form")
      refute has_element?(view, "#custom-terms-gate")
      assert Accounts.terms_accepted?(Accounts.get_user(user.id))
    end

    test "submitting a valid word list queues an Oban job and shows the request on step 3",
         %{conn: conn, user: user} do
      user = accept_terms!(user)
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "word_list")

      view
      |> form("#custom-story-form",
        custom_story: %{
          "title" => "My School Day",
          "format" => "dialogue",
          "word_list" => "学校，老师\n学校",
          "hsk_level" => "1",
          "max_story_tokens" => "120",
          "vocab_preference" => "my_words",
          "voice" => "zh-CN-YunxiNeural"
        }
      )
      |> render_submit()

      assert has_element?(view, "#flash-info")
      assert has_element?(view, "#custom-stories-step")
      refute has_element?(view, "#custom-story-form")

      assert [request] = CustomStories.list_user_requests(user.id)
      assert request.kind == "word_list"
      assert request.format == "dialogue"
      assert request.title == "My School Day"
      assert request.status == "queued"
      assert request.hsk_level == 1
      assert request.max_story_tokens == 120
      assert request.vocab_preference == "my_words"
      assert request.voice == "zh-CN-YunxiNeural"
      assert request.word_list == ["学校", "老师"]

      assert_enqueued(worker: GenerateStoryWorker, args: %{"request_id" => request.id})
      [job] = all_enqueued(worker: GenerateStoryWorker)
      assert job.queue == "content"
      assert job.max_attempts == 3

      assert has_element?(view, "#custom-request-#{request.id}")
      assert has_element?(view, "#custom-request-status-#{request.id}", "Queued")
      assert has_element?(view, "#custom-request-title-#{request.id}", "My School Day")
      assert has_element?(view, "#custom-request-#{request.id}", "Dialogue")
      assert view |> element("#custom-request-#{request.id}") |> render() =~ "学校"

      # One credit per word token is reserved for the 120-token maximum.
      assert Accounts.get_user(user.id).credits == 30
      assert has_element?(view, "#custom-credits-balance", "30")
    end

    test "blocks generation with zero credits and explains the balance", %{
      conn: conn,
      user: user
    } do
      user = user |> give_credits!(0) |> accept_terms!()
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      assert has_element?(view, "#custom-credits-balance", "0")
      assert has_element?(view, "#custom-credits-notice")

      open_kind(view, "word_list")

      assert has_element?(view, "#custom-story-submit[disabled]")

      view
      |> form("#custom-story-form",
        custom_story: %{
          "word_list" => "学校",
          "hsk_level" => "1",
          "vocab_preference" => "level",
          "voice" => "zh-CN-XiaoxiaoNeural"
        }
      )
      |> render_submit()

      assert has_element?(view, "#flash-error")
      assert CustomStories.list_user_requests(user.id) == []
      assert all_enqueued(worker: GenerateStoryWorker) == []
      assert Accounts.get_user(user.id).credits == 0
    end

    test "disables the submit button when the selected maximum exceeds available credits", %{
      conn: conn,
      user: user
    } do
      user = user |> give_credits!(60) |> accept_terms!()
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "word_list")

      assert has_element?(view, "#custom-credits-notice")
      assert has_element?(view, "#custom-story-submit[disabled]")

      view
      |> form("#custom-story-form", custom_story: %{"max_story_tokens" => "60"})
      |> render_change()

      refute has_element?(view, "#custom-credits-notice")
      assert has_element?(view, "#custom-story-submit:not([disabled])")

      view
      |> form("#custom-story-form", custom_story: %{"max_story_tokens" => "120"})
      |> render_change()

      assert has_element?(view, "#custom-credits-notice")
      assert has_element?(view, "#custom-story-submit[disabled]")
    end

    test "refreshes the displayed balance when a credit check fails after DB drift", %{
      conn: conn,
      user: user
    } do
      user = user |> give_credits!(90) |> accept_terms!()
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      assert has_element?(view, "#custom-credits-balance", "90")
      refute has_element?(view, "#custom-credits-notice")

      open_kind(view, "word_list")

      # Another tab consumes the last credit after this LiveView mounted.
      {:ok, _} = Accounts.update_credits(user, 0)

      view
      |> form("#custom-story-form",
        custom_story: %{
          "word_list" => "学校",
          "hsk_level" => "1",
          "vocab_preference" => "level",
          "voice" => "zh-CN-XiaoxiaoNeural"
        }
      )
      |> render_submit()

      assert has_element?(view, "#flash-error")
      assert has_element?(view, "#custom-credits-balance", "0")
      assert has_element?(view, "#custom-credits-notice")
      assert CustomStories.list_user_requests(user.id) == []
      assert all_enqueued(worker: GenerateStoryWorker) == []
      assert Accounts.get_user(user.id).credits == 0
    end

    test "submitting a prompt request queues generation and create another returns to step 1",
         %{conn: conn, user: user} do
      user = accept_terms!(user)
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "prompt")

      view
      |> form("#custom-story-form",
        custom_story: %{
          "title" => "Lost in Beijing",
          "prompt" => "A student gets lost in Beijing and makes a new friend.",
          "hsk_level" => "1",
          "vocab_preference" => "level",
          "voice" => "zh-CN-XiaoxiaoNeural"
        }
      )
      |> render_submit()

      assert has_element?(view, "#flash-info")
      assert has_element?(view, "#custom-stories-step")

      assert [request] = CustomStories.list_user_requests(user.id)
      assert request.kind == "prompt"
      assert request.prompt == "A student gets lost in Beijing and makes a new friend."
      assert request.title == "Lost in Beijing"
      assert request.word_list == []

      assert_enqueued(worker: GenerateStoryWorker, args: %{"request_id" => request.id})

      assert has_element?(view, "#custom-request-#{request.id}")
      assert has_element?(view, "#custom-request-prompt-#{request.id}")
      assert view |> element("#custom-request-prompt-#{request.id}") |> render() =~ "Beijing"

      view |> element("#custom-create-another") |> render_click()
      assert has_element?(view, "#custom-kind-step")
    end

    test "my word list only lets the learner pick categories and restores them from the URL", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)

      school = Vocabulary.get_dictionary_entry_by_simplified("学校")
      teacher = Vocabulary.get_dictionary_entry_by_simplified("老师")
      today = Vocabulary.get_dictionary_entry_by_simplified("今天")
      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, teacher.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, today.id, "known")

      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, clothes} = Vocabulary.create_tag(user.id, "clothes")
      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [animals.id])
      {:ok, _} = Vocabulary.set_word_tags(user.id, teacher.id, [clothes.id])

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom/new/known_words")

      assert has_element?(view, "#custom-known-words-categories")
      assert has_element?(view, "#custom-tag-#{animals.id}[name='custom_story[tag_ids][]']")
      assert has_element?(view, "#custom-tag-#{clothes.id}[name='custom_story[tag_ids][]']")
      assert view |> element("#custom-known-words-categories") |> render() =~ "animals"
      assert view |> element("#custom-known-words-categories") |> render() =~ "clothes"

      view
      |> form("#custom-story-form",
        custom_story: %{
          "tag_ids" => [to_string(animals.id), to_string(clothes.id)]
        }
      )
      |> render_change()

      path = assert_patch(view)
      query = URI.parse(path).query |> URI.decode_query()
      assert query["tag_ids"] == "#{animals.id},#{clothes.id}"
      assert has_element?(view, "#custom-tag-#{animals.id}[checked]")
      assert has_element?(view, "#custom-tag-#{clothes.id}[checked]")
      assert view |> element("#custom-known-words-info") |> render() =~ "2 word(s)"

      # Reload/reconnect restores exactly the selected categories.
      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(path)
      assert has_element?(reloaded, "#custom-tag-#{animals.id}[checked]")
      assert has_element?(reloaded, "#custom-tag-#{clothes.id}[checked]")
      assert reloaded |> element("#custom-known-words-info") |> render() =~ "2 word(s)"

      reloaded
      |> form("#custom-story-form",
        custom_story: %{
          "title" => "Category Story",
          "hsk_level" => "1",
          "voice" => "zh-CN-XiaoxiaoNeural",
          "tag_ids" => [to_string(animals.id), to_string(clothes.id)]
        }
      )
      |> render_submit()

      assert has_element?(reloaded, "#flash-info")

      assert [request] = CustomStories.list_user_requests(user.id)
      assert request.kind == "known_words"
      assert request.title == "Category Story"
      assert request.tag_ids == [animals.id, clothes.id]

      assert has_element?(reloaded, "#custom-request-#{request.id}")
      request_html = reloaded |> element("#custom-request-#{request.id}") |> render()
      assert request_html =~ "animals"
      assert request_html =~ "clothes"
    end

    test "category selection URL handles clearing, invalid ids, and hides for prompt kind", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)
      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, other} = Vocabulary.create_tag(user_fixture().id, "foreign")

      {:ok, view, _html} =
        conn |> log_in_user(user) |> live("/custom/new/known_words?tag_ids=#{animals.id}")

      assert has_element?(view, "#custom-known-words-categories")
      assert has_element?(view, "#custom-tag-#{animals.id}[checked]")

      view
      |> form("#custom-story-form", custom_story: %{"tag_ids" => []})
      |> render_change()

      cleared_path = assert_patch(view)
      refute URI.parse(cleared_path).query =~ "tag_ids"
      refute has_element?(view, "#custom-tag-#{animals.id}[checked]")

      # Malformed/foreign tag ids in a bookmarked URL redirect to the canonical URL.
      assert {:error, {:live_redirect, %{to: "/custom/new/known_words"}}} =
               conn
               |> log_in_user(user)
               |> live(~p"/custom/new/known_words?tag_ids=999999")

      assert {:error, {:live_redirect, %{to: "/custom/new/known_words"}}} =
               conn
               |> log_in_user(user)
               |> live("/custom/new/known_words?tag_ids=#{other.id}")

      {:ok, canonical_view, _html} =
        conn |> log_in_user(user) |> live(~p"/custom/new/known_words")

      refute has_element?(canonical_view, "#custom-tag-#{animals.id}[checked]")

      {:ok, prompt_view, _html} =
        conn |> log_in_user(user) |> live(~p"/custom/new/prompt")

      refute has_element?(prompt_view, "#custom-known-words-categories")
      refute has_element?(prompt_view, "#custom-word-list-categories")
    end

    test "custom word list can use categories as its word source and restores them from the URL",
         %{
           conn: conn,
           user: user
         } do
      user = accept_terms!(user)

      school = Vocabulary.get_dictionary_entry_by_simplified("学校")
      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [animals.id])

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom/new/word_list")

      assert has_element?(view, "#custom-word-list-categories")
      assert has_element?(view, "#custom-word-list-tag-#{animals.id}")

      view
      |> form("#custom-story-form",
        custom_story: %{"word_list" => "", "tag_ids" => [to_string(animals.id)]}
      )
      |> render_change()

      path = assert_patch(view)
      {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(path)
      assert has_element?(reloaded, "#custom-word-list-tag-#{animals.id}[checked]")

      reloaded
      |> form("#custom-story-form",
        custom_story: %{
          "word_list" => "",
          "hsk_level" => "1",
          "voice" => "zh-CN-XiaoxiaoNeural",
          "tag_ids" => [to_string(animals.id)]
        }
      )
      |> render_submit()

      assert has_element?(reloaded, "#flash-info")

      assert [request] = CustomStories.list_user_requests(user.id)
      assert request.kind == "word_list"
      assert request.word_list == []
      assert request.tag_ids == [animals.id]
    end

    test "category parameters are canonicalised and deleted-category errors are rendered", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)

      assert {:error, {:live_redirect, %{to: "/custom/new/word_list"}}} =
               conn |> log_in_user(user) |> live("/custom/new/word_list?tag_ids=abc")

      {:ok, canonical_view, _html} =
        conn |> log_in_user(user) |> live(~p"/custom/new/word_list")

      refute has_element?(canonical_view, "#custom-word-list-categories")

      school = Vocabulary.get_dictionary_entry_by_simplified("学校")
      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [animals.id])

      canonical = "/custom/new/known_words?tag_ids=#{animals.id}"

      assert {:error, {:live_redirect, %{to: ^canonical}}} =
               conn
               |> log_in_user(user)
               |> live("/custom/new/known_words?tag_ids=#{animals.id},#{animals.id}")

      {:ok, form_view, _html} =
        conn
        |> log_in_user(user)
        |> live("/custom/new/known_words?tag_ids=#{animals.id}")

      {:ok, _} = Vocabulary.delete_tag(user.id, animals.id)

      form_view
      |> form("#custom-story-form",
        custom_story: %{
          "title" => "Deleted category",
          "hsk_level" => "1",
          "voice" => "zh-CN-XiaoxiaoNeural",
          "tag_ids" => [to_string(animals.id)]
        }
      )
      |> render_submit()

      assert has_element?(form_view, "#custom-tag-ids-error")
      assert CustomStories.list_user_requests(user.id) == []
    end

    test "my word list only shows all word-list words and submits a known_words request", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)

      school = Vocabulary.get_dictionary_entry_by_simplified("学校")
      teacher = Vocabulary.get_dictionary_entry_by_simplified("老师")
      today = Vocabulary.get_dictionary_entry_by_simplified("今天")
      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, teacher.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, today.id, "saved")

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "known_words")

      assert has_element?(view, "#custom-known-words-info")
      assert view |> element("#custom-known-words-info") |> render() =~ "3 word(s)"
      refute has_element?(view, "#custom-word-list")
      refute has_element?(view, "#custom-story-prompt")
      refute has_element?(view, "#custom-vocab-preference-level")

      view
      |> form("#custom-story-form",
        custom_story: %{
          "title" => "My Word List Story",
          "hsk_level" => "1",
          "voice" => "zh-CN-XiaoxiaoNeural"
        }
      )
      |> render_submit()

      assert has_element?(view, "#flash-info")

      assert [request] = CustomStories.list_user_requests(user.id)
      assert request.kind == "known_words"
      assert request.word_list == []
      assert request.title == "My Word List Story"

      assert_enqueued(worker: GenerateStoryWorker, args: %{"request_id" => request.id})
    end

    test "my word list only warns when the user has no words in their word list", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "known_words")

      assert view |> element("#custom-known-words-info") |> render() =~
               "have any words in your word list at HSK 3 or below"

      view
      |> form("#custom-story-form",
        custom_story: %{
          "hsk_level" => "1",
          "voice" => "zh-CN-XiaoxiaoNeural"
        }
      )
      |> render_submit()

      assert has_element?(view, "#custom-kind-error")
      assert CustomStories.list_user_requests(user.id) == []
    end

    test "accepts colloquial phrases that tokenize into known HSK words", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "word_list")

      view
      |> form("#custom-story-form",
        custom_story: %{
          "word_list" => "对了，会话",
          "hsk_level" => "1",
          "vocab_preference" => "level",
          "voice" => "zh-CN-XiaoxiaoNeural"
        }
      )
      |> render_submit()

      assert has_element?(view, "#flash-info")
      refute has_element?(view, "#custom-story-form .text-error")

      assert [request] = CustomStories.list_user_requests(user.id)
      assert request.word_list == ["对了", "会话"]
      assert request.hsk_level == 1
    end

    test "shows validation errors and does not queue anything for invalid input", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "word_list")

      view
      |> form("#custom-story-form",
        custom_story: %{
          "word_list" => " , ",
          "hsk_level" => "1",
          "vocab_preference" => "level",
          "voice" => "zh-CN-XiaoxiaoNeural"
        }
      )
      |> render_submit()

      assert has_element?(view, "#custom-story-form .text-error")
      assert view |> element("#custom-story-form") |> render() =~ "at least one"

      assert CustomStories.list_user_requests(user.id) == []
      assert all_enqueued(worker: GenerateStoryWorker) == []
      assert all_enqueued(worker: GenerateAudioWorker) == []
      assert all_enqueued(worker: VerifyStoryWorker) == []
    end

    test "lists unrecognized words and discards them instead of blocking submission", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "word_list")

      params = %{
        "word_list" => "学校 火星词 对了",
        "hsk_level" => "1",
        "vocab_preference" => "level",
        "voice" => "zh-CN-XiaoxiaoNeural"
      }

      view |> form("#custom-story-form", custom_story: params) |> render_change()

      assert has_element?(view, "#custom-unrecognized-words", "Unrecognized words")
      assert has_element?(view, "#custom-unrecognized-words", "火星词")
      refute has_element?(view, "#custom-unrecognized-words", "学校")
      refute has_element?(view, "#custom-story-form .text-error")
      assert view |> element("#custom-word-list") |> render() =~ "学校 火星词 对了"

      view |> form("#custom-story-form", custom_story: params) |> render_submit()

      assert has_element?(view, "#custom-stories-step")
      refute has_element?(view, "#custom-unrecognized-words")

      assert [request] = CustomStories.list_user_requests(user.id)
      assert request.word_list == ["学校", "对了"]
      assert_enqueued(worker: GenerateStoryWorker, args: %{"request_id" => request.id})
    end

    test "allows words above the selected HSK level with a non-blocking suggestion", %{
      conn: conn,
      user: user
    } do
      user = accept_terms!(user)
      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      open_kind(view, "word_list")

      params = %{
        "word_list" => "咖啡",
        "hsk_level" => "1",
        "vocab_preference" => "level",
        "voice" => "zh-CN-XiaoxiaoNeural"
      }

      view |> form("#custom-story-form", custom_story: params) |> render_change()

      assert has_element?(view, "#custom-hsk-suggestion")

      suggestion = view |> element("#custom-hsk-suggestion") |> render()
      assert suggestion =~ "HSK 3"
      assert suggestion =~ "咖啡"
      assert suggestion =~ "will still prioritise"

      view |> form("#custom-story-form", custom_story: params) |> render_submit()

      assert has_element?(view, "#flash-info")

      assert [request] = CustomStories.list_user_requests(user.id)
      assert request.word_list == ["咖啡"]
      assert request.hsk_level == 1
    end

    test "shows published requests with a link to the story", %{conn: conn, user: user} do
      user = accept_terms!(user)

      {:ok, request} =
        CustomStories.create_request(user.id, %{
          "word_list" => "学校 老师",
          "hsk_level" => 1,
          "voice" => "zh-CN-XiaoxiaoNeural"
        })

      story =
        story_fixture(%{
          title_en: "My Community Story",
          title_zh: "我的社区故事",
          status: "published",
          source: "custom",
          author_id: user.id
        })

      {:ok, _} = CustomStories.attach_story(request, story.id)
      CustomStories.mark_published_for_story(story)

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      view |> element("#custom-view-stories") |> render_click()

      assert has_element?(view, "#custom-stories-step")
      assert has_element?(view, "#custom-request-#{request.id}")
      assert has_element?(view, "#custom-request-status-#{request.id}", "Published")

      assert has_element?(
               view,
               "#custom-request-link-#{request.id}[href='/stories/#{story.id}']"
             )

      assert view |> element("#custom-request-link-#{request.id}") |> render() =~
               "My Community Story"
    end

    test "updates request status live over PubSub", %{conn: conn, user: user} do
      user = accept_terms!(user)

      {:ok, request} =
        CustomStories.create_request(user.id, %{
          "word_list" => "学校",
          "hsk_level" => 1,
          "voice" => "zh-CN-XiaoxiaoNeural"
        })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom")

      view |> element("#custom-view-stories") |> render_click()
      assert has_element?(view, "#custom-request-status-#{request.id}", "Queued")

      {:ok, _} = CustomStories.mark_processing(request)

      assert has_element?(view, "#custom-request-status-#{request.id}", "Generating")
    end

    test "refreshes the displayed credit balance on background request updates", %{
      conn: conn,
      user: user
    } do
      user = user |> give_credits!(150) |> accept_terms!()

      {:ok, request} =
        CustomStories.create_request(user.id, %{
          "word_list" => "学校",
          "hsk_level" => 1,
          "max_story_tokens" => 90,
          "voice" => "zh-CN-XiaoxiaoNeural"
        })

      {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/custom/stories")
      assert has_element?(view, "#custom-credits-balance", "60")

      {:ok, _settled} = CustomStories.settle_credit_charge(request, 30)
      CustomStories.broadcast_request_update(CustomStories.get_request(request.id))

      assert has_element?(view, "#custom-credits-balance", "120")
    end
  end

  test "a published custom story is readable in the reader but hidden from the curated library" do
    user = user_fixture() |> accept_terms!()

    {:ok, request} =
      CustomStories.create_request(user.id, %{
        "word_list" => "学校",
        "hsk_level" => 1,
        "voice" => "zh-CN-XiaoxiaoNeural"
      })

    story =
      story_fixture(%{
        title_en: "Hidden From Library",
        status: "published",
        source: "custom",
        author_id: user.id
      })

    {:ok, _} = CustomStories.attach_story(request, story.id)
    CustomStories.mark_published_for_story(story)

    assert Library.get_published_story_with_content(story.id).id == story.id
    refute Enum.any?(Library.list_published_stories(), &(&1.id == story.id))
  end
end
