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

  @default_voice "zh-CN-XiaoxiaoNeural"
  @default_russian_voice "ru-RU-SvetlanaNeural"
  @default_spanish_voice "es-ES-ElviraNeural"
  @default_french_voice "fr-FR-DeniseNeural"
  @default_english_voice "en-US-AriaNeural"
  @russian_female_voices ["ru-RU-SvetlanaNeural", "ru-RU-DariyaNeural"]
  @russian_male_voices ["ru-RU-DmitryNeural"]
  @russian_default_voices @russian_female_voices ++ @russian_male_voices
  @spanish_female_voices ["es-ES-ElviraNeural", "es-ES-XimenaNeural"]
  @spanish_male_voices ["es-ES-AlvaroNeural"]
  @spanish_default_voices @spanish_female_voices ++ @spanish_male_voices
  @french_female_voices ["fr-FR-DeniseNeural", "fr-FR-EloiseNeural"]
  @french_male_voices ["fr-FR-HenriNeural"]
  @french_default_voices @french_female_voices ++ @french_male_voices

  # Curated adult Mandarin voices from Azure AI Speech, kept separate by
  # gender so cast assignment can match roles (for example, 爸爸 must use a
  # male voice and 妈妈 a female voice). Child voices
  # (Xiaoshuang/Xiaoyou/Yunxia) are intentionally left out of the pool.
  @female_voices [
    "zh-CN-XiaoxiaoNeural",
    "zh-CN-XiaoyiNeural",
    "zh-CN-XiaochenNeural",
    "zh-CN-XiaohanNeural",
    "zh-CN-XiaomengNeural",
    "zh-CN-XiaomoNeural",
    "zh-CN-XiaoqiuNeural",
    "zh-CN-XiaoruiNeural",
    "zh-CN-XiaozhenNeural"
  ]

  @male_voices [
    "zh-CN-YunxiNeural",
    "zh-CN-YunjianNeural",
    "zh-CN-YunyangNeural"
  ]

  @default_voices @female_voices ++ @male_voices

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

  @doc """
  Returns the pinned voice (`opts[:voice]` or non-blank `AZURE_SPEECH_VOICE`),
  or nil when voices should be assigned automatically.
  """
  @spec pinned_voice(keyword()) :: String.t() | nil
  def pinned_voice(opts \\ []) do
    Keyword.get(opts, :voice) ||
      if(language_from_opts(opts) == "zh", do: env_voice(), else: nil)
  end

  @doc """
  Azure voice name: `opts[:voice]`, then `AZURE_SPEECH_VOICE` (for Chinese),
  otherwise the language default (`zh-CN-XiaoxiaoNeural` or Russian
  `ru-RU-SvetlanaNeural`).
  """
  @spec voice(keyword()) :: String.t()
  def voice(opts \\ []) do
    pinned_voice(opts) || default_voice(language_from_opts(opts))
  end

  @doc "Built-in default word voice for a language (`zh` by default)."
  @spec default_voice(String.t()) :: String.t()
  def default_voice(language \\ "zh")

  def default_voice(language)
      when language in ["ru", :ru, "ru-RU", "ru-ru", "russian", "Russian"],
      do: @default_russian_voice

  def default_voice(language)
      when language in [
             "es",
             :es,
             "es-ES",
             "es-es",
             "spanish",
             "Spanish",
             "espanol",
             "español",
             "castellano"
           ],
      do: @default_spanish_voice

  def default_voice(language)
      when language in [
             "fr",
             :fr,
             "fr-FR",
             "fr-fr",
             "french",
             "French",
             "français",
             "Français",
             "francais"
           ],
      do: @default_french_voice

  def default_voice(_), do: @default_voice

  @doc """
  English narration voice: `opts[:english_voice]`, then
  `AZURE_SPEECH_ENGLISH_VOICE`, otherwise `#{@default_english_voice}`.
  """
  @spec english_voice(keyword()) :: String.t()
  def english_voice(opts \\ []) do
    case Keyword.get(opts, :english_voice) do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> env_english_voice() || @default_english_voice
          trimmed -> trimmed
        end

      _ ->
        env_english_voice() || @default_english_voice
    end
  end

  @doc "Built-in default English narration voice."
  @spec default_english_voice() :: String.t()
  def default_english_voice, do: @default_english_voice

  @doc """
  True when `voice` is one of the configured candidate voices, the pinned
  `AZURE_SPEECH_VOICE`, or the built-in default.
  """
  @spec valid_voice?(term()) :: boolean()
  def valid_voice?(voice) when is_binary(voice) do
    valid_voice?(voice, nil)
  end

  def valid_voice?(_), do: false

  @doc "True when `voice` is valid for `language` (or any language when nil)."
  def valid_voice?(voice, nil) when is_binary(voice) do
    voice in [
      @default_voice,
      @default_russian_voice,
      @default_spanish_voice,
      @default_french_voice
    ] or
      voice == env_voice() or
      Enum.any?(["zh", "ru", "es", "fr"], fn lang -> voice in voices(lang) end)
  end

  def valid_voice?(voice, language) when is_binary(voice) do
    language = normalize_language(language)

    cond do
      language == "ru" ->
        voice == default_voice("ru") or voice in voices("ru")

      language == "es" ->
        voice == default_voice("es") or voice in voices("es")

      language == "fr" ->
        voice == default_voice("fr") or voice in voices("fr")

      true ->
        voice == default_voice("zh") or voice == env_voice() or voice in voices("zh")
    end
  end

  def valid_voice?(_, _), do: false

  @doc """
  Resolves a requested voice, falling back to the default voice when the
  value is blank or not available.
  """
  @spec resolve_voice(term(), String.t() | nil) :: String.t()
  def resolve_voice(voice, language \\ nil)

  def resolve_voice(voice, language) when is_binary(voice) do
    trimmed = String.trim(voice)

    if valid_voice?(trimmed, language), do: trimmed, else: default_voice(language || "zh")
  end

  def resolve_voice(_, language), do: default_voice(language || "zh")

  @doc "Human-friendly label for a voice id."
  @spec voice_label(String.t()) :: String.t()
  def voice_label(voice) when is_binary(voice) do
    Map.get(
      %{
        "zh-CN-XiaoxiaoNeural" => "Xiaoxiao · warm female",
        "zh-CN-XiaoyiNeural" => "Xiaoyi · bright female",
        "zh-CN-XiaochenNeural" => "Xiaochen · calm female",
        "zh-CN-XiaohanNeural" => "Xiaohan · gentle female",
        "zh-CN-XiaomengNeural" => "Xiaomeng · clear female",
        "zh-CN-XiaomoNeural" => "Xiaomo · expressive female",
        "zh-CN-XiaoqiuNeural" => "Xiaoqiu · soft female",
        "zh-CN-XiaoruiNeural" => "Xiaorui · mature female",
        "zh-CN-XiaozhenNeural" => "Xiaozhen · friendly female",
        "zh-CN-YunxiNeural" => "Yunxi · warm male",
        "zh-CN-YunjianNeural" => "Yunjian · strong male",
        "zh-CN-YunyangNeural" => "Yunyang · professional male",
        "ru-RU-SvetlanaNeural" => "Svetlana · warm female",
        "ru-RU-DariyaNeural" => "Dariya · clear female",
        "ru-RU-DmitryNeural" => "Dmitry · male",
        "es-ES-ElviraNeural" => "Elvira · warm female",
        "es-ES-XimenaNeural" => "Ximena · clear female",
        "es-ES-AlvaroNeural" => "Álvaro · friendly male",
        "fr-FR-DeniseNeural" => "Denise · warm female",
        "fr-FR-EloiseNeural" => "Eloise · clear female",
        "fr-FR-HenriNeural" => "Henri · friendly male"
      },
      voice,
      voice
    )
  end

  @doc "Select-friendly `{label, voice}` options for all available voices."
  @spec voice_options(String.t()) :: [{String.t(), String.t()}]
  def voice_options(language \\ "zh") do
    language = normalize_language(language)

    voices(language)
    |> then(fn list ->
      default = default_voice(language)
      if default in list, do: list, else: [default | list]
    end)
    |> Enum.uniq()
    |> Enum.map(fn voice -> {voice_label(voice), voice} end)
  end

  @doc "Available voices for a gender, preserving voice list order."
  @spec voices_for_gender(:female | :male, String.t()) :: [String.t()]
  def voices_for_gender(gender, language \\ "zh") when gender in [:female, :male] do
    language = normalize_language(language)
    Enum.filter(voices(language), &(voice_gender(&1) == gender))
  end

  @doc """
  Candidate Mandarin voices for story narration.

  Uses `AZURE_SPEECH_VOICES` (comma-separated) when set, otherwise the
  built-in curated list. Pin a single voice with `AZURE_SPEECH_VOICE` or
  `opts[:voice]` to opt out of randomization.
  """
  @spec voices() :: [String.t()]
  def voices, do: voices("zh")

  @doc """
  Candidate voices for a language (`zh`, `ru`, `es`, or `fr`), or for a gender
  when given `:male`/`:female` (defaults to the Chinese pool).
  """
  def voices(language)
      when language in ["ru", :ru, "ru-RU", "ru-ru", "russian", "Russian"],
      do: @russian_default_voices

  def voices(language)
      when language in [
             "es",
             :es,
             "es-ES",
             "es-es",
             "spanish",
             "Spanish",
             "espanol",
             "español",
             "castellano"
           ],
      do: @spanish_default_voices

  def voices(language)
      when language in [
             "fr",
             :fr,
             "fr-FR",
             "fr-fr",
             "french",
             "French",
             "français",
             "Français",
             "francais"
           ],
      do: @french_default_voices

  def voices(language) when language in ["zh", :zh], do: chinese_default_voices()

  def voices(gender)
      when gender in [
             :female,
             :male,
             "female",
             "male",
             "Female",
             "Male",
             "FEMALE",
             "MALE",
             "f",
             "F",
             "m",
             "M"
           ] do
    voices("zh", gender)
  end

  def voices(language) when is_binary(language), do: chinese_default_voices()

  def voices(nil), do: voices()

  defp chinese_default_voices do
    case parse_voice_list(System.get_env("AZURE_SPEECH_VOICES")) do
      [] -> @default_voices
      voices -> voices
    end
  end

  @doc "Candidate voices for a language filtered by gender."
  @spec voices(String.t(), atom() | String.t() | nil) :: [String.t()]
  def voices(language, gender) do
    filtered = filter_voices_by_gender(voices(language), gender)
    if filtered == [], do: voices(language), else: filtered
  end

  defp filter_voices_by_gender(all, gender) do
    case normalize_gender(gender) do
      nil -> all
      normalized -> Enum.filter(all, &(voice_gender(&1) == normalized))
    end
  end

  @doc "Returns the gender (`:male`/`:female`) of a known Azure voice, or nil."
  @spec voice_gender(String.t() | nil) :: :male | :female | nil
  def voice_gender(voice) when is_binary(voice) do
    cond do
      voice in @female_voices -> :female
      voice in @male_voices -> :male
      voice in @russian_female_voices -> :female
      voice in @russian_male_voices -> :male
      voice in @spanish_female_voices -> :female
      voice in @spanish_male_voices -> :male
      voice in @french_female_voices -> :female
      voice in @french_male_voices -> :male
      # Azure zh-CN naming convention: Xiao* voices are female, Yun* are male.
      String.contains?(voice, "-Xiao") -> :female
      String.contains?(voice, "-Yun") -> :male
      true -> nil
    end
  end

  def voice_gender(_), do: nil

  @doc """
  Normalizes a gender value to `:male`, `:female`, or nil.
  """
  @spec normalize_gender(term()) :: :male | :female | nil
  def normalize_gender(value) when value in [:male, "male", "Male", "MALE", "m", "M"], do: :male

  def normalize_gender(value) when value in [:female, "female", "Female", "FEMALE", "f", "F"],
    do: :female

  def normalize_gender(_), do: nil

  @doc """
  Resolves the voice for one story: `opts[:voice]`, then
  `AZURE_SPEECH_VOICE`, otherwise a random pick from `voices/0`.

  Call once per story so every sentence in the story shares the same voice.
  """
  @spec story_voice(keyword()) :: String.t()
  def story_voice(opts \\ []) do
    language = language_from_opts(opts)
    pinned_voice(opts) || Enum.random(voices(language))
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
        candidates = [
          # Project root (development/test).
          Path.expand("scripts/azure_tts_timing.py"),
          # Release layout: the server script runs with cwd /app/bin and the
          # Docker image copies the script to /app/scripts.
          Path.expand("../scripts/azure_tts_timing.py"),
          Path.expand("../../../scripts/azure_tts_timing.py", __DIR__)
        ]

        Enum.find(candidates, &File.exists?/1) || hd(candidates)
    end
  end

  @doc "Returns the module env keyword list."
  @spec config() :: keyword()
  def config do
    Application.get_env(:language_app, __MODULE__, [])
  end

  defp language_from_opts(opts) when is_list(opts) do
    opts |> Keyword.get(:language, "zh") |> normalize_language()
  end

  defp language_from_opts(_), do: "zh"

  defp normalize_language(lang) when lang in ["ru", :ru, "ru-RU", "ru-ru"], do: "ru"

  defp normalize_language(lang)
       when lang in [
              "es",
              :es,
              "es-ES",
              "es-es",
              "spanish",
              "Spanish",
              "espanol",
              "español",
              "castellano"
            ],
       do: "es"

  defp normalize_language(lang)
       when lang in [
              "fr",
              :fr,
              "fr-FR",
              "fr-fr",
              "french",
              "French",
              "français",
              "Français",
              "francais"
            ],
       do: "fr"

  defp normalize_language(_), do: "zh"

  defp env_voice do
    env_trimmed("AZURE_SPEECH_VOICE")
  end

  defp env_english_voice do
    env_trimmed("AZURE_SPEECH_ENGLISH_VOICE")
  end

  defp env_trimmed(name) do
    case System.get_env(name) do
      nil ->
        nil

      value ->
        case String.trim(value) do
          "" -> nil
          trimmed -> trimmed
        end
    end
  end

  defp parse_voice_list(nil), do: []

  defp parse_voice_list(value) when is_binary(value) do
    value
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end
end
