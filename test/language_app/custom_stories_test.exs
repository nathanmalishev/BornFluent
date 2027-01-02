defmodule LanguageApp.CustomStoriesTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.{Accounts, CustomStories, Library, Vocabulary}
  alias LanguageApp.Content.Workers.GenerateStoryWorker
  alias LanguageApp.ContentFixtures
  alias LanguageApp.CustomStories.Request

  setup do
    ContentFixtures.insert_test_dictionary!()
    user = user_fixture()
    {:ok, user} = Accounts.accept_terms(user)
    {:ok, user} = Accounts.update_credits(user, 10_000)
    %{user: user}
  end

  defp credits!(user), do: Accounts.get_user(user.id).credits

  defp entry!(word) do
    Vocabulary.get_dictionary_entry_by_simplified(word) ||
      flunk("missing dictionary entry for #{word}")
  end

  describe "create_request/2" do
    test "new users start with 150 free credits and can generate a story" do
      fresh = user_fixture()
      assert fresh.credits == 150
      {:ok, fresh} = Accounts.accept_terms(fresh)

      assert {:ok, _request} =
               CustomStories.create_request(fresh.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1
               })

      # The default 90-token maximum is reserved at request time.
      assert Accounts.get_user(fresh.id).credits == 60
    end

    test "reserves one credit per word token and does not deduct on validation errors", %{
      user: user
    } do
      {:ok, user} = Accounts.update_credits(user, 250)

      assert {:error, _changeset} =
               CustomStories.create_request(user.id, %{
                 "word_list" => " , ",
                 "hsk_level" => 1,
                 "max_story_tokens" => 90
               })

      assert credits!(user) == 250

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1,
                 "max_story_tokens" => 90
               })

      assert request.credits_charged == 90
      assert credits!(user) == 160

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "老师",
                 "hsk_level" => 1,
                 "max_story_tokens" => 60
               })

      assert request.credits_charged == 60
      assert credits!(user) == 100

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "今天",
                 "hsk_level" => 1,
                 "max_story_tokens" => 120
               })

      assert Enum.any?(errors_on(changeset).credits, &(&1 =~ "not enough credits"))
      assert credits!(user) == 100
    end

    test "creates the request and enqueues its generation job atomically", %{user: user} do
      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1
               })

      assert [job] = all_enqueued(worker: GenerateStoryWorker)
      assert job.queue == "content"
      assert job.args == %{"request_id" => request.id}
    end

    test "rolls back the request and credit when enqueueing the job fails", %{user: user} do
      {:ok, user} = Accounts.update_credits(user, 90)

      assert {:error, {:enqueue_failed, :boom}} =
               CustomStories.create_request(
                 user.id,
                 %{
                   "word_list" => "学校",
                   "hsk_level" => 1,
                   "max_story_tokens" => 90
                 },
                 enqueue_fun: fn _request -> {:error, :boom} end
               )

      assert Accounts.get_user(user.id).credits == 90
      assert CustomStories.list_user_requests(user.id) == []
      assert all_enqueued(worker: GenerateStoryWorker) == []
    end

    test "requires the user to have accepted the current custom-story terms" do
      unaccepted = user_fixture()

      assert {:error, changeset} =
               CustomStories.create_request(unaccepted.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1
               })

      assert "must accept the Terms of Service before generating a custom story" in errors_on(
               changeset
             ).terms_accepted
    end

    test "normalizes a delimited word list and stores settings queued", %{user: user} do
      assert {:ok, %Request{} = request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校，老师\n学校 、 今天",
                 "hsk_level" => "2",
                 "vocab_preference" => "my_words",
                 "voice" => "zh-CN-YunxiNeural"
               })

      assert request.user_id == user.id
      assert request.kind == "word_list"
      assert request.format == "story"
      assert request.hsk_level == 2
      assert request.vocab_preference == "my_words"
      assert request.voice == "zh-CN-YunxiNeural"
      assert request.word_list == ["学校", "老师", "今天"]
      assert request.status == "queued"
      assert request.story_id == nil
      assert request.error == nil
    end

    test "defaults vocabulary preference and voice when omitted", %{user: user} do
      assert {:ok, request} =
               CustomStories.create_request(user.id, %{"word_list" => "学校", "hsk_level" => 1})

      assert request.vocab_preference == "level"
      assert request.voice == LanguageApp.Content.Speech.voice([])
      assert request.title == nil
    end

    test "stores an optional story name and trims/validates it", %{user: user} do
      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1,
                 "title" => "  My School Day  "
               })

      assert request.title == "My School Day"

      assert {:ok, blank_title} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1,
                 "title" => "   "
               })

      assert blank_title.title == nil

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1,
                 "title" => String.duplicate("a", 201)
               })

      assert Map.has_key?(errors_on(changeset), :title)
    end

    test "recognizes Russian multiword and hyphenated dictionary headwords", %{} do
      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "до свидания",
        pinyin: "до свида́ния",
        definitions: ["goodbye"],
        hsk_level: 1
      })

      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "по-русски",
        pinyin: "по-ру́сски",
        definitions: ["in Russian"],
        hsk_level: 2
      })

      {recognized, unrecognized} =
        CustomStories.WordPool.partition_recognized(["до свидания"], language: "ru")

      assert recognized == ["до свидания"]
      assert unrecognized == []

      assert CustomStories.word_list_breakdown("по-русски", language: "ru") == %{
               recognized: ["по-русски"],
               unrecognized: []
             }

      assert CustomStories.word_list_breakdown(["по-русски"], language: "ru") == %{
               recognized: ["по-русски"],
               unrecognized: []
             }
    end

    test "rejects an empty word list", %{user: user} do
      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{"word_list" => " , ; \n"})

      assert errors_on(changeset).word_list |> Enum.any?(&(&1 =~ "at least one"))
    end

    test "discards words not in the dictionary and reports them as unrecognized", %{
      user: user
    } do
      assert CustomStories.word_list_breakdown("学校 火星词 对了") == %{
               recognized: ["学校", "对了"],
               unrecognized: ["火星词"]
             }

      assert CustomStories.unrecognized_words("学校 火星词") == ["火星词"]

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校 火星词",
                 "hsk_level" => 1
               })

      assert request.word_list == ["学校"]

      assert {:ok, all_unrecognized} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "火星词",
                 "hsk_level" => 1
               })

      assert all_unrecognized.word_list == []
    end

    test "retains recognized Russian words for Russian requests", %{user: user} do
      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "мама",
        pinyin: "ма́ма",
        definitions: ["mother"],
        hsk_level: 1
      })

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "language_code" => "ru",
                 "word_list" => "мама",
                 "hsk_level" => 1
               })

      assert request.language_code == "ru"
      assert request.word_list == ["мама"]
    end

    test "supports Spanish language requests, CEFR level validation, and default Spanish voice",
         %{
           user: user
         } do
      dictionary_entry_fixture(%{
        language_code: "es",
        simplified: "hola",
        pinyin: "hóla",
        definitions: ["hello"],
        hsk_level: 1
      })

      dictionary_entry_fixture(%{
        language_code: "es",
        simplified: "casa",
        pinyin: "cása",
        definitions: ["house"],
        hsk_level: 1
      })

      assert CustomStories.word_list_breakdown("hola, casa, xyzzy", language: "es") == %{
               recognized: ["hola", "casa"],
               unrecognized: ["xyzzy"]
             }

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "language_code" => "es",
                 "word_list" => "hola, casa",
                 "hsk_level" => 1
               })

      assert request.language_code == "es"
      assert request.word_list == ["hola", "casa"]
      assert request.voice == "es-ES-ElviraNeural"

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "language_code" => "es",
                 "word_list" => "hola",
                 "hsk_level" => 7
               })

      assert Map.has_key?(errors_on(changeset), :hsk_level)

      requests = CustomStories.list_user_requests(user.id, language: "es", limit: 1)
      assert Enum.map(requests, & &1.id) == [request.id]
    end

    test "supports French language requests, CEFR level validation, and default French voice",
         %{
           user: user
         } do
      dictionary_entry_fixture(%{
        language_code: "fr",
        simplified: "bonjour",
        pinyin: "bonjour",
        definitions: ["hello"],
        hsk_level: 1
      })

      dictionary_entry_fixture(%{
        language_code: "fr",
        simplified: "école",
        pinyin: "école",
        definitions: ["school"],
        hsk_level: 2
      })

      assert CustomStories.word_list_breakdown("bonjour, école, xyzzy", language: "fr") == %{
               recognized: ["bonjour", "école"],
               unrecognized: ["xyzzy"]
             }

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "language_code" => "fr",
                 "word_list" => "bonjour, école",
                 "hsk_level" => 1
               })

      assert request.language_code == "fr"
      assert request.word_list == ["bonjour", "école"]
      assert request.voice == "fr-FR-DeniseNeural"

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "language_code" => "fr",
                 "word_list" => "bonjour",
                 "hsk_level" => 7
               })

      assert Map.has_key?(errors_on(changeset), :hsk_level)

      requests = CustomStories.list_user_requests(user.id, language: "fr", limit: 1)
      assert Enum.map(requests, & &1.id) == [request.id]
    end

    test "accepts French voices and rejects other languages' voices for French requests", %{
      user: user
    } do
      dictionary_entry_fixture(%{
        language_code: "fr",
        simplified: "bonjour",
        pinyin: "bonjour",
        definitions: ["hello"],
        hsk_level: 1
      })

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "language_code" => "fr",
                 "word_list" => "bonjour",
                 "hsk_level" => 1,
                 "voice" => "fr-FR-HenriNeural"
               })

      assert request.voice == "fr-FR-HenriNeural"

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "language_code" => "fr",
                 "word_list" => "bonjour",
                 "hsk_level" => 1,
                 "voice" => "es-ES-ElviraNeural"
               })

      assert Map.has_key?(errors_on(changeset), :voice)
    end

    test "allows words above the selected HSK level and accepts unlimited words", %{
      user: user
    } do
      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "咖啡",
                 "hsk_level" => 1
               })

      assert request.word_list == ["咖啡"]
      assert request.hsk_level == 1

      many_words =
        ContentFixtures.valid_story_entries()
        |> Enum.map(& &1.simplified)
        |> Enum.uniq()
        |> Enum.take(30)

      assert length(many_words) > 20

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => Enum.join(many_words, " "),
                 "hsk_level" => 1
               })

      assert length(request.word_list) == length(many_words)
    end

    test "accepts phrases and colloquial combinations that tokenize into HSK words", %{
      user: user
    } do
      # Neither 对了 nor 会话 is an exact HSK 3.0 headword, but both fully
      # tokenize into known HSK words (对 + 了, 会 + 话).
      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "对了，会话",
                 "hsk_level" => 1
               })

      assert request.word_list == ["对了", "会话"]

      # Phrases still get HSK-level estimates from their highest-level token.
      assert CustomStories.hsk_level_hint("喝咖啡", 1) == %{
               selected_level: 1,
               suggested_level: 3,
               above_words: ["喝咖啡"],
               above_count: 1
             }
    end

    test "suggests a higher HSK level without blocking high-level words" do
      assert CustomStories.hsk_level_hint("学校 咖啡 邻居", 1) == %{
               selected_level: 1,
               suggested_level: 5,
               above_words: ["咖啡", "邻居"],
               above_count: 2
             }

      assert CustomStories.hsk_level_hint("学校 老师", 1) == nil
      assert CustomStories.hsk_level_hint("", 1) == nil
      assert CustomStories.hsk_level_hint("学校", nil) == nil
    end

    test "rejects invalid voices and vocabulary preferences", %{user: user} do
      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1,
                 "voice" => "not-a-real-voice"
               })

      assert Map.has_key?(errors_on(changeset), :voice)

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1,
                 "vocab_preference" => "everything"
               })

      assert Map.has_key?(errors_on(changeset), :vocab_preference)
    end

    test "creates a prompt-based request without a word list", %{user: user} do
      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "kind" => "prompt",
                 "prompt" => "  A student gets lost in Beijing and makes a friend.  ",
                 "title" => "Lost in Beijing",
                 "hsk_level" => 2,
                 "voice" => "zh-CN-XiaoxiaoNeural"
               })

      assert request.kind == "prompt"
      assert request.prompt == "A student gets lost in Beijing and makes a friend."
      assert request.title == "Lost in Beijing"
      assert request.word_list == []

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "kind" => "prompt",
                 "prompt" => "   ",
                 "hsk_level" => 2
               })

      assert Map.has_key?(errors_on(changeset), :prompt)
    end

    test "creates a word-list-only request when the user has words in their word list", %{
      user: user
    } do
      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "kind" => "known_words",
                 "hsk_level" => 1,
                 "voice" => "zh-CN-XiaoxiaoNeural"
               })

      assert errors_on(changeset).kind
             |> Enum.any?(&(&1 =~ "at least one word in your word list"))

      {:ok, _} = Vocabulary.mark_word(user.id, entry!("学校").id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, entry!("老师").id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, entry!("今天").id, "saved")
      {:ok, _} = Vocabulary.mark_word(user.id, entry!("早上").id, "new")

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "kind" => "known_words",
                 "hsk_level" => 1,
                 "voice" => "zh-CN-XiaoxiaoNeural"
               })

      assert request.kind == "known_words"
      assert request.word_list == []

      assert Enum.sort(CustomStories.known_words(user.id, 1)) == ["今天", "学校", "老师"]
      assert Enum.sort(CustomStories.known_words(user.id, 5)) == ["今天", "学校", "老师"]
    end

    test "stores max_story_tokens with default 200 and validates the 30..500 range", %{
      user: user
    } do
      assert {:ok, default_request} =
               CustomStories.create_request(user.id, %{"word_list" => "学校", "hsk_level" => 1})

      assert default_request.max_story_tokens == 90

      assert {:ok, custom_request} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 1,
                 "max_story_tokens" => "60"
               })

      assert custom_request.max_story_tokens == 60

      for invalid <- ["29", "501", "", "not-a-number"] do
        assert {:error, changeset} =
                 CustomStories.create_request(user.id, %{
                   "word_list" => "学校",
                   "hsk_level" => 1,
                   "max_story_tokens" => invalid
                 })

        assert Map.has_key?(errors_on(changeset), :max_story_tokens)
      end
    end

    test "stores story/dialogue format and validates it", %{user: user} do
      assert {:ok, dialogue} =
               CustomStories.create_request(user.id, %{
                 "kind" => "word_list",
                 "format" => "dialogue",
                 "word_list" => "学校",
                 "hsk_level" => 1
               })

      assert dialogue.format == "dialogue"

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "kind" => "word_list",
                 "format" => "poem",
                 "word_list" => "学校",
                 "hsk_level" => 1
               })

      assert Map.has_key?(errors_on(changeset), :format)
    end

    test "rejects an invalid story kind", %{user: user} do
      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "kind" => "nonsense",
                 "word_list" => "学校",
                 "hsk_level" => 1
               })

      assert Map.has_key?(errors_on(changeset), :kind)
    end

    test "validates HSK level range", %{user: user} do
      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "word_list" => "学校",
                 "hsk_level" => 10
               })

      assert Map.has_key?(errors_on(changeset), :hsk_level)
    end
  end

  describe "preferred_words/3" do
    test "returns the user's word list (known, learning, needs practice) filtered by HSK level",
         %{user: user} do
      {:ok, _} = Vocabulary.mark_word(user.id, entry!("学校").id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, entry!("今天").id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, entry!("咖啡").id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, entry!("老师").id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, entry!("午饭").id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, entry!("爸爸").id, "new")

      assert CustomStories.preferred_words(user.id, "level", 3) == []

      level_one = CustomStories.preferred_words(user.id, "my_words", 1) |> MapSet.new()
      assert level_one == MapSet.new(["学校", "今天", "老师", "午饭"])

      level_three = CustomStories.preferred_words(user.id, "my_words", 3) |> MapSet.new()
      assert level_three == MapSet.new(["学校", "今天", "咖啡", "老师", "午饭"])

      # Legacy preference values from older requests also use the full word list.
      assert CustomStories.preferred_words(user.id, "known", 3) |> MapSet.new() == level_three
      assert CustomStories.preferred_words(user.id, "learning", 3) |> MapSet.new() == level_three
    end

    test "returns [] for users with no saved words", %{user: user} do
      assert CustomStories.preferred_words(user.id, "my_words", 5) == []
    end
  end

  describe "community stories" do
    test "lists only published custom stories with author and word list", %{user: user} do
      {:ok, created} =
        CustomStories.create_request(user.id, %{
          "word_list" => "学校 老师",
          "hsk_level" => 1,
          "voice" => "zh-CN-XiaoxiaoNeural"
        })

      story =
        story_fixture(%{
          title_zh: "社区故事",
          title_en: "Community Story",
          hsk_level: 1,
          status: "published",
          source: "custom",
          author_id: user.id
        })

      chapter_fixture(story)
      {:ok, request} = CustomStories.attach_story(created, story.id)
      CustomStories.mark_published_for_story(story)

      # Not in the curated library, but present in the community list.
      assert Library.list_published_stories() == []
      assert Library.list_hsk_levels() == []

      assert [entry] = CustomStories.list_community_stories()
      assert entry.story.id == story.id
      assert entry.author_username == user.username
      assert entry.word_list == ["学校", "老师"]
      assert length(entry.story.chapters) == 1

      assert CustomStories.list_community_hsk_levels() == [1]
      assert CustomStories.get_request(request.id).status == "published"

      # Seed/generated stories and custom drafts are excluded.
      story_fixture(%{status: "published", source: "seed"})

      story_fixture(%{
        status: "published",
        source: "generated",
        author_id: user.id
      })

      story_fixture(%{
        status: "draft",
        source: "custom",
        author_id: user.id
      })

      assert length(CustomStories.list_community_stories()) == 1
    end

    test "filters community stories by HSK level" do
      author = user_fixture()

      level_one =
        story_fixture(%{
          hsk_level: 1,
          status: "published",
          source: "custom",
          author_id: author.id
        })

      level_three =
        story_fixture(%{
          hsk_level: 3,
          status: "published",
          source: "custom",
          author_id: author.id
        })

      assert Enum.map(CustomStories.list_community_stories(1), & &1.story.id) == [level_one.id]

      assert Enum.map(CustomStories.list_community_stories("3"), & &1.story.id) == [
               level_three.id
             ]

      assert CustomStories.list_community_stories(2) == []
    end

    test "isolates French community stories and levels from other languages" do
      author = user_fixture()

      french =
        story_fixture(%{
          language_code: "fr",
          hsk_level: 2,
          status: "published",
          source: "custom",
          author_id: author.id
        })

      spanish =
        story_fixture(%{
          language_code: "es",
          hsk_level: 1,
          status: "published",
          source: "custom",
          author_id: author.id
        })

      assert Enum.map(CustomStories.list_community_stories(nil, language: "fr"), & &1.story.id) ==
               [
                 french.id
               ]

      assert Enum.map(CustomStories.list_community_stories(nil, language: "es"), & &1.story.id) ==
               [
                 spanish.id
               ]

      assert CustomStories.list_community_hsk_levels(language: "fr") == [2]
      assert CustomStories.community_level_counts(language: "fr") == [{2, 1}]
    end

    test "mark_failed_for_story marks the linked request failed with bounded notes", %{
      user: user
    } do
      {:ok, request} =
        CustomStories.create_request(user.id, %{"word_list" => "学校", "hsk_level" => 1})

      story =
        story_fixture(%{
          status: "draft",
          source: "custom",
          author_id: user.id
        })

      {:ok, _} = CustomStories.attach_story(request, story.id)
      CustomStories.mark_failed_for_story(story, String.duplicate("bad\n", 1000))

      failed = CustomStories.get_request(request.id)
      assert failed.status == "failed"
      assert String.length(failed.error) <= 2000
      assert failed.error =~ "bad"
    end
  end

  describe "story upvotes" do
    test "toggles one upvote per user and returns the updated count", %{user: user} do
      author = user_fixture()

      story =
        story_fixture(%{
          status: "published",
          source: "custom",
          author_id: author.id
        })

      assert CustomStories.upvotes_count(story.id) == 0
      refute CustomStories.upvoted?(story.id, user.id)

      assert {:ok, %{upvoted?: true, upvotes_count: 1}} =
               CustomStories.toggle_upvote(story.id, user.id)

      assert CustomStories.upvoted?(story.id, user.id)
      assert CustomStories.upvotes_count(story.id) == 1

      other = user_fixture()

      assert {:ok, %{upvoted?: true, upvotes_count: 2}} =
               CustomStories.toggle_upvote(story.id, other.id)

      assert {:ok, %{upvoted?: false, upvotes_count: 1}} =
               CustomStories.toggle_upvote(story.id, user.id)

      refute CustomStories.upvoted?(story.id, user.id)
      assert CustomStories.upvoted?(story.id, other.id)
      assert CustomStories.upvotes_count(story.id) == 1
    end

    test "only allows upvoting published custom stories for existing users", %{user: user} do
      seed = story_fixture(%{status: "published", source: "seed"})
      generated = story_fixture(%{status: "published", source: "generated"})
      draft = story_fixture(%{status: "draft", source: "custom"})

      for story_id <- [seed.id, generated.id, draft.id, 999_999] do
        assert {:error, :not_found} = CustomStories.toggle_upvote(story_id, user.id)
      end

      custom = story_fixture(%{status: "published", source: "custom"})
      assert {:error, :user_not_found} = CustomStories.toggle_upvote(custom.id, 999_999)
      assert {:error, :invalid_input} = CustomStories.toggle_upvote(nil, user.id)
      assert CustomStories.upvotes_count(custom.id) == 0
    end

    test "community listings include counts and the viewer's upvote state", %{user: user} do
      author = user_fixture()

      story =
        story_fixture(%{
          status: "published",
          source: "custom",
          author_id: author.id
        })

      other = user_fixture()
      {:ok, _} = CustomStories.toggle_upvote(story.id, user.id)
      {:ok, _} = CustomStories.toggle_upvote(story.id, other.id)

      assert [%{upvotes_count: 2, upvoted?: true}] =
               CustomStories.list_community_stories(nil, viewer_id: user.id)

      assert [%{upvotes_count: 2, upvoted?: true}] =
               CustomStories.list_community_stories(nil, viewer_id: other.id)

      assert [%{upvotes_count: 2, upvoted?: false}] =
               CustomStories.list_community_stories()
    end

    test "toggling broadcasts a community update", %{user: user} do
      story = story_fixture(%{status: "published", source: "custom"})
      CustomStories.subscribe_community()

      assert {:ok, %{upvotes_count: 1}} = CustomStories.toggle_upvote(story.id, user.id)
      assert_receive {:community_stories_updated}
    end

    test "lists liked community stories for a viewer and filters by HSK level", %{user: user} do
      other = user_fixture()

      level_one =
        story_fixture(%{
          status: "published",
          source: "custom",
          hsk_level: 1
        })

      level_three =
        story_fixture(%{
          status: "published",
          source: "custom",
          hsk_level: 3
        })

      not_liked =
        story_fixture(%{
          status: "published",
          source: "custom",
          hsk_level: 1
        })

      liked_by_other =
        story_fixture(%{
          status: "published",
          source: "custom",
          hsk_level: 1
        })

      {:ok, _} = CustomStories.toggle_upvote(level_one.id, user.id)
      {:ok, _} = CustomStories.toggle_upvote(level_three.id, user.id)
      {:ok, _} = CustomStories.toggle_upvote(liked_by_other.id, other.id)

      liked = CustomStories.list_liked_community_stories(user.id)

      assert MapSet.new(Enum.map(liked, & &1.story.id)) ==
               MapSet.new([level_one.id, level_three.id])

      assert Enum.all?(liked, & &1.upvoted?)
      assert Enum.all?(liked, &(&1.upvotes_count == 1))

      assert Enum.map(CustomStories.list_liked_community_stories(user.id, 1), & &1.story.id) == [
               level_one.id
             ]

      assert CustomStories.list_liked_community_stories(user.id, 2) == []
      refute Enum.any?(liked, &(&1.story.id == not_liked.id))

      assert Enum.map(CustomStories.list_liked_community_stories(other.id), & &1.story.id) == [
               liked_by_other.id
             ]
    end
  end

  describe "broadcasts" do
    test "publishes request updates to the user topic and community topic", %{user: user} do
      CustomStories.subscribe_user(user.id)
      CustomStories.subscribe_community()

      {:ok, request} =
        CustomStories.create_request(user.id, %{"word_list" => "学校", "hsk_level" => 1})

      {:ok, _} = CustomStories.mark_processing(request)
      assert_receive {:custom_request_updated, %Request{id: id, status: "processing"}}
      assert id == request.id

      story =
        story_fixture(%{
          status: "published",
          source: "custom",
          author_id: user.id
        })

      {:ok, _} = CustomStories.attach_story(request, story.id)
      CustomStories.mark_published_for_story(story)

      assert_receive {:community_stories_updated}
      assert CustomStories.get_request(request.id).status == "published"
    end
  end

  describe "list_user_requests/2" do
    test "returns only the user's requests newest first with story preloaded", %{user: user} do
      other = user_fixture()
      {:ok, other} = Accounts.accept_terms(other)
      {:ok, other} = Accounts.update_credits(other, 90)

      {:ok, first} =
        CustomStories.create_request(user.id, %{"word_list" => "学校", "hsk_level" => 1})

      {:ok, _other_request} =
        CustomStories.create_request(other.id, %{"word_list" => "老师", "hsk_level" => 1})

      {:ok, second} =
        CustomStories.create_request(user.id, %{"word_list" => "今天", "hsk_level" => 1})

      requests = CustomStories.list_user_requests(user.id)
      assert Enum.map(requests, & &1.id) == [second.id, first.id]
    end

    test "filters by language before applying the limit", %{user: user} do
      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "мама",
        pinyin: "ма́ма",
        definitions: ["mother"],
        hsk_level: 1
      })

      {:ok, ru_request} =
        CustomStories.create_request(user.id, %{
          "language_code" => "ru",
          "word_list" => "мама",
          "hsk_level" => 1
        })

      for word <- ["学校", "老师"] do
        {:ok, _} =
          CustomStories.create_request(user.id, %{"word_list" => word, "hsk_level" => 1})
      end

      requests = CustomStories.list_user_requests(user.id, language: "ru", limit: 1)
      assert Enum.map(requests, & &1.id) == [ru_request.id]
    end
  end

  describe "category-scoped word lists" do
    test "filters known_words and tagged_words to owned selected categories", %{user: user} do
      school = entry!("学校")
      teacher = entry!("老师")
      today = entry!("今天")

      for {entry, status} <- [{school, "known"}, {teacher, "learning"}, {today, "known"}] do
        {:ok, _} = Vocabulary.mark_word(user.id, entry.id, status)
      end

      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, clothes} = Vocabulary.create_tag(user.id, "clothes")
      {:ok, food} = Vocabulary.create_tag(user.id, "food")

      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [animals.id])
      {:ok, _} = Vocabulary.set_word_tags(user.id, teacher.id, [clothes.id])
      {:ok, _} = Vocabulary.set_word_tags(user.id, today.id, [food.id])

      assert Enum.sort(CustomStories.known_words(user.id, 1, tag_ids: [animals.id, clothes.id])) ==
               ["学校", "老师"]

      assert Enum.sort(CustomStories.tagged_words(user.id, [animals.id, clothes.id])) ==
               ["学校", "老师"]

      refute "今天" in CustomStories.known_words(user.id, 1, tag_ids: [animals.id])

      options = CustomStories.tag_options(user.id)
      assert %{id: id, name: "animals", count: 1} = Enum.find(options, &(&1.name == "animals"))
      assert id == animals.id
      assert Enum.find(options, &(&1.name == "clothes")).count == 1

      # Foreign/unknown tag ids are ignored and never leak another user's words.
      other = user_fixture()
      {:ok, foreign} = Vocabulary.create_tag(other.id, "foreign")
      assert CustomStories.tagged_words(user.id, [foreign.id]) == []
      assert CustomStories.tagged_words(other.id, [animals.id]) == []
    end

    test "stores selected categories on requests and rejects tags the user does not own",
         %{user: user} do
      school = entry!("学校")
      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [animals.id])

      other = user_fixture()
      {:ok, foreign} = Vocabulary.create_tag(other.id, "foreign")

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "kind" => "known_words",
                 "hsk_level" => 1,
                 "tag_ids" => [animals.id, foreign.id]
               })

      assert request.kind == "known_words"
      assert request.tag_ids == [animals.id]

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "kind" => "known_words",
                 "hsk_level" => 1,
                 "tag_ids" => [foreign.id]
               })

      assert Enum.any?(errors_on(changeset).tag_ids, &(&1 =~ "no longer available"))
    end

    test "rejects malformed tag_ids shapes instead of silently ignoring them", %{user: user} do
      school = entry!("学校")

      for bad <- [
            %{"id" => 1},
            123,
            "abc",
            ["abc"],
            [
              1,
              2,
              3,
              4,
              5,
              6,
              7,
              8,
              9,
              10,
              11,
              12,
              13,
              14,
              15,
              16,
              17,
              18,
              19,
              20,
              21,
              22,
              23,
              24,
              25,
              26,
              27,
              28,
              29,
              30,
              31,
              32,
              33,
              34,
              35,
              36,
              37,
              38,
              39,
              40,
              41,
              42,
              43,
              44,
              45,
              46,
              47,
              48,
              49,
              50,
              51
            ]
          ] do
        assert {:error, changeset} =
                 CustomStories.create_request(user.id, %{
                   "kind" => "word_list",
                   "word_list" => "学校",
                   "hsk_level" => 1,
                   "tag_ids" => bad
                 })

        assert Map.has_key?(errors_on(changeset), :tag_ids)
      end

      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      assert CustomStories.known_words(user.id, 1) == ["学校"]
    end

    test "allows a word_list request to use categories as its word source", %{user: user} do
      school = entry!("学校")
      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, empty_tag} = Vocabulary.create_tag(user.id, "empty")
      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [animals.id])

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "kind" => "word_list",
                 "word_list" => "",
                 "hsk_level" => 1,
                 "tag_ids" => [animals.id]
               })

      assert request.kind == "word_list"
      assert request.word_list == []
      assert request.tag_ids == [animals.id]

      assert {:error, changeset} =
               CustomStories.create_request(user.id, %{
                 "kind" => "word_list",
                 "word_list" => "",
                 "hsk_level" => 1,
                 "tag_ids" => [empty_tag.id]
               })

      assert Enum.any?(errors_on(changeset).word_list, &(&1 =~ "no words"))
    end

    test "orders tagged words with at-or-below-level words first for truncation", %{user: user} do
      school = entry!("学校")
      coffee = entry!("咖啡")
      {:ok, _} = Vocabulary.mark_word(user.id, school.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, coffee.id, "learning")
      {:ok, tag} = Vocabulary.create_tag(user.id, "mixed")
      {:ok, _} = Vocabulary.set_word_tags(user.id, school.id, [tag.id])
      {:ok, _} = Vocabulary.set_word_tags(user.id, coffee.id, [tag.id])

      assert CustomStories.tagged_words(user.id, [tag.id], level: 1) == ["学校", "咖啡"]
      assert CustomStories.tagged_words(user.id, [tag.id], level: 3) == ["学校", "咖啡"]
    end

    test "accepts selected category words above the chosen level", %{user: user} do
      coffee = entry!("咖啡")
      {:ok, _} = Vocabulary.mark_word(user.id, coffee.id, "learning")
      {:ok, food} = Vocabulary.create_tag(user.id, "drinks")
      {:ok, _} = Vocabulary.set_word_tags(user.id, coffee.id, [food.id])

      assert CustomStories.known_words(user.id, 1, tag_ids: [food.id]) == ["咖啡"]

      assert {:ok, request} =
               CustomStories.create_request(user.id, %{
                 "kind" => "known_words",
                 "hsk_level" => 1,
                 "tag_ids" => [food.id]
               })

      assert request.tag_ids == [food.id]
    end

    test "rejects dictionary-tokenizable phrases longer than 40 graphemes", %{} do
      forty = String.duplicate("学校", 20)
      forty_one = forty <> "我"

      assert CustomStories.word_list_breakdown([forty]) == %{
               recognized: [forty],
               unrecognized: []
             }

      assert CustomStories.word_list_breakdown([forty_one]) == %{
               recognized: [],
               unrecognized: [forty_one]
             }
    end

    test "feasible_target_words caps the list to fit the story length" do
      words = Enum.map(1..200, &"词#{&1}")

      capped = CustomStories.feasible_target_words(words, 90)
      assert length(capped) == 45
      assert Enum.take(capped, 3) == ["词1", "词2", "词3"]

      assert length(CustomStories.feasible_target_words(words, 30)) == 15
      assert length(CustomStories.feasible_target_words(words, 500)) == 120
    end
  end

  describe "credit settlement and legacy compatibility" do
    test "settling a shorter story refunds the difference", %{user: user} do
      {:ok, user} = Accounts.update_credits(user, 150)

      {:ok, request} =
        CustomStories.create_request(user.id, %{
          "word_list" => "学校",
          "hsk_level" => 1,
          "max_story_tokens" => 90
        })

      assert credits!(user) == 60

      assert {:ok, updated} = CustomStories.settle_credit_charge(request, 30)
      assert updated.credits_charged == 30
      assert credits!(user) == 120
      assert CustomStories.get_request(request.id).credits_charged == 30
    end

    test "a longer regeneration cannot debit credits the user no longer has", %{user: user} do
      {:ok, user} = Accounts.update_credits(user, 150)

      {:ok, request} =
        CustomStories.create_request(user.id, %{
          "word_list" => "学校",
          "hsk_level" => 1,
          "max_story_tokens" => 90
        })

      {:ok, _} = CustomStories.settle_credit_charge(request, 30)
      assert credits!(user) == 120

      # Simulate the user spending the refunded credits on other requests.
      {:ok, _user} = Accounts.update_credits(user, 0)

      assert {:error, :insufficient_credits} =
               CustomStories.settle_credit_charge(
                 CustomStories.get_request(request.id),
                 60
               )

      assert Accounts.get_user(user.id).credits == 0
      assert CustomStories.get_request(request.id).credits_charged == 30
    end

    test "legacy queued requests preserve their already-paid one credit", %{user: user} do
      {:ok, user} = Accounts.update_credits(user, 30)

      {:ok, request} =
        CustomStories.create_request(user.id, %{
          "word_list" => "学校",
          "hsk_level" => 1,
          "max_story_tokens" => 30
        })

      # Simulate a pre-upgrade row: old code deducted 1 credit but recorded 0.
      {:ok, _} = Accounts.update_credits(user, 29)
      request = request |> Ecto.Changeset.change(credits_charged: 0) |> Repo.update!()

      assert {:ok, settled} = CustomStories.settle_credit_charge(request, 30)
      assert settled.credits_charged == 30
      assert Accounts.get_user(user.id).credits == 0
    end

    test "failing a request refunds and clears its recorded charge atomically", %{user: user} do
      {:ok, user} = Accounts.update_credits(user, 150)

      {:ok, request} =
        CustomStories.create_request(user.id, %{
          "word_list" => "学校",
          "hsk_level" => 1,
          "max_story_tokens" => 90
        })

      {:ok, _} = CustomStories.settle_credit_charge(request, 30)
      assert credits!(user) == 120

      CustomStories.subscribe_user(user.id)

      assert {:ok, failed} =
               CustomStories.mark_failed(CustomStories.get_request(request.id), "boom")

      assert failed.status == "failed"
      assert failed.credits_charged == 0
      assert credits!(user) == 150
      assert_receive {:custom_request_updated, %Request{status: "failed", credits_charged: 0}}
      assert CustomStories.get_request(request.id).credits_charged == 0
    end
  end
end
