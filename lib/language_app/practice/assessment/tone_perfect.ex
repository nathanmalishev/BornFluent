defmodule LanguageApp.Practice.Assessment.TonePerfect do
  @moduledoc """
  TonePerfect adapter for `LanguageApp.Practice.Assessment`.

  Calls `POST <base_url>/v1/assess` with multipart form data (`audio`, `text`,
  `language`, `task`, optional `pinyin`) using `Req`. The API key is read from
  `TONEPERFECT_API_KEY` (injected into config at runtime) or `opts[:api_key]`;
  it is sent only in the `authorization` header and is never logged or returned
  in results/errors.

  ## Options

    * `:api_key` - override the configured/env key; `nil`/blank returns
      `{:error, {:toneperfect, :not_configured}}` without making a request
    * `:idempotency_key` - caller-generated UUID (a UUID is generated when
      absent); retries reuse the **same** key
    * `:task` - `"general"` (default), `"connected_speech"`, `"isolated_word"`
    * `:pinyin` - optional numeric/diacritic pinyin string
    * `:filename` / `:content_type` - multipart metadata (default
      `"recording.webm"` / `"audio/webm"`)
    * `:test_outcome` - sets `TonePerfect-Test-Outcome` in dev/test only
      (ignored in production)
    * `:req_options` - merged into `Req.post/2`/`Req.get/2` options (tests inject
      `plug: plug` to avoid real network calls)
    * configuration overrides: `:base_url`, `:open_timeout_ms`,
      `:receive_timeout_ms`, `:retry_count`, `:retry_delay_ms`, `:user_agent`

  ## Errors

  Non-2xx responses branch on `error.code` and return
  `{:error, {:toneperfect, reason, %{status: status, code: code, message: message}}}`
  where `reason` is e.g. `:invalid_api_key`, `:insufficient_credits`,
  `:rate_limit`, `:account_busy`, `:engine_unavailable`, `:invalid_audio`,
  `:invalid_reference`, `:timeout`, `:server_error`, ... HTTP 429/503/504 are
  retried up to `:retry_count` times with the same idempotency key; validation
  errors (4xx) are not retried.

  Free helpers `capabilities/1` and `lint/2` never send the API key and are
  intended for ops/authoring, not the assessment request path.
  """

  @behaviour LanguageApp.Practice.Assessment

  alias LanguageApp.Practice.Assessment

  @default_base_url "https://api.toneperfect.app"
  @default_open_timeout_ms 10_000
  @default_receive_timeout_ms 30_000
  @default_retry_count 1
  @default_retry_delay_ms 250
  @default_user_agent "language_app/1.0"
  @default_language "zh-CN"
  @default_task "general"
  @default_filename "recording.webm"
  @default_content_type "audio/webm"

  @retry_statuses [429, 503, 504]
  @score_keys [:overall, :pronunciation, :initial, :final, :tone, :fluency, :integrity]
  @config_keys [
    :api_key,
    :base_url,
    :open_timeout_ms,
    :receive_timeout_ms,
    :retry_count,
    :retry_delay_ms,
    :user_agent
  ]

  @impl true
  @spec assess(binary(), String.t(), keyword()) ::
          {:ok, Assessment.result()} | {:error, Assessment.error()}
  def assess(audio, text, opts \\ []) when is_binary(audio) and is_binary(text) do
    cfg = config(opts)

    with {:ok, api_key} <- fetch_api_key(cfg, opts) do
      idempotency_key = fetch_idempotency_key(opts)
      started_ms = System.monotonic_time(:millisecond)
      {url, req_options} = build_request(audio, text, api_key, idempotency_key, cfg, opts)

      retry_count = int_config(cfg, :retry_count, @default_retry_count)
      retry_delay = int_config(cfg, :retry_delay_ms, @default_retry_delay_ms)

      case do_request(url, req_options, retry_count, retry_delay) do
        {:ok, %Req.Response{status: status} = response} when status in 200..299 ->
          latency_ms = System.monotonic_time(:millisecond) - started_ms
          build_result(response, text, api_key, latency_ms)

        {:ok, %Req.Response{status: status, body: body}} ->
          http_error(status, body)

        {:error, reason} ->
          transport_error(reason)
      end
    end
  end

  @doc """
  Fetches `GET <base_url>/v1/capabilities` (free, no API key).

  Accepts `:base_url` and `:req_options` (plus config overrides). Returns
  `{:ok, map()}` or the same tagged error shape used by `assess/3`.
  """
  @spec capabilities(keyword()) :: {:ok, map()} | {:error, term()}
  def capabilities(opts \\ []) do
    cfg = config(opts)
    url = base_url(cfg) <> "/v1/capabilities"

    req_options =
      [
        headers: [
          {"accept", "application/json"},
          {"user-agent", user_agent(cfg)}
        ],
        receive_timeout: receive_timeout(cfg),
        connect_options: [timeout: open_timeout(cfg)],
        retry: false,
        decode_body: false
      ]
      |> Keyword.merge(req_options(opts))

    case Req.get(url, req_options) do
      {:ok, %Req.Response{status: status} = response} when status in 200..299 ->
        decode_success_response(response)

      {:ok, %Req.Response{status: status, body: body}} ->
        http_error(status, body)

      {:error, reason} ->
        transport_error(reason)
    end
  end

  @doc """
  Validates reference text with `POST <base_url>/v1/lint` (free, no API key).

  Returns `{:ok, map()}` or a tagged error. Not used in the assessment request
  path; intended for content authoring and ops checks.
  """
  @spec lint(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def lint(text, opts \\ []) when is_binary(text) do
    cfg = config(opts)
    url = base_url(cfg) <> "/v1/lint"

    req_options =
      [
        json: %{text: text, language: @default_language},
        headers: [
          {"accept", "application/json"},
          {"user-agent", user_agent(cfg)}
        ],
        receive_timeout: receive_timeout(cfg),
        connect_options: [timeout: open_timeout(cfg)],
        retry: false,
        decode_body: false
      ]
      |> Keyword.merge(req_options(opts))

    case Req.post(url, req_options) do
      {:ok, %Req.Response{status: status} = response} when status in 200..299 ->
        decode_success_response(response)

      {:ok, %Req.Response{status: status, body: body}} ->
        http_error(status, body)

      {:error, reason} ->
        transport_error(reason)
    end
  end

  ## Request building

  defp build_request(audio, text, api_key, idempotency_key, cfg, opts) do
    url = base_url(cfg) <> "/v1/assess"

    headers =
      [
        {"authorization", "Bearer " <> api_key},
        {"idempotency-key", idempotency_key},
        {"accept", "application/json"},
        {"user-agent", user_agent(cfg)}
      ]
      |> maybe_add_test_outcome(opts)

    filename = Keyword.get(opts, :filename, @default_filename)
    content_type = Keyword.get(opts, :content_type, @default_content_type)

    form =
      [
        audio: {audio, [filename: filename, content_type: content_type]},
        text: text,
        language: @default_language,
        task: Keyword.get(opts, :task) || @default_task
      ]
      |> maybe_put_form(:pinyin, blank_to_nil(Keyword.get(opts, :pinyin)))

    base_options = [
      form_multipart: form,
      headers: headers,
      receive_timeout: receive_timeout(cfg),
      connect_options: [timeout: open_timeout(cfg)],
      retry: false,
      decode_body: false
    ]

    {url, Keyword.merge(base_options, req_options(opts))}
  end

  defp maybe_add_test_outcome(headers, opts) do
    outcome = blank_to_nil(Keyword.get(opts, :test_outcome))

    cond do
      is_nil(outcome) ->
        headers

      dev_or_test?() ->
        headers ++ [{"toneperfect-test-outcome", to_string(outcome)}]

      true ->
        headers
    end
  end

  defp maybe_put_form(form, _key, nil), do: form
  defp maybe_put_form(form, key, value), do: form ++ [{key, value}]

  defp config(opts) do
    Assessment.config()
    |> Keyword.merge(Application.get_env(:language_app, __MODULE__, []))
    |> Keyword.merge(Keyword.take(opts, @config_keys))
  end

  defp fetch_api_key(cfg, opts) do
    key =
      cond do
        Keyword.has_key?(opts, :api_key) ->
          blank_to_nil(opts[:api_key])

        true ->
          blank_to_nil(cfg[:api_key]) || blank_to_nil(System.get_env("TONEPERFECT_API_KEY"))
      end

    case key do
      nil -> {:error, {:toneperfect, :not_configured}}
      key -> {:ok, key}
    end
  end

  defp fetch_idempotency_key(opts) do
    case blank_to_nil(Keyword.get(opts, :idempotency_key)) do
      nil -> Ecto.UUID.generate()
      key -> key
    end
  end

  defp base_url(cfg) do
    case blank_to_nil(Keyword.get(cfg, :base_url)) do
      nil -> @default_base_url
      url -> url
    end
    |> String.trim_trailing("/")
  end

  defp open_timeout(cfg), do: int_config(cfg, :open_timeout_ms, @default_open_timeout_ms)
  defp receive_timeout(cfg), do: int_config(cfg, :receive_timeout_ms, @default_receive_timeout_ms)
  defp user_agent(cfg), do: blank_to_nil(cfg[:user_agent]) || @default_user_agent

  defp int_config(cfg, key, default) do
    case Keyword.get(cfg, key) do
      value when is_integer(value) and value >= 0 -> value
      _ -> default
    end
  end

  defp req_options(opts) do
    req_opts = Keyword.get(opts, :req_options, [])

    case Keyword.get(opts, :plug) do
      nil -> req_opts
      plug -> Keyword.put_new(req_opts, :plug, plug)
    end
  end

  defp dev_or_test? do
    Code.ensure_loaded?(Mix) and function_exported?(Mix, :env, 0) and
      Mix.env() in [:dev, :test]
  end

  ## HTTP / retries

  defp do_request(url, req_options, retries_left, retry_delay) do
    case Req.post(url, req_options) do
      {:ok, %Req.Response{status: status}}
      when status in @retry_statuses and retries_left > 0 ->
        if retry_delay > 0, do: Process.sleep(retry_delay)
        do_request(url, req_options, retries_left - 1, retry_delay)

      result ->
        result
    end
  end

  defp decode_success_response(response) do
    case decode_body(response) do
      {:ok, body} ->
        {:ok, body}

      :error ->
        error_response(response.status, snippet(response.body))
    end
  end

  defp decode_body(%Req.Response{body: body}) when is_map(body), do: {:ok, body}

  defp decode_body(%Req.Response{body: body}) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{} = decoded} -> {:ok, decoded}
      _ -> :error
    end
  end

  defp decode_body(_response), do: :error

  defp build_result(%Req.Response{} = response, text, api_key, latency_ms) do
    case decode_body(response) do
      {:ok, body} ->
        {:ok,
         normalize_response(body, text, %{
           api_key: api_key,
           latency_ms: latency_ms,
           headers: response.headers
         })}

      :error ->
        error_response(response.status, snippet(response.body))
    end
  end

  defp error_response(status, body_snippet) do
    {:error, {:toneperfect, :invalid_response, %{status: status, body: body_snippet}}}
  end

  ## Error mapping

  defp http_error(status, body) do
    error = error_object(body)
    code = error["code"]
    message = error["message"]
    reason = classify(status, code)

    {:error, {:toneperfect, reason, %{status: status, code: code, message: message}}}
  end

  defp error_object(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> error_object(decoded)
      _ -> %{}
    end
  end

  defp error_object(%{"error" => %{} = error}), do: error
  defp error_object(%{} = map), do: map
  defp error_object(_), do: %{}

  defp classify(status, code) do
    case code do
      "invalid_api_key" -> :invalid_api_key
      "subscription_required" -> :subscription_required
      "subscription_past_due" -> :subscription_past_due
      "insufficient_credits" -> :insufficient_credits
      "idempotency_conflict" -> :idempotency_conflict
      "request_pending" -> :request_pending
      "idempotency_expired" -> :idempotency_expired
      "upload_too_large" -> :upload_too_large
      "invalid_content_type" -> :invalid_content_type
      "invalid_audio" -> :invalid_audio
      "invalid_reference" -> :invalid_reference
      "invalid_language" -> :invalid_language
      "missing_audio" -> :missing_audio
      "different_content" -> :different_content
      "rate_limit" -> :rate_limit
      "account_busy" -> :account_busy
      "free_capacity" -> :free_capacity
      "engine_unavailable" -> :engine_unavailable
      "gateway_busy" -> :gateway_busy
      "decoder_busy" -> :decoder_busy
      _ -> classify_status(status)
    end
  end

  defp classify_status(401), do: :invalid_api_key
  defp classify_status(402), do: :payment_required
  defp classify_status(409), do: :conflict
  defp classify_status(413), do: :upload_too_large
  defp classify_status(415), do: :invalid_content_type
  defp classify_status(422), do: :invalid_request
  defp classify_status(429), do: :rate_limit
  defp classify_status(504), do: :timeout
  defp classify_status(status) when status >= 500, do: :server_error
  defp classify_status(_), do: :http_error

  defp transport_error(%{reason: :timeout}), do: {:error, {:toneperfect, :timeout}}
  defp transport_error(:timeout), do: {:error, {:toneperfect, :timeout}}

  defp transport_error(%{reason: reason}) when is_atom(reason) do
    {:error, {:toneperfect, :network_error, %{reason: reason}}}
  end

  defp transport_error(%{reason: reason}) do
    {:error, {:toneperfect, :network_error, %{reason: inspect(reason, limit: 5)}}}
  end

  defp transport_error(reason) when is_atom(reason) do
    {:error, {:toneperfect, :network_error, %{reason: reason}}}
  end

  defp transport_error(reason) do
    {:error, {:toneperfect, :network_error, %{reason: inspect(reason, limit: 5)}}}
  end

  ## Response normalization

  defp normalize_response(body, text, meta) do
    billing = map_or_empty(body["billing"])

    %{
      provider: "toneperfect",
      request_id:
        first_non_nil([
          body["id"],
          body["request_id"],
          header_value(meta.headers, "x-request-id")
        ]),
      model_version: body["model_version"],
      engine_route: engine_route(body["engine_route"]),
      assessable?: assessable?(body),
      reason: body["reason"],
      warnings: as_list(body["warnings"]),
      duration_ms: duration_ms(body),
      credits: billing["credits"],
      latency_ms: meta.latency_ms,
      test?: test_response?(body, billing, meta.api_key),
      scores: normalize_scores(body["scores"]),
      syllables: normalize_syllables(body, text),
      status: body["status"],
      raw: body
    }
  end

  defp header_value(headers, name) when is_map(headers) do
    Map.get(headers, name)
  end

  defp header_value(headers, name) when is_list(headers) do
    Enum.find_value(headers, fn
      {key, value} ->
        if String.downcase(to_string(key)) == name, do: value

      _ ->
        nil
    end)
  end

  defp header_value(_, _), do: nil

  defp engine_route(%{"engine" => engine}), do: engine
  defp engine_route(%{engine: engine}), do: engine
  defp engine_route(engine) when is_binary(engine), do: engine
  defp engine_route(_), do: nil

  defp assessable?(body) do
    case Map.fetch(body, "assessable") do
      {:ok, value} -> value == true
      :error -> true
    end
  end

  defp duration_ms(body) do
    cond do
      is_number(body["duration_ms"]) ->
        round(body["duration_ms"])

      is_number(body["duration_seconds"]) ->
        round(body["duration_seconds"] * 1000)

      is_number(body["timing_ms"]) ->
        round(body["timing_ms"])

      is_map(body["timing_ms"]) and is_number(body["timing_ms"]["duration_ms"]) ->
        round(body["timing_ms"]["duration_ms"])

      true ->
        nil
    end
  end

  defp test_response?(body, billing, api_key) do
    body["test"] == true or billing["source"] == "test" or
      (is_binary(api_key) and String.starts_with?(api_key, "tp_test_"))
  end

  defp normalize_scores(%{} = scores) do
    Map.new(@score_keys, fn key ->
      {key, scores[Atom.to_string(key)]}
    end)
  end

  defp normalize_scores(_), do: Map.new(@score_keys, &{&1, nil})

  defp normalize_syllables(body, text) do
    words = as_list(body["words"]) |> Enum.filter(&is_map/1)
    syllables = as_list(body["syllables"]) |> Enum.filter(&is_map/1)

    case {words, syllables} do
      {[], []} ->
        []

      {[], _} ->
        syllables
        |> Enum.with_index()
        |> Enum.map(fn {syl, idx} -> build_syllable(%{}, syl, idx, text) end)

      {_, _} ->
        word_count = length(words)

        words
        |> Enum.with_index()
        |> Enum.map(fn {word, idx} ->
          build_syllable(word, match_syllable(syllables, idx, word_count), idx, text)
        end)
    end
  end

  defp match_syllable(syllables, idx, word_count) do
    by_index =
      Enum.find(syllables, fn syl ->
        is_integer(syl["index"]) and syl["index"] == idx
      end)

    cond do
      by_index -> by_index
      length(syllables) == word_count -> Enum.at(syllables, idx)
      true -> nil
    end
  end

  defp build_syllable(word, syl, idx, text) do
    word = map_or_empty(word)
    syl = map_or_empty(syl)
    components = map_or_empty(syl["components"])
    phones = as_list(word["phones"]) |> Enum.filter(&is_map/1)
    expected = map_or_empty(syl["expected"])

    {start_ms, end_ms} = span(syl, word)

    %{
      index: integer_index(syl["index"], idx),
      hanzi: hanzi(word["word"], syl["hanzi"], text, idx),
      pinyin: first_non_nil([word["pinyin"], expected["pinyin"], syl["pinyin"]]),
      start_ms: start_ms,
      end_ms: end_ms,
      initial:
        merge_component(
          phone(phones, "initial"),
          map_or_empty(components["initial"]),
          expected["initial"]
        ),
      final:
        merge_component(
          phone(phones, "final"),
          map_or_empty(components["final"]),
          expected["final"]
        ),
      tone:
        merge_component(
          phone(phones, "tone"),
          map_or_empty(components["tone"]),
          expected["tone"]
        ),
      score: first_non_nil([syl["score"], word["score"]]),
      decision: first_non_nil([syl["decision"], word["decision"]]),
      omitted: word["omitted"],
      omission_suspected: word["omission_suspected"],
      raw: %{"word" => word, "syllable" => syl}
    }
  end

  defp phone(phones, dimension) do
    Enum.find(phones, &(&1["dimension"] == dimension)) || %{}
  end

  defp merge_component(phone, component, expected_fallback) do
    %{
      expected: first_non_nil([component["expected"], phone["expected"], expected_fallback]),
      heard: first_non_nil([component["heard"], phone["heard"]]),
      score: first_non_nil([component["score"], phone["score"]]),
      decision: first_non_nil([component["decision"], phone["decision"]]),
      confidence: component["confidence"],
      alternatives: normalize_alternatives(component["alternatives"]),
      reason: first_non_nil([component["reason"], phone["reason"]]),
      flagged: phone["flagged"],
      agrees_with_prompt: component["agrees_with_prompt"],
      advice: component["advice"]
    }
  end

  defp normalize_alternatives(alternatives) when is_list(alternatives) do
    alternatives
    |> Enum.filter(&is_map/1)
    |> Enum.map(fn alt ->
      %{label: alt["label"], probability: alt["probability"]}
    end)
  end

  defp normalize_alternatives(_), do: []

  defp span(syl, word) do
    case syl["span_ms"] do
      [start_ms, end_ms] when is_number(start_ms) and is_number(end_ms) ->
        {start_ms, end_ms}

      _ ->
        start_ms = first_non_nil([syl["start_ms"], word["start_ms"]])
        end_ms = first_non_nil([syl["end_ms"], word["end_ms"]])
        {start_ms, end_ms}
    end
  end

  defp integer_index(index, _fallback) when is_integer(index), do: index
  defp integer_index(_, fallback), do: fallback

  defp hanzi(word_hanzi, syl_hanzi, text, idx) do
    case first_non_nil([word_hanzi, syl_hanzi, hanzi_at(text, idx)]) do
      nil -> ""
      value -> value
    end
  end

  defp hanzi_at(text, idx) when is_binary(text) do
    text
    |> String.graphemes()
    |> Enum.filter(&Regex.match?(~r/^\p{Han}$/u, &1))
    |> Enum.at(idx)
  end

  defp hanzi_at(_, _), do: nil

  ## Small helpers

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(value), do: value

  defp map_or_empty(%{} = map), do: map
  defp map_or_empty(_), do: %{}

  defp as_list(list) when is_list(list), do: list
  defp as_list(_), do: []

  defp first_non_nil(values) do
    Enum.find(values, &(not is_nil(&1)))
  end

  defp snippet(body) when is_binary(body), do: String.slice(body, 0, 200)
  defp snippet(body), do: body |> inspect(limit: 5) |> String.slice(0, 200)
end
