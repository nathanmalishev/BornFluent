defmodule LanguageApp.Content.DeepSeek.Client do
  @moduledoc """
  Real DeepSeek client using `Req` (OpenAI-compatible chat completions).

  `POST <base_url>/chat/completions` with `Authorization: Bearer <api_key>`,
  JSON body including `response_format: %{type: "json_object"}`,
  then extracts and JSON-decodes `choices[0].message.content`.

  Errors are returned as tagged tuples rather than raised:

    * `{:error, :missing_api_key}`
    * `{:error, :timeout}`
    * `{:error, {:http_error, status, body_snippet}}`
    * `{:error, {:request_failed, reason}}`
    * `{:error, {:invalid_json, content_snippet}}`
    * `{:error, {:unexpected_response, body_snippet}}`

  Transient HTTP failures (408/409/425/429/5xx) and transport errors are
  retried by `Req` (`retry: :transient`, `max_retries: 2` by default) with
  bounded receive/connect timeouts. `Req` is configured with `retry: false`
  when `:req_options` explicitly disables retries (used for tests).
  """

  @behaviour LanguageApp.Content.DeepSeek

  alias LanguageApp.Content.DeepSeek
  alias LanguageApp.Languages

  @default_receive_timeout 120_000
  @default_connect_timeout 15_000
  @default_max_tokens 32_768
  @default_verifier_max_tokens 32_768
  @default_lookup_max_tokens 32_768
  @default_max_retries 2

  @impl true
  @spec generate_story(1..9, keyword() | map()) :: {:ok, map()} | {:error, term()}
  def generate_story(level, opts \\ []) when level in 1..9 do
    messages = prompt_pack(opts).story_generation_messages(level, opts)
    model = DeepSeek.model(opts)

    # Generated stories must be strict JSON. Disable hidden reasoning by
    # default so a reasoning-heavy model does not spend the whole output
    # budget before emitting the JSON content; callers can override :thinking.
    body =
      build_request_body(model, messages, %{
        temperature: opt(opts, :temperature, 0.6),
        max_tokens: opt(opts, :max_tokens, @default_max_tokens),
        thinking: opt_with_default(opts, :thinking, %{type: "disabled"}),
        reasoning_effort: opt(opts, :reasoning_effort)
      })

    case call_and_decode(body, opts) do
      {:error, {:response_truncated, _}} = error ->
        # Safety net for providers that still produce reasoning or otherwise
        # run out of output budget: retry once at the provider maximum with
        # thinking explicitly disabled rather than failing the whole story.
        fallback_body =
          body
          |> Map.put(
            :max_tokens,
            max(opt(opts, :max_tokens, @default_max_tokens), @default_max_tokens)
          )
          |> Map.put(:thinking, %{type: "disabled"})

        if fallback_body == body do
          error
        else
          call_and_decode(fallback_body, opts)
        end

      other ->
        other
    end
  end

  @impl true
  @spec verify_story(map(), 1..9, keyword() | map()) :: {:ok, map()} | {:error, term()}
  def verify_story(story, level, opts \\ []) when is_map(story) and level in 1..9 do
    messages = prompt_pack(opts).verification_messages(story, level, opts)
    model = DeepSeek.verifier_model(opts)

    # The verifier runs on a reasoning model (deepseek-v4-pro by default).
    # Thinking is left enabled so vocabulary/grammar checks are accurate; the
    # default max_tokens is high enough for the hidden reasoning plus the JSON
    # verdict on long HSK 9 stories. Callers can override with `thinking:
    # %{type: "disabled"}` or `reasoning_effort: "low"` for cheaper runs.
    thinking = opt_with_default(opts, :thinking, nil)

    body =
      build_request_body(model, messages, %{
        temperature: opt(opts, :verifier_temperature, 0.0),
        max_tokens: opt(opts, :verifier_max_tokens, @default_verifier_max_tokens),
        thinking: thinking,
        reasoning_effort: opt(opts, :verifier_reasoning_effort)
      })

    with {:ok, content} <- chat_completion(body, opts) do
      decode_json_content(content)
    end
  end

  @impl true
  @spec lookup_words([String.t()], keyword() | map()) :: {:ok, map()} | {:error, term()}
  def lookup_words(words, opts \\ []) when is_list(words) do
    messages = prompt_pack(opts).word_lookup_messages(words)
    model = DeepSeek.model(opts)

    body =
      build_request_body(model, messages, %{
        temperature: opt(opts, :temperature, 0.0),
        max_tokens: opt(opts, :max_tokens, @default_lookup_max_tokens),
        thinking: opt_with_default(opts, :thinking, %{type: "disabled"}),
        reasoning_effort: opt(opts, :reasoning_effort)
      })

    case call_and_decode(body, opts) do
      {:error, {:response_truncated, _}} = error ->
        fallback_body =
          body
          |> Map.put(
            :max_tokens,
            max(opt(opts, :max_tokens, @default_lookup_max_tokens), @default_lookup_max_tokens)
          )
          |> Map.put(:thinking, %{type: "disabled"})

        if fallback_body == body, do: error, else: call_and_decode(fallback_body, opts)

      other ->
        other
    end
  end

  @impl true
  @spec grade_answer(map(), String.t(), keyword() | map()) :: {:ok, map()} | {:error, term()}
  def grade_answer(sentence, answer, opts \\ [])
      when is_map(sentence) and is_binary(answer) do
    messages = prompt_pack(opts).grade_answer_messages(sentence, answer)
    model = DeepSeek.model(opts)

    body =
      build_request_body(model, messages, %{
        temperature: opt(opts, :temperature, 0.0),
        max_tokens: opt(opts, :max_tokens, 512),
        thinking: opt_with_default(opts, :thinking, %{type: "disabled"}),
        reasoning_effort: opt(opts, :reasoning_effort)
      })

    call_and_decode(body, opts)
  end

  @doc """
  Builds the OpenAI-compatible request body. Public for tests/traceability.
  """
  @spec build_request_body(String.t(), [map()], keyword() | map()) :: map()
  def build_request_body(model, messages, opts \\ []) do
    %{
      model: model,
      messages: messages,
      response_format: %{type: "json_object"},
      temperature: opt(opts, :temperature, 0.7),
      max_tokens: opt(opts, :max_tokens, @default_max_tokens),
      stream: false
    }
    |> maybe_put(:thinking, opt(opts, :thinking))
    |> maybe_put(:reasoning_effort, opt(opts, :reasoning_effort))
  end

  @doc """
  Parses a decoded chat-completions response body and returns the assistant
  message content string. Public for tests.
  """
  @spec extract_content(term()) :: {:ok, String.t()} | {:error, term()}
  def extract_content(%{"choices" => [%{"finish_reason" => "length"} | _]} = body) do
    {:error, {:response_truncated, snippet(body)}}
  end

  def extract_content(%{choices: [%{finish_reason: "length"} | _]} = body) do
    {:error, {:response_truncated, snippet(body)}}
  end

  def extract_content(%{"choices" => [%{"message" => %{"content" => content}} | _]})
      when is_binary(content) do
    if String.trim(content) == "", do: {:error, {:invalid_json, ""}}, else: {:ok, content}
  end

  def extract_content(%{choices: [%{message: %{content: content}} | _]})
      when is_binary(content) do
    if String.trim(content) == "", do: {:error, {:invalid_json, ""}}, else: {:ok, content}
  end

  def extract_content(other) do
    {:error, {:unexpected_response, snippet(other)}}
  end

  @doc """
  Extracts content and decodes it as a JSON object. Public for tests.
  """
  @spec decode_completion_body(term()) :: {:ok, map()} | {:error, term()}
  def decode_completion_body(body) do
    with {:ok, content} <- extract_content(body) do
      decode_json_content(content)
    end
  end

  @doc "Decodes a JSON object string; rejects non-object JSON."
  @spec decode_json_content(String.t()) :: {:ok, map()} | {:error, term()}
  def decode_json_content(content) when is_binary(content) do
    case Jason.decode(content) do
      {:ok, %{} = map} -> {:ok, map}
      {:ok, _other} -> {:error, {:invalid_json, snippet(content)}}
      {:error, _reason} -> {:error, {:invalid_json, snippet(content)}}
    end
  end

  ## Internal

  defp call_and_decode(body, opts) do
    with {:ok, content} <- chat_completion(body, opts) do
      decode_json_content(content)
    end
  end

  defp chat_completion(body, opts) do
    case DeepSeek.api_key(opts) do
      key when is_binary(key) and key != "" ->
        url = DeepSeek.base_url(opts) <> "/chat/completions"

        req_options =
          [
            headers: [
              {"authorization", "Bearer " <> key},
              {"content-type", "application/json"}
            ],
            json: body,
            decode_body: false,
            receive_timeout: opt(opts, :receive_timeout, @default_receive_timeout),
            connect_options: [timeout: opt(opts, :connect_timeout, @default_connect_timeout)],
            retry: :transient,
            max_retries: opt(opts, :max_retries, @default_max_retries),
            retry_delay: opt(opts, :retry_delay, 1_000)
          ]
          |> Keyword.merge(opt(opts, :req_options, []))

        case Req.post(url, req_options) do
          {:ok, %Req.Response{status: status, body: raw_body}} when status in 200..299 ->
            with {:ok, decoded} <- decode_response_body(raw_body) do
              with {:ok, content} <- extract_content(decoded) do
                {:ok, content}
              end
            end

          {:ok, %Req.Response{status: status, body: raw_body}} ->
            {:error, {:http_error, status, snippet(raw_body)}}

          {:error, %Req.TransportError{reason: :timeout}} ->
            {:error, :timeout}

          {:error, %Req.TransportError{reason: :connect_timeout}} ->
            {:error, :timeout}

          {:error, reason} ->
            {:error, {:request_failed, reason}}
        end

      _ ->
        {:error, :missing_api_key}
    end
  end

  defp decode_response_body(body) when is_map(body), do: {:ok, body}

  defp decode_response_body(body) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _} -> {:error, {:unexpected_response, snippet(body)}}
    end
  end

  defp decode_response_body(other), do: {:error, {:unexpected_response, snippet(other)}}

  defp snippet(value) when is_binary(value) do
    if String.length(value) > 500 do
      String.slice(value, 0, 500) <> "…"
    else
      value
    end
  end

  defp snippet(value), do: value |> inspect(limit: 20) |> snippet()

  defp prompt_pack(opts) do
    language = opt(opts, :language) || "zh"
    Languages.prompt_pack(language)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp opt(opts, key), do: opt(opts, key, nil)
  defp opt(opts, key, default) when is_list(opts), do: Keyword.get(opts, key, default)
  defp opt(opts, key, default) when is_map(opts), do: Map.get(opts, key, default)
  defp opt(_, _, default), do: default

  defp opt_with_default(opts, key, default) do
    case opt_raw(opts, key) do
      {:ok, value} -> value
      :error -> default
    end
  end

  defp opt_raw(opts, key) when is_list(opts) do
    case Keyword.fetch(opts, key) do
      {:ok, value} -> {:ok, value}
      :error -> :error
    end
  end

  defp opt_raw(opts, key) when is_map(opts) do
    case Map.fetch(opts, key) do
      {:ok, value} -> {:ok, value}
      :error -> :error
    end
  end

  defp opt_raw(_, _), do: :error
end
