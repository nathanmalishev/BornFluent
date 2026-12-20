defmodule LanguageApp.Content.DeepSeekTest do
  # Named Fake Agent is shared under the module name; keep this file sync.
  use ExUnit.Case, async: false

  alias LanguageApp.Content.{DeepSeek, Prompts}
  alias LanguageApp.Content.DeepSeek.{Client, Fake}
  alias LanguageApp.ContentFixtures

  describe "configuration" do
    test "base_url, model and verifier_model default and honor overrides" do
      assert DeepSeek.base_url([]) == "https://api.deepseek.com"
      assert DeepSeek.base_url(base_url: "https://example.test/") == "https://example.test"
      assert DeepSeek.model([]) == "deepseek-flash"
      assert DeepSeek.model(model: "custom-model") == "custom-model"
      assert DeepSeek.verifier_model([]) == "deepseek-v4-pro"
      assert DeepSeek.verifier_model(verifier_model: "other-verifier") == "other-verifier"
      assert DeepSeek.adapter([]) == Client
      assert DeepSeek.adapter(adapter: Fake) == Fake
    end

    test "generate_story/2 returns missing_api_key without calling the network when key is blank" do
      assert {:error, :missing_api_key} = Client.generate_story(1, api_key: "")

      assert {:error, :missing_api_key} =
               Client.verify_story(ContentFixtures.valid_story(), 1, api_key: "")

      assert {:error, :missing_api_key} = Client.lookup_words(["你好"], api_key: "")
    end
  end

  describe "Client request/response helpers" do
    test "build_request_body/3 builds an OpenAI-compatible JSON-object request" do
      messages = [%{role: "user", content: "hi"}]

      body =
        Client.build_request_body("deepseek-flash", messages, temperature: 0.3, max_tokens: 512)

      assert body == %{
               model: "deepseek-flash",
               messages: messages,
               response_format: %{type: "json_object"},
               temperature: 0.3,
               max_tokens: 512,
               stream: false
             }
    end

    test "build_request_body/3 passes optional thinking/reasoning_effort controls" do
      body =
        Client.build_request_body("deepseek-v4-pro", [],
          temperature: 0.0,
          max_tokens: 32_768,
          thinking: %{type: "disabled"},
          reasoning_effort: "low"
        )

      assert body.thinking == %{type: "disabled"}
      assert body.reasoning_effort == "low"
      assert body.model == "deepseek-v4-pro"
      assert body.max_tokens == 32_768

      plain = Client.build_request_body("deepseek-flash", [], [])
      refute Map.has_key?(plain, :thinking)
      refute Map.has_key?(plain, :reasoning_effort)
    end

    test "lookup_words/2 posts batched words and decodes the JSON object" do
      parent = self()

      plug = fn conn ->
        send(parent, {:lookup_request, conn.method, conn.request_path})

        body =
          Jason.encode!(%{
            "choices" => [
              %{
                "finish_reason" => "stop",
                "message" => %{
                  "content" =>
                    Jason.encode!(%{
                      "words" => [
                        %{
                          "simplified" => "躺平",
                          "pinyin" => "tǎng píng",
                          "definitions" => ["to lie flat"],
                          "hsk_level" => 7
                        }
                      ]
                    })
                }
              }
            ]
          })

        Plug.Conn.send_resp(conn, 200, body)
      end

      assert {:ok, %{"words" => [%{"simplified" => "躺平"}]}} =
               Client.lookup_words(["躺平"],
                 api_key: "test-key",
                 base_url: "https://example.test",
                 req_options: [plug: plug]
               )

      assert_receive {:lookup_request, "POST", "/chat/completions"}
    end

    test "decode_completion_body/1 extracts choices[0].message.content JSON" do
      body = %{
        "choices" => [
          %{
            "message" => %{
              "role" => "assistant",
              "content" => "{\"title_zh\":\"你好\",\"ok\":true}"
            }
          }
        ]
      }

      assert {:ok, %{"title_zh" => "你好", "ok" => true}} = Client.decode_completion_body(body)
    end

    test "returns the original truncation error when fallback would repeat the same request" do
      parent = self()

      plug = fn conn ->
        send(parent, :request)

        body =
          Jason.encode!(%{
            "choices" => [
              %{
                "finish_reason" => "length",
                "message" => %{"content" => "", "reasoning_content" => "long reasoning"}
              }
            ]
          })

        Plug.Conn.send_resp(conn, 200, body)
      end

      assert {:error, {:response_truncated, _}} =
               Client.generate_story(1,
                 api_key: "test-key",
                 base_url: "https://example.test",
                 max_tokens: 32_768,
                 req_options: [plug: plug]
               )

      assert_receive :request
      refute_receive :request
    end

    test "retries a truncated story once with the full output budget" do
      agent = start_supervised!({Agent, fn -> 0 end})

      plug = fn conn ->
        count = Agent.get_and_update(agent, fn n -> {n + 1, n + 1} end)

        body =
          if count == 1 do
            Jason.encode!(%{
              "choices" => [
                %{
                  "finish_reason" => "length",
                  "message" => %{"content" => "", "reasoning_content" => "long reasoning"}
                }
              ]
            })
          else
            Jason.encode!(%{
              "choices" => [
                %{
                  "finish_reason" => "stop",
                  "message" => %{"content" => ~s({"title_zh":"你好"})}
                }
              ]
            })
          end

        Plug.Conn.send_resp(conn, 200, body)
      end

      assert {:ok, %{"title_zh" => "你好"}} =
               Client.generate_story(1,
                 api_key: "test-key",
                 base_url: "https://example.test",
                 max_tokens: 512,
                 req_options: [plug: plug]
               )

      assert Agent.get(agent, & &1) == 2
    end

    test "returns clear errors for invalid JSON and unexpected bodies" do
      invalid = %{"choices" => [%{"message" => %{"content" => "not json"}}]}
      assert {:error, {:invalid_json, "not json"}} = Client.decode_completion_body(invalid)

      non_object = %{"choices" => [%{"message" => %{"content" => "[1,2]"}}]}
      assert {:error, {:invalid_json, "[1,2]"}} = Client.decode_completion_body(non_object)

      assert {:error, {:unexpected_response, _}} =
               Client.decode_completion_body(%{"choices" => []})

      truncated = %{
        "choices" => [%{"finish_reason" => "length", "message" => %{"content" => ""}}]
      }

      assert {:error, {:response_truncated, _}} = Client.decode_completion_body(truncated)

      assert {:error, {:unexpected_response, _}} = Client.decode_completion_body(%{})
    end
  end

  describe "Prompts" do
    test "story prompt includes level guidance, allowed/target words, safety and schema" do
      messages =
        Prompts.story_generation_messages(1,
          allowed_words: ["今天", "是"],
          target_words: ["公园"],
          feedback: "word 公园 is HSK 2"
        )

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
      assert system =~ "HSK 3.0"
      refute system =~ "response_format"
      assert system =~ "JSON"
      assert system =~ "Safety"
      assert system =~ "Exactly 3 chapters"
      assert system =~ "4 to 6 sentences"
      assert system =~ "characters"
      assert system =~ "\"speaker\""
      assert system =~ "role noun"
      assert system =~ "GENDER FROM CONTEXT"
      assert system =~ "narrator_gender"
      assert system =~ ~s("gender": "female")
      assert system =~ "爸爸"
      assert system =~ "妈妈"

      assert user =~ "HSK 1"
      assert user =~ "今天、是"
      assert user =~ "公园"
      assert user =~ "word 公园 is HSK 2"
      assert user =~ "4 to 12 Chinese characters"
    end

    test "partial word list wording is used for higher levels" do
      messages =
        Prompts.story_generation_messages(7,
          allowed_words: ["今天"],
          partial_word_list: true,
          core_level: 4
        )

      [_, %{content: user}] = messages
      assert user =~ "Core vocabulary reference (HSK levels 1-4"
      assert user =~ "HSK level 7"
    end

    test "word lookup prompt includes every requested word and strict JSON schema" do
      messages = Prompts.word_lookup_messages(["躺平", "佛系", "躺平", " "])

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
      assert system =~ Prompts.word_lookup_prompt_version()
      assert system =~ "one entry for EVERY requested word"
      assert system =~ "\"words\""
      assert system =~ "\"pinyin\""
      assert system =~ "\"definitions\""
      assert system =~ "\"hsk_level\""
      assert user =~ "躺平"
      assert user =~ "佛系"
      refute user =~ "躺平\",\"躺平"
    end

    test "verification prompt is independent, includes story JSON, level and schema" do
      story = ContentFixtures.valid_story()

      messages =
        Prompts.verification_messages(story, 1, stats: %{total_tokens: 50}, target_words: ["今天"])

      assert [%{role: "system", content: system}, %{role: "user", content: user}] = messages
      assert system =~ "independent"
      assert system =~ "You did NOT write this story"
      assert system =~ "pinyin"
      assert system =~ "translation"
      assert system =~ "Safety"
      assert system =~ "\"passed\""
      assert system =~ "characters"
      assert system =~ "speaker"
      assert system =~ "Gender consistency"
      assert system =~ "narrator_gender"

      assert user =~ "HSK level 1"
      assert user =~ "total_tokens"
      assert user =~ "\"title_zh\""
      assert user =~ "今天"
      assert user =~ "Review the following Mandarin graded-reader story"
      refute system =~ "You write original"
    end
  end

  describe "Fake adapter" do
    setup do
      start_supervised!(Fake)
      :ok
    end

    test "scripts story and verify responses and records calls" do
      good_story = ContentFixtures.valid_story()
      verification = %{"passed" => true, "score" => 95, "issues" => [], "summary" => "good"}

      Fake.set(story: [good_story], verify: [verification])

      assert {:ok, ^good_story} =
               DeepSeek.generate_story(1, adapter: Fake, feedback: "fix it", target_words: ["今天"])

      assert {:ok, %{"passed" => true, "score" => 95}} =
               DeepSeek.verify_story(good_story, 1, adapter: Fake)

      calls = Fake.calls()
      assert [story_call, verify_call] = calls
      assert story_call.type == :story
      assert story_call.level == 1
      assert story_call.feedback == "fix it"
      assert story_call.target_words == ["今天"]

      assert verify_call.type == :verify
      assert verify_call.level == 1
      assert verify_call.input == {good_story, 1}
    end

    test "scripts batched word lookups and records lookup calls" do
      response = %{
        "words" => [
          %{"simplified" => "躺平", "pinyin" => "tǎng píng", "definitions" => ["lie flat"]}
        ]
      }

      Fake.set(lookup: [response])

      assert {:ok, ^response} =
               DeepSeek.lookup_words(["躺平", "佛系"], adapter: Fake, model: "lookup-model")

      assert [call] = Fake.calls()
      assert call.type == :lookup
      assert call.input == ["躺平", "佛系"]
      assert call.opts[:model] == "lookup-model"
    end

    test "supports error tuples, functions and exhausts lists" do
      Fake.set(
        story: [
          {:error, :rate_limited},
          fn _level, opts -> %{"feedback" => Keyword.get(opts, :feedback)} end
        ]
      )

      assert {:error, :rate_limited} = DeepSeek.generate_story(2, adapter: Fake)

      assert {:ok, %{"feedback" => "again"}} =
               DeepSeek.generate_story(2, adapter: Fake, feedback: "again")

      assert {:error, :fake_exhausted} = DeepSeek.generate_story(2, adapter: Fake)
    end
  end
end
