defmodule LanguageApp.Practice.Assessment do
  @moduledoc """
  Provider-neutral boundary for pronunciation assessment.

  `assess/3` sends a recording (`audio_binary`) plus the reference text to the
  configured adapter and returns a normalized result or a tagged error:

      {:ok, %{provider: "toneperfect", assessable?: true, scores: %{...}, syllables: [...]}}
      {:error, {:toneperfect, :rate_limit, %{status: 429, code: "rate_limit", ...}}}

  Adapter resolution mirrors `LanguageApp.Content.Speech`: `opts[:adapter]`,
  then `config :language_app, LanguageApp.Practice.Assessment, adapter: Module`,
  then `LanguageApp.Practice.Assessment.TonePerfect`. Tests use
  `LanguageApp.Practice.Assessment.Fake` (selected in `config/test.exs`) and
  never hit the network.

  ## Configuration

  `config :language_app, LanguageApp.Practice.Assessment` holds the runtime
  options read by the TonePerfect adapter:

    * `:adapter` - default adapter module
    * `:base_url` - TonePerfect API base URL (default `https://api.toneperfect.app`)
    * `:open_timeout_ms` - connect timeout (default `10_000`)
    * `:receive_timeout_ms` - receive timeout (default `30_000`)
    * `:retry_count` - retries on `429/503/504` (default `1`)
    * `:retry_delay_ms` - delay between retries (default `250`)
    * `:user_agent` - `user-agent` header sent to TonePerfect
    * `:api_key` - injected from `TONEPERFECT_API_KEY` at runtime
      (see `config/runtime.exs`); never committed or logged

  Test keys start with `tp_test_` (fixed fixture, 0 credits) and live keys start
  with `tp_live_` (spend credits). An absent key is safe: the adapter returns
  `{:error, {:toneperfect, :not_configured}}` instead of crashing at boot.

  ## Result contract

      %{
        provider: String.t(),
        request_id: String.t() | nil,
        model_version: String.t() | nil,
        engine_route: String.t() | nil,
        assessable?: boolean(),
        reason: String.t() | nil,
        warnings: [String.t()],
        duration_ms: non_neg_integer() | nil,
        credits: non_neg_integer() | nil,
        latency_ms: non_neg_integer(),
        test?: boolean(),
        scores: %{overall: number() | nil, ...},
        syllables: [syllable()],
        raw: map()
      }

  Each syllable includes `initial`, `final` and `tone` component maps with
  `expected`, `heard`, `score`, `decision`, `confidence`, `alternatives`,
  `reason` and `advice`. TonePerfect does not return pitch/F0 contours.
  """

  alias LanguageApp.Practice.Assessment.TonePerfect

  @type component :: %{
          required(:expected) => term(),
          required(:heard) => term(),
          required(:score) => number() | nil,
          required(:decision) => String.t() | nil,
          optional(atom()) => term()
        }

  @type syllable :: %{
          index: non_neg_integer(),
          hanzi: String.t(),
          pinyin: String.t() | nil,
          start_ms: number() | nil,
          end_ms: number() | nil,
          initial: component(),
          final: component(),
          tone: component(),
          score: number() | nil,
          decision: String.t() | nil,
          raw: map()
        }

  @type scores :: %{
          overall: number() | nil,
          pronunciation: number() | nil,
          initial: number() | nil,
          final: number() | nil,
          tone: number() | nil,
          fluency: number() | nil,
          integrity: number() | nil
        }

  @type result :: %{
          provider: String.t(),
          request_id: String.t() | nil,
          model_version: String.t() | nil,
          engine_route: String.t() | nil,
          assessable?: boolean(),
          reason: String.t() | nil,
          warnings: [String.t()],
          duration_ms: non_neg_integer() | nil,
          credits: non_neg_integer() | nil,
          latency_ms: non_neg_integer(),
          test?: boolean(),
          scores: scores(),
          syllables: [syllable()],
          raw: map()
        }

  @type error :: {:toneperfect, atom(), map()} | {:toneperfect, atom()} | term()

  @callback assess(binary(), String.t(), keyword()) :: {:ok, result()} | {:error, error()}

  @doc "Returns the configured assessment adapter."
  @spec adapter(keyword()) :: module()
  def adapter(opts \\ []) do
    Keyword.get(opts, :adapter) || config()[:adapter] || TonePerfect
  end

  @doc "Assesses `audio_binary` against the reference `text` through the adapter."
  @spec assess(binary(), String.t(), keyword()) :: {:ok, result()} | {:error, error()}
  def assess(audio_binary, text, opts \\ []) when is_binary(audio_binary) and is_binary(text) do
    adapter(opts).assess(audio_binary, text, opts)
  end

  @doc "Returns the module env keyword list."
  @spec config() :: keyword()
  def config do
    Application.get_env(:language_app, __MODULE__, [])
  end
end
