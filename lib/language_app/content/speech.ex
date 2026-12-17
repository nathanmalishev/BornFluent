defmodule LanguageApp.Content.Speech do
  @moduledoc """
  Provider-neutral behaviour for text-to-speech with word-level timings.

  The default adapter (`LanguageApp.Content.Speech.Azure`) shells out to
  `scripts/azure_tts_timing.py`, which uses Azure AI Speech (SDK if installed,
  otherwise the dependency-free WebSocket client) and returns an MP3 plus
  `WordBoundary` timings. The result is normalized to our tokenizer contract
  via `LanguageApp.Content.Timing`.

  ## Result contract

      %{
        audio: binary(),                   # MP3 bytes (store via LanguageApp.Storage.put/3)
        audio_duration_ms: non_neg_integer(),
        words: [%{                         # normalized vendor word boundaries
          text: String.t(),
          char_start: non_neg_integer(),   # grapheme index into synthesized text
          char_end: non_neg_integer(),
          start_ms: non_neg_integer(),
          end_ms: non_neg_integer()
        }],
        voice: String.t() | nil,
        audio_format: String.t() | nil,
        text: String.t()
      }

  Adapter selection: `opts[:adapter]`, then
  `config :language_app, LanguageApp.Content.Speech, adapter: Module`, then
  `LanguageApp.Content.Speech.Azure`. Tests use `Speech.Fake` or a test double
  and never call Azure.
  """

  alias LanguageApp.Content.Speech.Azure

  @type result :: %{
          audio: binary(),
          audio_duration_ms: non_neg_integer(),
          words: [map()],
          voice: String.t() | nil,
          audio_format: String.t() | nil,
          text: String.t()
        }

  @callback synthesize(String.t(), keyword()) :: {:ok, result()} | {:error, term()}

  @doc "Returns the configured speech adapter."
  @spec adapter(keyword()) :: module()
  def adapter(opts \\ []) do
    Keyword.get(opts, :adapter) || config()[:adapter] || Azure
  end

  @doc "Synthesizes `text` through the configured adapter."
  @spec synthesize(String.t(), keyword()) :: {:ok, result()} | {:error, term()}
  def synthesize(text, opts \\ []) when is_binary(text) do
    adapter(opts).synthesize(text, opts)
  end

  @doc "Azure voice name (`AZURE_SPEECH_VOICE`, default `zh-CN-XiaoxiaoNeural`)."
  @spec voice(keyword()) :: String.t()
  def voice(opts \\ []) do
    Keyword.get(opts, :voice) ||
      System.get_env("AZURE_SPEECH_VOICE") ||
      "zh-CN-XiaoxiaoNeural"
  end

  @doc """
  Path to the Python TTS timing script.

  Resolution order: `opts[:script]`, `AZURE_TTS_SCRIPT`, the repository
  `scripts/azure_tts_timing.py` relative to the current working directory,
  then relative to this source file.
  """
  @spec script_path(keyword()) :: String.t()
  def script_path(opts \\ []) do
    cond do
      script = Keyword.get(opts, :script) ->
        script

      env = System.get_env("AZURE_TTS_SCRIPT") ->
        env

      true ->
        cwd_path = Path.expand("scripts/azure_tts_timing.py")
        source_path = Path.expand("../../../scripts/azure_tts_timing.py", __DIR__)

        if File.exists?(cwd_path), do: cwd_path, else: source_path
    end
  end

  @doc "Returns the module env keyword list."
  @spec config() :: keyword()
  def config do
    Application.get_env(:language_app, __MODULE__, [])
  end
end
