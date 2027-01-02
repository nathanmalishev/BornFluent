defmodule LanguageApp.Practice.WordAudio do
  @moduledoc """
  Word model-audio cache and generation via Azure AI Speech REST.

  `ensure_audio/2` first checks `practice_reference_contours` for a cached
  `"word"` row with `audio_storage_key` (returns a short-lived signed URL via
  `LanguageApp.Storage.signed_get_url/2`). Otherwise it calls the Azure TTS REST
  endpoint (`POST https://<region>.tts.speech.microsoft.com/cognitiveservices/v1`)
  with SSML and `Req` (no Python at runtime), stores the returned MP3 under
  `practice/words/<dictionary_entry_id>.mp3`, upserts the reference contour row
  (`audio_storage_key`, `voice`, `duration_ms`, `pinyin_numeric`), and returns
  the signed URL.

  Credentials come from `AZURE_SPEECH_KEY` and `AZURE_SPEECH_REGION` (or
  config/opts). Missing credentials return `{:error, :not_configured}`; keys are
  never logged or returned in results/errors.

  Options:

    * `:api_key`, `:region`, `:storage_key`, `:duration_ms`
    * `:voice` - ignored; practice word audio always uses the default female
      voice (`LanguageApp.Content.Speech.default_voice/0`)
    * `:req_options` (merged into `Req.post/2`, tests inject `plug: plug`)
    * `:receive_timeout` (default 30_000)

  All standalone word clips use the same default female voice so vocabulary and
  tone practice sound consistent across words. Configuration may also be supplied via
  `config :language_app, LanguageApp.Practice.WordAudio, key: value` (env vars
  remain the fallback). Azure REST returns raw MP3 without word timings; the
  canonical chart targets are used for charts, and `duration_ms` is estimated
  from the 48 kbit/s MP3 size unless `:duration_ms` is provided.
  """

  alias LanguageApp.Content.Speech
  alias LanguageApp.Practice
  alias LanguageApp.Practice.Pinyin
  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary.DictionaryEntry

  @azure_output_format "audio-24khz-48kbitrate-mono-mp3"
  @default_receive_timeout 30_000

  @type audio_result :: %{
          url: String.t(),
          storage_key: String.t(),
          duration_ms: non_neg_integer() | nil,
          voice: String.t() | nil
        }

  @doc "Voice used for every practice/model word clip for a language."
  @spec word_voice(String.t()) :: String.t()
  def word_voice(language \\ "zh"), do: Speech.default_voice(language)

  @doc "Builds the Azure SSML request body with XML-escaped text."
  @spec build_ssml(String.t(), String.t()) :: String.t()
  def build_ssml(text, voice) when is_binary(text) and is_binary(voice) do
    locale =
      cond do
        String.starts_with?(voice, "fr-") -> "fr-FR"
        String.starts_with?(voice, "es-") -> "es-ES"
        String.starts_with?(voice, "ru-") -> "ru-RU"
        true -> "zh-CN"
      end

    "<speak version='1.0' xml:lang='#{locale}'><voice name='#{escape_xml(voice)}'>#{escape_xml(text)}</voice></speak>"
  end

  @doc "Escapes XML special characters for SSML text/attributes."
  @spec escape_xml(String.t()) :: String.t()
  def escape_xml(text) when is_binary(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  @doc "True when Azure TTS credentials (key + region) are available."
  @spec configured?(keyword()) :: boolean()
  def configured?(opts \\ []) do
    cfg = config(opts)

    is_binary(credential(:api_key, "AZURE_SPEECH_KEY", opts, cfg)) and
      is_binary(credential(:region, "AZURE_SPEECH_REGION", opts, cfg))
  end

  @doc """
  Ensures cached or freshly generated model audio for a dictionary entry.
  Returns `{:ok, %{url, storage_key, duration_ms, voice}}` or
  `{:error, reason}` (`:not_configured`, `{:azure_tts_failed, status}`,
  `:timeout`, `:request_failed`, `{:storage_failed, reason}`, ...).
  """
  @spec ensure_audio(DictionaryEntry.t() | map(), keyword()) ::
          {:ok, audio_result()} | {:error, term()}
  def ensure_audio(entry, opts \\ []) do
    with {:ok, entry_attrs} <- normalize_entry(entry) do
      target_key = "dictionary_entry:#{entry_attrs.id}"

      case cached_audio(target_key, opts, entry_attrs.language_code) do
        {:ok, %{} = audio} ->
          {:ok, audio}

        :miss ->
          synthesize_and_cache(entry_attrs, target_key, opts)
      end
    end
  end

  ## Cache

  defp cached_audio(target_key, opts, language) do
    if Keyword.get(opts, :force, false) do
      :miss
    else
      case Practice.get_reference_contour("word", target_key) do
        %{audio_storage_key: key} = contour when is_binary(key) and key != "" ->
          if is_nil(contour.voice) or contour.voice == word_voice(language) do
            {:ok,
             %{
               url: Storage.signed_get_url(key),
               storage_key: key,
               duration_ms: contour.duration_ms,
               voice: contour.voice
             }}
          else
            :miss
          end

        _ ->
          :miss
      end
    end
  end

  ## Azure TTS REST

  defp synthesize_and_cache(entry, target_key, opts) do
    cfg = config(opts)
    api_key = credential(:api_key, "AZURE_SPEECH_KEY", opts, cfg)
    region = credential(:region, "AZURE_SPEECH_REGION", opts, cfg)

    cond do
      is_nil(api_key) or is_nil(region) ->
        {:error, :not_configured}

      true ->
        voice = resolve_voice(cfg[:voice], entry.language_code)
        ssml = build_ssml(entry.simplified, voice)
        url = "https://#{region}.tts.speech.microsoft.com/cognitiveservices/v1"

        req_options =
          [
            body: ssml,
            headers: [
              {"ocp-apim-subscription-key", api_key},
              {"content-type", "application/ssml+xml"},
              {"x-microsoft-outputformat", @azure_output_format}
            ],
            receive_timeout: Keyword.get(cfg, :receive_timeout, @default_receive_timeout),
            retry: false,
            decode_body: false
          ]
          |> Keyword.merge(Keyword.get(cfg, :req_options, []))

        case Req.post(url, req_options) do
          {:ok, %Req.Response{status: status, body: audio}}
          when status in 200..299 and is_binary(audio) and byte_size(audio) > 0 ->
            store_and_cache(entry, target_key, voice, audio, opts, cfg)

          {:ok, %Req.Response{status: status}} ->
            {:error, {:azure_tts_failed, status}}

          {:error, %{reason: :timeout}} ->
            {:error, :timeout}

          {:error, _reason} ->
            {:error, :request_failed}
        end
    end
  end

  defp store_and_cache(entry, target_key, voice, audio, opts, cfg) do
    storage_key =
      blank_to_nil(Keyword.get(opts, :storage_key)) ||
        blank_to_nil(cfg[:storage_key]) ||
        "practice/words/#{entry.id}.mp3"

    case Storage.put(storage_key, audio, "audio/mpeg") do
      {:ok, stored_key} ->
        duration_ms =
          case Keyword.get(opts, :duration_ms) || cfg[:duration_ms] do
            value when is_integer(value) and value >= 0 -> value
            _ -> estimate_mp3_duration_ms(audio)
          end

        contour_attrs = %{
          target_kind: "word",
          target_key: target_key,
          text: entry.simplified,
          pinyin_numeric: numeric_pinyin(entry.pinyin),
          voice: voice,
          audio_storage_key: stored_key,
          duration_ms: duration_ms,
          contour: nil
        }

        case Practice.upsert_reference_contour(contour_attrs) do
          {:ok, _contour} ->
            {:ok,
             %{
               url: Storage.signed_get_url(stored_key),
               storage_key: stored_key,
               duration_ms: duration_ms,
               voice: voice
             }}

          {:error, reason} ->
            {:error, {:contour_failed, reason}}
        end

      {:error, reason} ->
        {:error, {:storage_failed, reason}}
    end
  end

  ## Helpers

  defp normalize_entry(%DictionaryEntry{} = entry) do
    normalize_entry(%{
      id: entry.id,
      simplified: entry.simplified,
      pinyin: entry.pinyin,
      language_code: Map.get(entry, :language_code)
    })
  end

  defp normalize_entry(%{} = entry) do
    id = fetch(entry, :id)
    simplified = fetch(entry, :simplified)
    pinyin = fetch(entry, :pinyin)
    language = fetch(entry, :language_code) || "zh"

    if is_integer(id) and is_binary(simplified) and String.trim(simplified) != "" do
      {:ok, %{id: id, simplified: simplified, pinyin: pinyin, language_code: language}}
    else
      {:error, :invalid_entry}
    end
  end

  defp normalize_entry(_), do: {:error, :invalid_entry}

  defp credential(key, env_name, opts, cfg) do
    cond do
      Keyword.has_key?(opts, key) -> blank_to_nil(opts[key])
      true -> blank_to_nil(cfg[key]) || blank_to_nil(System.get_env(env_name))
    end
  end

  defp resolve_voice(_configured_voice, language), do: word_voice(language || "zh")

  defp numeric_pinyin(nil), do: nil

  defp numeric_pinyin(pinyin) when is_binary(pinyin) do
    if String.trim(pinyin) == "" do
      nil
    else
      case Pinyin.to_numeric(pinyin) do
        {:ok, numeric} -> numeric
        _ -> nil
      end
    end
  end

  defp estimate_mp3_duration_ms(audio) when is_binary(audio) do
    # 48 kbit/s mono MP3 => 6 bytes per millisecond.
    max(round(byte_size(audio) / 6), 1)
  end

  defp config(opts) do
    Application.get_env(:language_app, __MODULE__, [])
    |> Keyword.merge(
      Keyword.take(opts, [
        :api_key,
        :region,
        :voice,
        :storage_key,
        :duration_ms,
        :req_options,
        :receive_timeout
      ])
    )
  end

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(value), do: value

  defp fetch(map, key) when is_map(map) and is_atom(key) do
    string_key = Atom.to_string(key)

    cond do
      Map.has_key?(map, key) -> Map.get(map, key)
      Map.has_key?(map, string_key) -> Map.get(map, string_key)
      true -> nil
    end
  end

  defp fetch(_, _), do: nil
end
