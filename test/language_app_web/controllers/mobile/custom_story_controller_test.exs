defmodule LanguageAppWeb.Mobile.CustomStoryControllerTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Accounts
  alias LanguageApp.Content.Workers.GenerateStoryWorker
  alias LanguageApp.CustomStories
  alias LanguageApp.CustomStories.Request
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary

  @voice "zh-CN-XiaoxiaoNeural"

  setup do
    user = user_fixture()
    {:ok, user} = Accounts.accept_terms(user)
    {token, _} = Accounts.generate_mobile_token(user)

    dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píngguǒ", hsk_level: 3})
    dictionary_entry_fixture(%{simplified: "猫", pinyin: "māo", hsk_level: 2})
    dictionary_entry_fixture(%{simplified: "旅游", pinyin: "lǚyóu", hsk_level: 2})

    dictionary_entry_fixture(%{
      language_code: "es",
      simplified: "hola",
      pinyin: "hóla",
      hsk_level: 1
    })

    dictionary_entry_fixture(%{
      language_code: "es",
      simplified: "madre",
      pinyin: "mádre",
      hsk_level: 1
    })

    dictionary_entry_fixture(%{
      language_code: "fr",
      simplified: "bonjour",
      pinyin: "bonjour",
      hsk_level: 1
    })

    dictionary_entry_fixture(%{
      language_code: "fr",
      simplified: "école",
      pinyin: "école",
      hsk_level: 1
    })

    %{user: user, token: token}
  end

  describe "GET /api/v1/custom/options" do
    test "returns voices, token limits, and cost per token", %{token: token} do
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/custom/options")

      assert conn.status == 200
      body = json_response(conn, 200)

      assert Map.keys(body) |> Enum.sort() == [
               "credit_cost_per_token",
               "max_story_tokens",
               "voices"
             ]

      assert body["credit_cost_per_token"] == 1
      assert body["max_story_tokens"] == %{"min" => 30, "max" => 500, "default" => 90}

      voices = body["voices"]
      assert length(voices) >= 12
      assert Enum.all?(voices, &(Map.keys(&1) |> Enum.sort() == ["id", "label"]))
      assert Enum.any?(voices, &(&1["id"] == "zh-CN-XiaoxiaoNeural"))
      assert Enum.any?(voices, &(&1["label"] =~ "Xiaoxiao"))
    end

    test "requires authentication" do
      conn = get(build_conn(), "/api/v1/custom/options")
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
    end
  end

  describe "POST /api/v1/custom/word-list/validate" do
    test "reports recognized words, non-Han unrecognized tokens, words with levels, and suggested level",
         %{token: token} do
      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/word-list/validate", %{"text" => "苹果 猫 qwerty 旅游"})
        |> json_response(200)

      assert body["recognized"] == ["苹果", "猫", "旅游"]
      assert body["unrecognized"] == ["qwerty"]

      hint = body["hsk_level_hint"]
      assert hint["suggested"] == 3

      assert hint["words"] == [
               %{"word" => "苹果", "level" => 3},
               %{"word" => "猫", "level" => 2},
               %{"word" => "旅游", "level" => 2}
             ]

      refute Map.has_key?(hint, "above_words")
    end

    test "returns empty arrays and null hint for empty input", %{token: token} do
      for params <- [%{"text" => ""}, %{"text" => "   "}, %{}] do
        body =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/custom/word-list/validate", params)
          |> json_response(200)

        assert body == %{
                 "recognized" => [],
                 "unrecognized" => [],
                 "hsk_level_hint" => nil
               }
      end
    end

    test "reports all-unrecognized input", %{token: token} do
      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/word-list/validate", %{"text" => "hello qwerty"})
        |> json_response(200)

      assert body["recognized"] == []
      assert body["unrecognized"] == ["hello", "qwerty"]
      assert body["hsk_level_hint"] == %{"suggested" => nil, "words" => []}
    end

    test "includes above_words and suggestion aliases when selected level is supplied", %{
      token: token
    } do
      for params <- [
            %{"text" => "苹果 猫", "selected_level" => 2},
            %{"text" => "苹果 猫", "hsk_level" => "2"}
          ] do
        body =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/custom/word-list/validate", params)
          |> json_response(200)

        hint = body["hsk_level_hint"]
        assert hint["suggested"] == 3
        assert hint["selected_level"] == 2
        assert hint["suggested_level"] == 3
        assert hint["above_words"] == ["苹果"]
        assert hint["above_count"] == 1
      end
    end

    test "validates Spanish word lists with CEFR levels and Latin-only tokens", %{token: token} do
      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/word-list/validate?language=es", %{
          "text" => "¿hola?, «madre», 你好 привет",
          "hsk_level" => "A1"
        })
        |> json_response(200)

      assert body["recognized"] == ["hola", "madre"]
      assert body["unrecognized"] == ["你好", "привет"]
      assert body["hsk_level_hint"]["selected_level"] == 1
      assert body["hsk_level_hint"]["suggested"] == 1
    end

    test "validates French word lists with CEFR levels and accented Latin tokens", %{
      token: token
    } do
      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/word-list/validate?language=fr", %{
          "text" => "«bonjour», école, 你好 привет",
          "hsk_level" => "A1"
        })
        |> json_response(200)

      assert body["recognized"] == ["bonjour", "école"]
      assert body["unrecognized"] == ["你好", "привет"]
      assert body["hsk_level_hint"]["selected_level"] == 1
      assert body["hsk_level_hint"]["suggested"] == 1
    end

    test "handles dictionary entries with nil HSK level without crashing", %{token: token} do
      dictionary_entry_fixture(%{simplified: "无级", pinyin: "wújí", hsk_level: nil})

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/word-list/validate", %{"text" => "苹果 无级"})
        |> json_response(200)

      assert body["recognized"] == ["苹果"]
      assert body["unrecognized"] == ["无级"]
      assert body["hsk_level_hint"]["suggested"] == 3
      assert body["hsk_level_hint"]["words"] == [%{"word" => "苹果", "level" => 3}]
    end

    test "safely ignores non-string list elements in text input", %{token: token} do
      for params <- [%{"text" => [%{}]}, %{"text" => [123, %{}]}, %{"text" => ["", %{}]}] do
        body =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/custom/word-list/validate", params)
          |> json_response(200)

        assert body == %{
                 "recognized" => [],
                 "unrecognized" => [],
                 "hsk_level_hint" => nil
               }
      end

      mixed =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/word-list/validate", %{"text" => [123, "猫"]})
        |> json_response(200)

      assert mixed["recognized"] == ["猫"]
      assert mixed["unrecognized"] == []
      assert mixed["hsk_level_hint"]["suggested"] == 2
    end

    test "accepts alias input keys and requires auth", %{token: token} do
      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/word-list/validate", %{"word_list_text" => "猫"})
        |> json_response(200)

      assert body["recognized"] == ["猫"]

      unauth =
        post(build_conn(), "/api/v1/custom/word-list/validate", %{"text" => "猫"})

      assert unauth.status == 401
      assert json_response(unauth, 401)["error"]["code"] == "unauthorized"
    end
  end

  describe "POST /api/v1/custom/requests" do
    test "creates a Spanish request with CEFR A1 and rejects out-of-range levels", %{
      user: user,
      token: token
    } do
      params = %{
        "kind" => "word_list",
        "format" => "story",
        "title" => "Mi casa",
        "word_list_text" => "hola madre",
        "hsk_level" => "A1",
        "vocab_preference" => "level",
        "voice" => "es-ES-ElviraNeural",
        "max_story_tokens" => 90
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests?language=es", params)

      assert conn.status == 201
      request = json_response(conn, 201)["request"]
      assert request["hskLevel"] == 1
      assert request["voice"] == "es-ES-ElviraNeural"
      assert request["wordList"] == ["hola", "madre"]
      assert CustomStories.get_request(request["id"]).language_code == "es"

      bad =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests?language=es", Map.put(params, "hsk_level", "7"))

      assert bad.status == 422
      assert json_response(bad, 422)["error"]["fields"] |> Map.has_key?("hsk_level")
      assert Accounts.get_user(user.id).credits == 60
    end

    test "creates a French request with CEFR A1 and rejects out-of-range levels", %{
      user: user,
      token: token
    } do
      params = %{
        "kind" => "word_list",
        "format" => "story",
        "title" => "Bonjour l'école",
        "word_list_text" => "bonjour école",
        "hsk_level" => "A1",
        "vocab_preference" => "level",
        "voice" => "fr-FR-DeniseNeural",
        "max_story_tokens" => 90
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests?language=fr", params)

      assert conn.status == 201
      request = json_response(conn, 201)["request"]
      assert request["hskLevel"] == 1
      assert request["voice"] == "fr-FR-DeniseNeural"
      assert request["wordList"] == ["bonjour", "école"]
      assert CustomStories.get_request(request["id"]).language_code == "fr"

      bad =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests?language=fr", Map.put(params, "hsk_level", "7"))

      assert bad.status == 422
      assert json_response(bad, 422)["error"]["fields"] |> Map.has_key?("hsk_level")
      assert Accounts.get_user(user.id).credits == 60
    end

    test "creates a word_list request, parses/discards word list, enqueues Oban, and deducts credits",
         %{user: user, token: token} do
      params = %{
        "kind" => "word_list",
        "format" => "story",
        "title" => "  My Cat  ",
        "prompt" => "",
        "word_list_text" => "苹果 猫 qwerty 旅游",
        "hsk_level" => 1,
        "vocab_preference" => "level",
        "voice" => @voice,
        "max_story_tokens" => 90
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", params)

      assert conn.status == 201
      body = json_response(conn, 201)
      assert Map.keys(body) == ["request"]

      request = body["request"]

      assert Map.keys(request) |> Enum.sort() ==
               Enum.sort([
                 "id",
                 "title",
                 "kind",
                 "format",
                 "prompt",
                 "hskLevel",
                 "maxStoryTokens",
                 "creditsCharged",
                 "vocabPreference",
                 "voice",
                 "wordList",
                 "tagIds",
                 "status",
                 "error",
                 "storyId",
                 "createdAt",
                 "updatedAt"
               ])

      assert is_integer(request["id"])
      assert request["title"] == "My Cat"
      assert request["kind"] == "word_list"
      assert request["format"] == "story"
      assert request["prompt"] == nil
      assert request["hskLevel"] == 1
      assert request["maxStoryTokens"] == 90
      assert request["creditsCharged"] == 90
      assert request["vocabPreference"] == "level"
      assert request["voice"] == @voice
      assert request["wordList"] == ["苹果", "猫", "旅游"]
      assert request["tagIds"] == []
      assert request["status"] == "queued"
      assert request["error"] == nil
      assert request["storyId"] == nil
      assert request["createdAt"] =~ ~r/^\d{4}-\d{2}-\d{2}T/
      assert request["updatedAt"] =~ ~r/^\d{4}-\d{2}-\d{2}T/

      assert [job] = all_enqueued(worker: GenerateStoryWorker)
      assert job.args["request_id"] == request["id"]

      assert Accounts.get_user(user.id).credits == 60
      db_request = CustomStories.get_request(request["id"])
      assert db_request.status == "queued"
      assert db_request.word_list == ["苹果", "猫", "旅游"]
      assert db_request.credits_charged == 90
    end

    test "supports known_words kind (forces empty word_list) and blank title/prompt -> nil", %{
      user: user,
      token: token
    } do
      ni = Vocabulary.get_dictionary_entry_by_simplified("猫", "māo")
      {:ok, _} = Vocabulary.mark_word(user.id, ni.id, "known")

      params = %{
        "kind" => "known_words",
        "format" => "dialogue",
        "title" => "   ",
        "prompt" => "  ",
        "word_list_text" => "苹果 猫",
        "hsk_level" => 2,
        "vocab_preference" => "level",
        "voice" => @voice,
        "max_story_tokens" => 90
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", params)

      assert conn.status == 201
      request = json_response(conn, 201)["request"]
      assert request["kind"] == "known_words"
      assert request["format"] == "dialogue"
      assert request["title"] == nil
      assert request["prompt"] == nil
      assert request["wordList"] == []

      db_request = CustomStories.get_request(request["id"])
      assert db_request.word_list == []
    end

    test "accepts tagIds for category-scoped known_words requests and serializes them", %{
      user: user,
      token: token
    } do
      cat = Vocabulary.get_dictionary_entry_by_simplified("猫", "māo")
      {:ok, _} = Vocabulary.mark_word(user.id, cat.id, "known")
      {:ok, animals} = Vocabulary.create_tag(user.id, "animals")
      {:ok, _} = Vocabulary.set_word_tags(user.id, cat.id, [animals.id])

      params = %{
        "kind" => "known_words",
        "format" => "story",
        "hsk_level" => 2,
        "vocab_preference" => "level",
        "voice" => @voice,
        "max_story_tokens" => 90,
        "tagIds" => [animals.id]
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", params)

      assert conn.status == 201
      request = json_response(conn, 201)["request"]
      assert request["kind"] == "known_words"
      assert request["wordList"] == []
      assert request["tagIds"] == [animals.id]

      db_request = CustomStories.get_request(request["id"])
      assert db_request.tag_ids == [animals.id]
    end

    test "rejects malformed or unowned tagIds with a 422 validation error", %{
      token: token
    } do
      other = user_fixture()
      {:ok, foreign} = Vocabulary.create_tag(other.id, "foreign")

      bad_type =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", %{
          "kind" => "word_list",
          "format" => "story",
          "word_list_text" => "猫",
          "hsk_level" => 2,
          "vocab_preference" => "level",
          "voice" => @voice,
          "tagIds" => %{"bad" => 1}
        })

      assert bad_type.status == 422
      assert json_response(bad_type, 422)["error"]["fields"] |> Map.has_key?("tag_ids")

      bad_string =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", %{
          "kind" => "word_list",
          "format" => "story",
          "word_list_text" => "猫",
          "hsk_level" => 2,
          "vocab_preference" => "level",
          "voice" => @voice,
          "tagIds" => "abc"
        })

      assert bad_string.status == 422
      assert json_response(bad_string, 422)["error"]["fields"] |> Map.has_key?("tag_ids")

      unowned =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", %{
          "kind" => "word_list",
          "format" => "story",
          "word_list_text" => "猫",
          "hsk_level" => 2,
          "vocab_preference" => "level",
          "voice" => @voice,
          "tagIds" => [foreign.id]
        })

      assert unowned.status == 422
      assert json_response(unowned, 422)["error"]["fields"] |> Map.has_key?("tag_ids")
    end

    test "supports prompt kind with trimmed prompt", %{token: token} do
      params = %{
        "kind" => "prompt",
        "format" => "story",
        "title" => "",
        "prompt" => "  A story about a cat  ",
        "hsk_level" => 1,
        "vocab_preference" => "level",
        "voice" => @voice,
        "max_story_tokens" => 90
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", params)

      assert conn.status == 201
      request = json_response(conn, 201)["request"]
      assert request["kind"] == "prompt"
      assert request["prompt"] == "A story about a cat"
      assert request["title"] == nil
    end

    test "maps validation errors to 422 fields", %{token: token} do
      base = %{
        "kind" => "word_list",
        "format" => "story",
        "title" => "T",
        "prompt" => "",
        "word_list_text" => "苹果",
        "hsk_level" => 1,
        "vocab_preference" => "level",
        "voice" => @voice,
        "max_story_tokens" => 90
      }

      cases = [
        {Map.put(base, "kind", "nope"), "kind"},
        {Map.put(base, "format", "nope"), "format"},
        {Map.put(base, "hsk_level", 99), "hsk_level"},
        {Map.put(base, "max_story_tokens", 10), "max_story_tokens"},
        {Map.put(base, "voice", "not-a-voice"), "voice"},
        {Map.put(base, "vocab_preference", "nope"), "vocab_preference"},
        {base |> Map.put("kind", "prompt") |> Map.put("prompt", ""), "prompt"},
        {base |> Map.put("kind", "word_list") |> Map.put("word_list_text", ""), "word_list"},
        {Map.put(base, "title", String.duplicate("a", 201)), "title"}
      ]

      for {params, field} <- cases do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/custom/requests", params)

        assert conn.status == 422, "expected 422 for #{field}"
        body = json_response(conn, 422)
        assert body["error"]["code"] == "validation_error"
        assert is_list(body["error"]["fields"][field]), "expected fields.#{field}"
        assert body["error"]["fields"][field] != []
      end

      assert Repo.aggregate(Request, :count, :id) == 0
    end

    test "rejects numeric suffix/non-integer values and accepts trimmed numeric strings", %{
      user: user,
      token: token
    } do
      base = %{
        "kind" => "word_list",
        "format" => "story",
        "title" => "T",
        "prompt" => "",
        "word_list_text" => "苹果",
        "hsk_level" => 1,
        "vocab_preference" => "level",
        "voice" => @voice,
        "max_story_tokens" => 90
      }

      invalid_cases = [
        {Map.put(base, "hsk_level", "1oops"), "hsk_level"},
        {Map.put(base, "hsk_level", 1.5), "hsk_level"},
        {Map.put(base, "hsk_level", %{}), "hsk_level"},
        {Map.put(base, "hsk_level", []), "hsk_level"},
        {Map.put(base, "max_story_tokens", "90abc"), "max_story_tokens"},
        {Map.put(base, "max_story_tokens", 90.5), "max_story_tokens"},
        {Map.put(base, "max_story_tokens", %{}), "max_story_tokens"},
        {Map.put(base, "max_story_tokens", []), "max_story_tokens"}
      ]

      for {params, field} <- invalid_cases do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/custom/requests", params)

        assert conn.status == 422, "expected 422 for #{field}"
        body = json_response(conn, 422)
        assert body["error"]["code"] == "validation_error"
        assert is_list(body["error"]["fields"][field])
      end

      assert Repo.aggregate(Request, :count, :id) == 0
      assert Accounts.get_user(user.id).credits == 150

      valid =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post(
          "/api/v1/custom/requests",
          base
          |> Map.put("hsk_level", " 2 ")
          |> Map.put("max_story_tokens", " 90 ")
        )

      assert valid.status == 201
      request = json_response(valid, 201)["request"]
      assert request["hskLevel"] == 2
      assert request["maxStoryTokens"] == 90
    end

    test "rejects non-string JSON field types with 422 instead of crashing or defaulting", %{
      token: token
    } do
      base = %{
        "kind" => "word_list",
        "format" => "story",
        "title" => "T",
        "prompt" => "",
        "word_list_text" => "苹果",
        "hsk_level" => 1,
        "vocab_preference" => "level",
        "voice" => @voice,
        "max_story_tokens" => 90
      }

      cases = [
        {Map.put(base, "kind", %{"x" => 1}), "kind"},
        {Map.put(base, "kind", 123), "kind"},
        {Map.put(base, "format", ["story"]), "format"},
        {Map.put(base, "title", %{}), "title"},
        {Map.put(base, "prompt", 123), "prompt"},
        {Map.put(base, "vocab_preference", %{}), "vocab_preference"},
        {Map.put(base, "voice", []), "voice"},
        {Map.put(base, "word_list_text", %{}), "word_list"},
        {Map.put(base, "word_list_text", [1, 2]), "word_list"}
      ]

      for {params, field} <- cases do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{token}")
          |> post("/api/v1/custom/requests", params)

        assert conn.status == 422, "expected 422 for #{field}"
        body = json_response(conn, 422)
        assert body["error"]["code"] == "validation_error"
        assert is_list(body["error"]["fields"][field]), "expected fields.#{field}"
        assert body["error"]["fields"][field] != []
      end

      assert Repo.aggregate(Request, :count, :id) == 0
    end

    test "returns 422 fields.terms_accepted when terms are not accepted" do
      user = user_fixture()
      {token, _} = Accounts.generate_mobile_token(user)

      params = %{
        "kind" => "word_list",
        "format" => "story",
        "word_list_text" => "苹果",
        "hsk_level" => 1,
        "voice" => @voice,
        "max_story_tokens" => 90
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", params)

      assert conn.status == 422
      body = json_response(conn, 422)
      fields = body["error"]["fields"]

      assert ["must accept the Terms of Service before generating a custom story"] =
               fields["terms_accepted"]

      assert Repo.aggregate(Request, :count, :id) == 0
      assert Accounts.get_user(user.id).credits == 150
    end

    test "returns 422 fields.credits when the user lacks credits" do
      user = user_fixture()
      {:ok, user} = Accounts.accept_terms(user)
      {:ok, user} = Accounts.update_credits(user, 10)
      {token, _} = Accounts.generate_mobile_token(user)

      params = %{
        "kind" => "word_list",
        "format" => "story",
        "word_list_text" => "苹果",
        "hsk_level" => 1,
        "voice" => @voice,
        "max_story_tokens" => 90
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", params)

      assert conn.status == 422
      body = json_response(conn, 422)
      fields = body["error"]["fields"]
      assert [message] = fields["credits"]
      assert message =~ "not enough credits"
      assert Accounts.get_user(user.id).credits == 10
      assert Repo.aggregate(Request, :count, :id) == 0
    end

    test "returns 422 fields.kind when known_words has no known words" do
      user = user_fixture()
      {:ok, user} = Accounts.accept_terms(user)
      {token, _} = Accounts.generate_mobile_token(user)

      params = %{
        "kind" => "known_words",
        "format" => "story",
        "hsk_level" => 2,
        "voice" => @voice,
        "max_story_tokens" => 90
      }

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> post("/api/v1/custom/requests", params)

      assert conn.status == 422
      fields = json_response(conn, 422)["error"]["fields"]
      assert [message] = fields["kind"]
      assert message =~ "at least one word"
    end

    test "requires authentication" do
      conn = post(build_conn(), "/api/v1/custom/requests", %{"kind" => "word_list"})
      assert conn.status == 401
      assert json_response(conn, 401)["error"]["code"] == "unauthorized"
    end
  end

  describe "GET /api/v1/custom/requests" do
    test "returns requests newest first with current credits", %{user: user, token: token} do
      {:ok, _} = Accounts.update_credits(user, 5000)
      {:ok, request1} = context_request(user, "First", 30)
      {:ok, request2} = context_request(user, "Second", 30)
      {:ok, request3} = context_request(user, "Third", 30)

      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/custom/requests")

      assert conn.status == 200
      body = json_response(conn, 200)
      assert Map.keys(body) |> Enum.sort() == ["credits", "requests"]
      assert body["credits"] == Accounts.get_user(user.id).credits

      assert Enum.map(body["requests"], & &1["id"]) == [request3.id, request2.id, request1.id]
      assert Enum.all?(body["requests"], &(&1["status"] == "queued"))
    end

    test "filters by language before applying limit", %{user: user, token: token} do
      {:ok, user} = Accounts.update_credits(user, 1000)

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
          "hsk_level" => 1,
          "max_story_tokens" => 30
        })

      for word <- ["苹果", "猫"] do
        {:ok, _} =
          CustomStories.create_request(user.id, %{
            "word_list" => word,
            "hsk_level" => 1,
            "max_story_tokens" => 30
          })
      end

      body =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/custom/requests?language=ru&limit=1")
        |> json_response(200)

      assert Enum.map(body["requests"], & &1["id"]) == [ru_request.id]
    end

    test "clamps limit to 1..50 and defaults to 10 for missing/invalid", %{
      user: user,
      token: token
    } do
      {:ok, _} = Accounts.update_credits(user, 100_000)

      for i <- 1..51 do
        {:ok, _} = context_request(user, "Req #{i}", 30)
      end

      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")

      assert length(
               json_response(get(auth, "/api/v1/custom/requests?limit=999"), 200)["requests"]
             ) == 50

      assert length(json_response(get(auth, "/api/v1/custom/requests?limit=0"), 200)["requests"]) ==
               1

      assert length(json_response(get(auth, "/api/v1/custom/requests?limit=2"), 200)["requests"]) ==
               2

      assert length(
               json_response(get(auth, "/api/v1/custom/requests?limit=abc"), 200)["requests"]
             ) == 10

      assert length(json_response(get(auth, "/api/v1/custom/requests"), 200)["requests"]) == 10
    end

    test "requires authentication" do
      conn = get(build_conn(), "/api/v1/custom/requests")
      assert conn.status == 401
    end
  end

  describe "GET /api/v1/custom/requests/:id" do
    test "returns the request for its owner and reflects status transitions", %{
      user: user,
      token: token
    } do
      {:ok, _} = Accounts.update_credits(user, 5000)
      auth = put_req_header(build_conn(), "authorization", "Bearer #{token}")

      {:ok, request} = context_request(user, "Queued", 90)

      queued =
        auth
        |> get("/api/v1/custom/requests/#{request.id}")
        |> json_response(200)

      assert queued["request"]["status"] == "queued"
      assert queued["request"]["storyId"] == nil
      assert queued["request"]["error"] == nil

      story =
        story_fixture(%{
          status: "published",
          source: "custom",
          author_id: user.id,
          cover_image_url: "custom/covers/request-story.svg"
        })

      {:ok, _} = CustomStories.attach_story(request, story.id)

      processing =
        auth
        |> get("/api/v1/custom/requests/#{request.id}")
        |> json_response(200)

      assert processing["request"]["status"] == "processing"
      assert processing["request"]["storyId"] == ContentIds.custom_story_id(story.id)

      CustomStories.mark_published_for_story(story)

      published =
        auth
        |> get("/api/v1/custom/requests/#{request.id}")
        |> json_response(200)

      assert published["request"]["status"] == "published"
      assert published["request"]["storyId"] == ContentIds.custom_story_id(story.id)

      {:ok, failed_request} = context_request(user, "Failed", 90)
      {:ok, failed} = CustomStories.mark_failed(failed_request, "generation failed")

      failed_body =
        auth
        |> get("/api/v1/custom/requests/#{failed.id}")
        |> json_response(200)

      assert failed_body["request"]["status"] == "failed"
      assert failed_body["request"]["error"] == "generation failed"
      assert failed_body["request"]["creditsCharged"] == 0
    end

    test "returns 404 for other users, malformed ids, and missing requests", %{
      token: token,
      user: user
    } do
      {:ok, request} = context_request(user, "Mine", 90)
      other = user_fixture()
      {other_token, _} = Accounts.generate_mobile_token(other)

      params = ["#{request.id}", "999999", "abc", "9223372036854775808"]

      for id <- params do
        conn =
          build_conn()
          |> put_req_header("authorization", "Bearer #{other_token}")
          |> get("/api/v1/custom/requests/#{id}")

        assert conn.status == 404
        assert json_response(conn, 404)["error"]["code"] == "not_found"
      end

      own =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> get("/api/v1/custom/requests/#{request.id}")

      assert own.status == 200
      assert json_response(own, 200)["request"]["id"] == request.id
    end

    test "requires authentication" do
      conn = get(build_conn(), "/api/v1/custom/requests/1")
      assert conn.status == 401
    end
  end

  defp context_request(user, title, max_tokens) do
    CustomStories.create_request(
      user.id,
      %{
        "kind" => "word_list",
        "format" => "story",
        "title" => title,
        "word_list" => ["苹果"],
        "hsk_level" => 1,
        "vocab_preference" => "level",
        "voice" => @voice,
        "max_story_tokens" => max_tokens
      },
      enqueue_fun: fn _ -> :ok end
    )
  end
end
