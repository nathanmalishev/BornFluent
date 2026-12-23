defmodule LanguageApp.Content.DeepSeek do
  @moduledoc """
  Provider-neutral behaviour and entry point for the LLM used by the content
  pipeline (DeepSeek by default, OpenAI-compatible chat completions).

  Four independent operations:

    * `generate_story/2` - produce a graded-reader story JSON object for a
      discrete HSK level (with allowed vocabulary, target words, feedback).
    * `verify_story/3` - independent AI reviewer pass returning
      `%{passed: boolean, score: number, issues: [...], summary: ...}`.
    * `lookup_words/2` - batched dictionary lookup for missing imported words
      returning pinyin, English definitions, and optional HSK level.
    * `grade_answer/3` - grade a learner's free-text listening answer against
      the correct sentence, returning `%{"score" => integer}` (0..100).

  ## Configuration

  Runtime environment variables (loaded from `.env` in dev via
  `config/runtime.exs`):

    * `DEEPSEEK_API_KEY` - required for the real client
    * `DEEPSEEK_BASE_URL` - default `https://api.deepseek.com`
    * `DEEPSEEK_MODEL` - generation model, default `deepseek-flash`
    * `DEEPSEEK_VERIFIER_MODEL` - independent verifier model, default
      `deepseek-v4-pro`

  Adapter selection: pass `adapter: Module` in opts, or configure
  `config :language_app, LanguageApp.Content.DeepSeek, adapter: Module`.
  Defaults to `LanguageApp.Content.DeepSeek.Client`. Tests use
  `LanguageApp.Content.DeepSeek.Fake` and never call real APIs.
  """

  alias LanguageApp.Content.DeepSeek.Client

  @type level :: 1..9
  @type opts :: keyword() | map()

  @callback generate_story(level(), opts()) :: {:ok, map()} | {:error, term()}
  @callback verify_story(map(), level(), opts()) :: {:ok, map()} | {:error, term()}
  @callback lookup_words([String.t()], opts()) :: {:ok, map()} | {:error, term()}
  @callback grade_answer(map(), String.t(), opts()) :: {:ok, map()} | {:error, term()}

  @doc "Returns the configured adapter module for DeepSeek calls."
  @spec adapter(opts()) :: module()
  def adapter(opts \\ []) do
    opt(opts, :adapter) || config()[:adapter] || Client
  end

  @doc "Calls the configured adapter's `generate_story/2`."
  @spec generate_story(level(), opts()) :: {:ok, map()} | {:error, term()}
  def generate_story(level, opts \\ []) when level in 1..9 do
    adapter(opts).generate_story(level, opts)
  end

  @doc "Calls the configured adapter's `verify_story/3`."
  @spec verify_story(map(), level(), opts()) :: {:ok, map()} | {:error, term()}
  def verify_story(story, level, opts \\ []) when is_map(story) and level in 1..9 do
    adapter(opts).verify_story(story, level, opts)
  end

  @doc "Calls the configured adapter's `lookup_words/2` for a batch of words."
  @spec lookup_words([String.t()], opts()) :: {:ok, map()} | {:error, term()}
  def lookup_words(words, opts \\ []) when is_list(words) do
    adapter(opts).lookup_words(words, opts)
  end

  @doc "Calls the configured adapter's `grade_answer/3`."
  @spec grade_answer(map(), String.t(), opts()) :: {:ok, map()} | {:error, term()}
  def grade_answer(sentence, answer, opts \\ []) when is_map(sentence) and is_binary(answer) do
    adapter(opts).grade_answer(sentence, answer, opts)
  end

  @doc "Returns the HTTP base URL (no trailing slash)."
  @spec base_url(opts()) :: String.t()
  def base_url(opts \\ []) do
    (opt(opts, :base_url) || System.get_env("DEEPSEEK_BASE_URL") || "https://api.deepseek.com")
    |> String.trim_trailing("/")
  end

  @doc "Returns the API key (never log it)."
  @spec api_key(opts()) :: String.t() | nil
  def api_key(opts \\ []) do
    opt(opts, :api_key) || System.get_env("DEEPSEEK_API_KEY")
  end

  @doc "Generation model (`DEEPSEEK_MODEL`, default `deepseek-flash`)."
  @spec model(opts()) :: String.t()
  def model(opts \\ []) do
    opt(opts, :model) || System.get_env("DEEPSEEK_MODEL") || "deepseek-flash"
  end

  @doc "Verifier model (`DEEPSEEK_VERIFIER_MODEL`, default `deepseek-v4-pro`)."
  @spec verifier_model(opts()) :: String.t()
  def verifier_model(opts \\ []) do
    opt(opts, :verifier_model) || System.get_env("DEEPSEEK_VERIFIER_MODEL") || "deepseek-v4-pro"
  end

  @doc "Returns the application env keyword list for this module."
  @spec config() :: keyword()
  def config do
    Application.get_env(:language_app, __MODULE__, [])
  end

  defp opt(opts, key) when is_list(opts), do: Keyword.get(opts, key)
  defp opt(opts, key) when is_map(opts), do: Map.get(opts, key)
  defp opt(_, _), do: nil
end
