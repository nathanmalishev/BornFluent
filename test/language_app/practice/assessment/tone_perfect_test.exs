defmodule LanguageApp.Practice.Assessment.TonePerfectTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias LanguageApp.Practice.Assessment.TonePerfect

  @api_key "tp_test_secret_key_123"
  @base_url "https://api.toneperfect.test"

  defp base_opts(plug, extra \\ []) do
    Keyword.merge(
      [
        api_key: @api_key,
        base_url: @base_url,
        retry_delay_ms: 0,
        req_options: [plug: plug]
      ],
      extra
    )
  end

  defp json_response(conn, status, body) do
    conn
    |> Plug.Conn.put_resp_content_type("application/json")
    |> Plug.Conn.send_resp(status, Jason.encode!(body))
  end

  defp error_plug(parent, status, code) do
    fn conn ->
      send(parent, {:error_request, status, code})

      json_response(conn, status, %{
        "error" => %{"code" => code, "message" => "error from #{code}"}
      })
    end
  end

  defp nihao_response do
    %{
      "id" => "req_123",
      "assessable" => true,
      "status" => "ok",
      "reason" => nil,
      "warnings" => ["standby_engine"],
      "task" => "isolated_word",
      "language" => "zh-CN",
      "model_version" => "2026-01-15",
      "engine_route" => %{"engine" => "fallback", "reason" => "standby"},
      "duration_seconds" => 1.25,
      "billing" => %{"credits" => 1, "source" => "test"},
      "test" => true,
      "scores" => %{
        "overall" => 86,
        "pronunciation" => 86.4,
        "initial" => 91,
        "final" => 89,
        "tone" => 88,
        "fluency" => 90,
        "integrity" => 96
      },
      "words" => [
        %{
          "word" => "你",
          "pinyin" => "ni3",
          "score" => 88,
          "decision" => "no_correction",
          "start_ms" => 200,
          "end_ms" => 480,
          "omitted" => false,
          "omission_suspected" => false,
          "phones" => [
            %{
              "dimension" => "initial",
              "expected" => "n",
              "heard" => "n",
              "score" => 92,
              "decision" => "no_correction",
              "flagged" => false
            },
            %{
              "dimension" => "final",
              "expected" => "i",
              "heard" => "i",
              "score" => 90,
              "decision" => "no_correction",
              "flagged" => false
            },
            %{
              "dimension" => "tone",
              "expected" => 3,
              "heard" => 2,
              "score" => 93,
              "decision" => "no_correction",
              "flagged" => false
            }
          ]
        },
        %{
          "word" => "好",
          "pinyin" => "hao3",
          "score" => 86,
          "decision" => "no_correction",
          "start_ms" => 500,
          "end_ms" => 780,
          "phones" => [
            %{
              "dimension" => "initial",
              "expected" => "h",
              "heard" => "h",
              "score" => 90,
              "decision" => "no_correction"
            },
            %{
              "dimension" => "final",
              "expected" => "ao",
              "heard" => "ao",
              "score" => 88,
              "decision" => "no_correction"
            },
            %{
              "dimension" => "tone",
              "expected" => 3,
              "heard" => 3,
              "score" => 90,
              "decision" => "no_correction"
            }
          ]
        }
      ],
      "syllables" => [
        %{
          "index" => 0,
          "expected" => %{"pinyin" => "ni3", "initial" => "n", "final" => "i", "tone" => 3},
          "span_ms" => [210, 490],
          "score" => 88,
          "components" => %{
            "initial" => %{
              "expected" => "n",
              "heard" => "n",
              "agrees_with_prompt" => true,
              "score" => 92,
              "confidence" => "high",
              "alternatives" => [],
              "decision" => "no_correction",
              "advice" => nil
            },
            "final" => %{
              "expected" => "i",
              "heard" => "i",
              "agrees_with_prompt" => true,
              "score" => 90,
              "confidence" => "high",
              "alternatives" => [],
              "decision" => "no_correction",
              "advice" => nil
            },
            "tone" => %{
              "expected" => 3,
              "heard" => 2,
              "agrees_with_prompt" => false,
              "score" => 93,
              "confidence" => "high",
              "alternatives" => [
                %{"label" => 2, "probability" => 0.68},
                %{"label" => 3, "probability" => 0.27}
              ],
              "decision" => "no_correction",
              "advice" => nil
            }
          }
        },
        %{
          "index" => 1,
          "expected" => %{"pinyin" => "hao3", "initial" => "h", "final" => "ao", "tone" => 3},
          "span_ms" => nil,
          "score" => 86,
          "components" => %{
            "tone" => %{
              "expected" => 3,
              "heard" => 3,
              "agrees_with_prompt" => true,
              "score" => 90,
              "confidence" => "medium",
              "alternatives" => [%{"label" => 3, "probability" => 0.71}],
              "decision" => "no_correction",
              "advice" => "keep going"
            }
          }
        }
      ]
    }
  end

  describe "response normalization" do
    test "maps the full response fixture into the normalized result" do
      plug = fn conn ->
        Req.Test.json(conn, nihao_response())
      end

      assert {:ok, result} =
               TonePerfect.assess("audio", "你好", base_opts(plug, idempotency_key: "idem-1"))

      assert result.provider == "toneperfect"
      assert result.request_id == "req_123"
      assert result.model_version == "2026-01-15"
      assert result.engine_route == "fallback"
      assert result.assessable? == true
      assert result.reason == nil
      assert result.warnings == ["standby_engine"]
      assert result.duration_ms == 1250
      assert result.credits == 1
      assert result.test? == true
      assert is_integer(result.latency_ms) and result.latency_ms >= 0
      assert result.status == "ok"
      assert result.raw["id"] == "req_123"

      assert result.scores == %{
               overall: 86,
               pronunciation: 86.4,
               initial: 91,
               final: 89,
               tone: 88,
               fluency: 90,
               integrity: 96
             }

      assert [you, hao] = result.syllables

      assert you.index == 0
      assert you.hanzi == "你"
      assert you.pinyin == "ni3"
      # span_ms from syllables[] wins over words[].start_ms/end_ms
      assert {you.start_ms, you.end_ms} == {210, 490}
      assert you.score == 88
      assert you.decision == "no_correction"
      assert you.initial.expected == "n"
      assert you.initial.heard == "n"
      assert you.initial.score == 92
      assert you.initial.decision == "no_correction"
      assert you.initial.confidence == "high"
      assert you.final.expected == "i"
      assert you.final.score == 90
      assert you.tone.expected == 3
      assert you.tone.heard == 2
      assert you.tone.score == 93
      assert you.tone.decision == "no_correction"
      assert you.tone.confidence == "high"
      assert you.tone.agrees_with_prompt == false
      assert you.tone.advice == nil

      assert you.tone.alternatives == [
               %{label: 2, probability: 0.68},
               %{label: 3, probability: 0.27}
             ]

      assert you.raw["word"]["word"] == "你"
      assert you.raw["syllable"]["index"] == 0

      # Missing span_ms falls back to words[].start_ms/end_ms
      assert hao.index == 1
      assert hao.hanzi == "好"
      assert hao.pinyin == "hao3"
      assert {hao.start_ms, hao.end_ms} == {500, 780}
      # Missing component in syllables[] falls back to words[].phones[]
      assert hao.initial.expected == "h"
      assert hao.final.expected == "ao"
      assert hao.tone.advice == "keep going"
      assert hao.tone.confidence == "medium"
    end

    test "tolerates compact test-fixture nulls without crashing" do
      body = %{
        "id" => "req_fixture",
        "assessable" => true,
        "status" => "ok",
        "reason" => nil,
        "warnings" => [],
        "model_version" => "fixture",
        "test" => true,
        "billing" => %{"credits" => 0, "source" => "test"},
        "duration_seconds" => 0.8,
        "scores" => %{
          "overall" => 74,
          "pronunciation" => 74,
          "initial" => nil,
          "final" => nil,
          "tone" => 76,
          "fluency" => nil,
          "integrity" => 90
        },
        "words" => [
          %{
            "word" => "你",
            "pinyin" => nil,
            "score" => 74,
            "decision" => "uncertain",
            "start_ms" => 100,
            "end_ms" => 300,
            "phones" => [
              %{
                "dimension" => "tone",
                "expected" => nil,
                "heard" => nil,
                "score" => 76,
                "decision" => "uncertain"
              }
            ]
          },
          %{
            "word" => "好",
            "pinyin" => nil,
            "score" => 74,
            "decision" => "uncertain",
            "start_ms" => 320,
            "end_ms" => 520,
            "phones" => []
          }
        ]
      }

      plug = fn conn -> Req.Test.json(conn, body) end

      assert {:ok, result} = TonePerfect.assess("audio", "你好", base_opts(plug))
      assert result.test? == true
      assert result.credits == 0
      assert result.engine_route == nil
      assert result.scores.initial == nil
      assert result.scores.tone == 76

      assert [you, hao] = result.syllables
      assert you.pinyin == nil
      assert you.tone.expected == nil
      assert you.tone.heard == nil
      assert you.tone.score == 76
      assert you.tone.decision == "uncertain"
      assert you.tone.alternatives == []
      assert {you.start_ms, you.end_ms} == {100, 300}
      assert hao.pinyin == nil
      assert hao.initial.expected == nil
      assert hao.tone.heard == nil
      assert {hao.start_ms, hao.end_ms} == {320, 520}
    end

    test "treats assessable: false (HTTP 200) as an ok result with reason" do
      body = %{
        "id" => "req_unassessable",
        "assessable" => false,
        "status" => "unassessable",
        "reason" => "no_speech",
        "warnings" => [],
        "billing" => %{"credits" => 0, "source" => "plan"},
        "scores" => %{
          "overall" => nil,
          "pronunciation" => nil,
          "initial" => nil,
          "final" => nil,
          "tone" => nil,
          "fluency" => nil,
          "integrity" => nil
        }
      }

      plug = fn conn -> Req.Test.json(conn, body) end

      assert {:ok, result} = TonePerfect.assess("audio", "你好", base_opts(plug))
      assert result.assessable? == false
      assert result.reason == "no_speech"
      assert result.credits == 0
      assert result.syllables == []
      assert Enum.all?(Map.values(result.scores), &is_nil/1)
    end

    test "normalizes syllables-only responses and preserves index order" do
      body = %{
        "assessable" => true,
        "syllables" => [
          %{
            "index" => 0,
            "expected" => %{"pinyin" => "ni3", "tone" => 3},
            "span_ms" => [10, 90],
            "components" => %{"tone" => %{"expected" => 3, "heard" => 2, "score" => 93}}
          },
          %{
            "index" => 1,
            "expected" => %{"pinyin" => "hao3", "tone" => 3},
            "span_ms" => [100, 190],
            "components" => %{"tone" => %{"expected" => 3, "heard" => 3, "score" => 90}}
          }
        ],
        "scores" => %{"overall" => 86}
      }

      plug = fn conn -> Req.Test.json(conn, body) end

      assert {:ok, result} = TonePerfect.assess("audio", "你好", base_opts(plug))
      assert Enum.map(result.syllables, & &1.hanzi) == ["你", "好"]
      assert Enum.map(result.syllables, & &1.pinyin) == ["ni3", "hao3"]
      assert Enum.map(result.syllables, & &1.tone.heard) == [2, 3]
      assert result.scores.overall == 86
      assert result.scores.tone == nil
    end
  end

  describe "request shape" do
    test "sends auth, idempotency, multipart fields and test-outcome headers" do
      parent = self()

      plug = fn conn ->
        upload = conn.body_params["audio"]

        send(parent, {:request, conn, Map.new(conn.req_headers), upload})
        Req.Test.json(conn, nihao_response())
      end

      audio = <<"OggS-fake-audio">>

      opts =
        base_opts(plug,
          idempotency_key: "idem-shape",
          task: "isolated_word",
          pinyin: "ni3 hao3",
          filename: "nihao.ogg",
          content_type: "audio/ogg",
          test_outcome: "insufficient_credits",
          user_agent: "test-agent/1.0"
        )

      assert {:ok, _result} = TonePerfect.assess(audio, "你好", opts)

      assert_receive {:request, conn, headers, upload}

      assert conn.method == "POST"
      assert conn.request_path == "/v1/assess"

      assert headers["authorization"] == "Bearer " <> @api_key
      assert headers["idempotency-key"] == "idem-shape"
      assert headers["accept"] == "application/json"
      assert headers["user-agent"] == "test-agent/1.0"
      assert headers["toneperfect-test-outcome"] == "insufficient_credits"
      assert headers["content-type"] =~ "multipart/form-data; boundary="

      assert conn.body_params["text"] == "你好"
      assert conn.body_params["language"] == "zh-CN"
      assert conn.body_params["task"] == "isolated_word"
      assert conn.body_params["pinyin"] == "ni3 hao3"

      assert upload.filename == "nihao.ogg"
      assert upload.content_type == "audio/ogg"
      assert File.read!(upload.path) == audio
    end

    test "omits optional pinyin and test-outcome headers when not provided" do
      parent = self()

      plug = fn conn ->
        send(parent, {:headers, Map.new(conn.req_headers), conn.body_params})
        Req.Test.json(conn, nihao_response())
      end

      assert {:ok, _result} =
               TonePerfect.assess("audio", "你好", base_opts(plug, task: "connected_speech"))

      assert_receive {:headers, headers, params}

      refute Map.has_key?(headers, "toneperfect-test-outcome")
      refute Map.has_key?(params, "pinyin")
      assert params["task"] == "connected_speech"
      assert params["language"] == "zh-CN"
      assert headers["idempotency-key"] =~ ~r/^[0-9a-f-]{36}$/
    end

    test "returns :not_configured without making a request when no key is set" do
      parent = self()

      plug = fn conn ->
        send(parent, :called)
        Req.Test.json(conn, nihao_response())
      end

      for missing <- [nil, "", "   "] do
        assert {:error, {:toneperfect, :not_configured}} =
                 TonePerfect.assess("audio", "你好",
                   api_key: missing,
                   base_url: @base_url,
                   req_options: [plug: plug]
                 )
      end

      refute_receive :called
    end
  end

  describe "error mapping" do
    test "maps HTTP errors by error.code and keeps status/code details" do
      parent = self()

      cases = [
        {401, "invalid_api_key", :invalid_api_key},
        {402, "insufficient_credits", :insufficient_credits},
        {402, "subscription_required", :subscription_required},
        {409, "idempotency_conflict", :idempotency_conflict},
        {422, "invalid_audio", :invalid_audio},
        {422, "invalid_reference", :invalid_reference},
        {429, "rate_limit", :rate_limit},
        {503, "engine_unavailable", :engine_unavailable},
        {503, "gateway_busy", :gateway_busy},
        {504, "proxy_timeout", :timeout},
        {500, "internal_error", :server_error}
      ]

      for {status, code, expected_reason} <- cases do
        plug = error_plug(parent, status, code)

        assert {:error, {:toneperfect, ^expected_reason, details}} =
                 TonePerfect.assess("audio", "你好", base_opts(plug, retry_count: 0))

        assert details.status == status
        assert details.code == code
        assert details.message == "error from #{code}"
        refute inspect(details) =~ @api_key
        assert_receive {:error_request, ^status, ^code}
      end
    end

    test "maps transport timeouts and network errors" do
      timeout_plug = fn conn -> Req.Test.transport_error(conn, :timeout) end

      assert {:error, {:toneperfect, :timeout}} =
               TonePerfect.assess("audio", "你好", base_opts(timeout_plug))

      refused_plug = fn conn -> Req.Test.transport_error(conn, :econnrefused) end

      assert {:error, {:toneperfect, :network_error, %{reason: :econnrefused}}} =
               TonePerfect.assess("audio", "你好", base_opts(refused_plug))
    end

    test "returns :invalid_response for a 200 with non-JSON body" do
      plug = fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, "not-json")
      end

      assert {:error, {:toneperfect, :invalid_response, %{status: 200}}} =
               TonePerfect.assess("audio", "你好", base_opts(plug))
    end

    test "never leaks the api key in results, errors or logs" do
      parent = self()
      plug = error_plug(parent, 402, "insufficient_credits")

      log =
        capture_log(fn ->
          assert {:error, error} =
                   TonePerfect.assess("audio", "你好", base_opts(plug, retry_count: 0))

          refute inspect(error) =~ @api_key
          refute inspect(error) =~ "tp_test_"
        end)

      refute log =~ @api_key
      refute log =~ "tp_test_"

      ok_plug = fn conn -> Req.Test.json(conn, nihao_response()) end
      assert {:ok, result} = TonePerfect.assess("audio", "你好", base_opts(ok_plug))
      refute inspect(result) =~ @api_key
      refute inspect(result) =~ "tp_test_"
    end
  end

  describe "retries" do
    test "retries once on 503 with the same idempotency key and succeeds" do
      parent = self()
      counter = start_supervised!({Agent, fn -> 0 end})

      plug = fn conn ->
        count = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)
        send(parent, {:call, count, Map.new(conn.req_headers)})

        if count == 1 do
          json_response(conn, 503, %{
            "error" => %{"code" => "engine_unavailable", "message" => "busy"}
          })
        else
          Req.Test.json(conn, nihao_response())
        end
      end

      assert {:ok, %{assessable?: true}} =
               TonePerfect.assess(
                 "audio",
                 "你好",
                 base_opts(plug, idempotency_key: "idem-retry", retry_count: 1)
               )

      assert_receive {:call, 1, first_headers}
      assert_receive {:call, 2, second_headers}
      assert first_headers["idempotency-key"] == "idem-retry"
      assert second_headers["idempotency-key"] == "idem-retry"
      refute Map.has_key?(first_headers, "toneperfect-test-outcome")
      assert Agent.get(counter, & &1) == 2
    end

    test "retries on 429 and 504 too" do
      for {status, code, expected_reason} <- [
            {429, "rate_limit", :rate_limit},
            {504, "proxy_timeout", :timeout}
          ] do
        counter =
          start_supervised!(%{
            id: "counter-#{status}",
            start: {Agent, :start_link, [fn -> 0 end]}
          })

        plug = fn conn ->
          count = Agent.get_and_update(counter, fn n -> {n + 1, n + 1} end)

          if count == 1 do
            json_response(conn, status, %{
              "error" => %{"code" => code, "message" => "retry me"}
            })
          else
            json_response(conn, status, %{
              "error" => %{"code" => code, "message" => "still failing"}
            })
          end
        end

        assert {:error, {:toneperfect, ^expected_reason, %{status: ^status}}} =
                 TonePerfect.assess(
                   "audio",
                   "你好",
                   base_opts(plug, idempotency_key: "idem-#{status}", retry_count: 1)
                 )

        assert Agent.get(counter, & &1) == 2
      end
    end

    test "does not retry 4xx validation errors" do
      counter = start_supervised!({Agent, fn -> 0 end})

      plug = fn conn ->
        Agent.update(counter, &(&1 + 1))

        json_response(conn, 422, %{
          "error" => %{"code" => "invalid_audio", "message" => "too short"}
        })
      end

      assert {:error, {:toneperfect, :invalid_audio, %{status: 422}}} =
               TonePerfect.assess(
                 "audio",
                 "你好",
                 base_opts(plug, idempotency_key: "idem-422", retry_count: 1)
               )

      assert Agent.get(counter, & &1) == 1
    end
  end

  describe "free helpers" do
    test "capabilities/1 calls GET /v1/capabilities without the api key" do
      parent = self()

      plug = fn conn ->
        send(parent, {:capabilities, conn.method, conn.request_path, Map.new(conn.req_headers)})
        Req.Test.json(conn, %{"language" => "zh-CN", "status" => "experimental"})
      end

      assert {:ok, %{"language" => "zh-CN", "status" => "experimental"}} =
               TonePerfect.capabilities(
                 api_key: @api_key,
                 base_url: @base_url,
                 req_options: [plug: plug]
               )

      assert_receive {:capabilities, "GET", "/v1/capabilities", headers}
      refute Map.has_key?(headers, "authorization")
    end

    test "lint/2 posts JSON text without the api key" do
      parent = self()

      plug = fn conn ->
        send(
          parent,
          {:lint, conn.method, conn.request_path, Map.new(conn.req_headers), conn.body_params}
        )

        Req.Test.json(conn, %{"ok" => true, "units" => [%{"hanzi" => "你好"}]})
      end

      assert {:ok, %{"ok" => true}} =
               TonePerfect.lint("你好",
                 api_key: @api_key,
                 base_url: @base_url,
                 req_options: [plug: plug]
               )

      assert_receive {:lint, "POST", "/v1/lint", headers, params}
      refute Map.has_key?(headers, "authorization")
      assert params == %{"text" => "你好", "language" => "zh-CN"}
    end
  end
end
