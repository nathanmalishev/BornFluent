defmodule LanguageApp.Content.NumberAudio do
  @moduledoc """
  Pre-generated audio for listening-game numbers in each supported language.

  Number clips are generated ahead of time by `mix content.generate_number_audio`
  using Azure Speech (the language's pinned default voice) and saved under the
  language's seed asset tree (`seed/audio/numbers/<hash>.mp3` for Chinese,
  `es/seed/audio/numbers/<hash>.mp3` for Spanish,
  `fr/seed/audio/numbers/<hash>.mp3` for French) so they are deployed with seed
  assets and synced to R2 by `LanguageApp.Content.SeedAssets`.

  Runtime playback only reads pre-generated clips. There is no lazy synthesis
  and no browser SpeechSynthesis fallback, so learners always hear the same
  Azure voice.

  All functions accept a `:language` option (`"zh"` by default, `"es"`, or
  `"fr"`).
  The clip key and hash always use that language's pinned default voice
  (`LanguageApp.Content.Speech.default_voice/1`), never a per-request voice
  override.
  """

  alias LanguageApp.Content.Speech
  alias LanguageApp.Languages
  alias LanguageApp.Storage

  @doc """
  Deterministic storage key for a spoken number clip.

  Accepts `key(text)`, `key(text, language: "es" | "fr")`, `key(text, voice)`
  (legacy Chinese voice hash), or `key(text, voice, language)`.
  """
  @spec key(String.t(), keyword() | String.t(), String.t()) :: String.t()
  def key(text, opts \\ [])

  def key(text, opts) when is_binary(text) and is_list(opts) do
    language = normalize_language(Keyword.get(opts, :language, "zh"))
    key_for(text, Speech.default_voice(language), language)
  end

  def key(text, value) when is_binary(text) and is_binary(value) do
    if value in ["zh", "es", "fr"] do
      language = normalize_language(value)
      key_for(text, Speech.default_voice(language), language)
    else
      language = language_for_voice(value)
      key_for(text, value, language)
    end
  end

  def key(text, language) when is_binary(text) and is_atom(language) and not is_nil(language) do
    key(text, Atom.to_string(language))
  end

  def key(text, voice, language)
      when is_binary(text) and is_binary(voice) and (is_binary(language) or is_atom(language)) do
    key_for(text, voice, normalize_language(language))
  end

  def key(text, voice, opts)
      when is_binary(text) and is_binary(voice) and is_list(opts) do
    language = normalize_language(Keyword.get(opts, :language, "zh"))
    key_for(text, voice, language)
  end

  @doc """
  Returns a signed URL for a pre-generated number clip.

  Options: `:language` (default `"zh"`), `:storage_get_opts`,
  `:assume_remote_exists`.

  Never calls the speech provider at runtime. Returns
  `{:error, :missing_number_audio}` when the clip has not been pre-generated.
  """
  @spec ensure_url(String.t(), keyword()) ::
          {:ok, %{key: String.t(), url: String.t(), cached?: boolean()}} | {:error, term()}
  def ensure_url(zh_text, opts \\ []) when is_binary(zh_text) do
    zh_text = String.trim(zh_text)

    if zh_text == "" do
      {:error, :invalid_text}
    else
      language = normalize_language(Keyword.get(opts, :language, "zh"))
      key = key(zh_text, language: language)
      get_opts = Keyword.get(opts, :storage_get_opts, [])

      if object_exists?(key, opts) do
        {:ok, %{key: key, url: Storage.signed_get_url(key, get_opts), cached?: true}}
      else
        {:error, :missing_number_audio}
      end
    end
  end

  @doc """
  Pre-generates (or overwrites with `force: true`) a number clip through
  `LanguageApp.Content.Speech` and stores it under the language's seed asset
  prefix.

  Options: `:language` (default `"zh"`), `:force`, `:speech_opts` (adapter
  overrides for tests), `:storage_get_opts`. The pinned default voice for the
  language is always used for synthesis; any `:voice` in `:speech_opts` is
  ignored.
  """
  @spec generate_clip(String.t(), keyword()) ::
          {:ok, %{key: String.t(), url: String.t(), synthesized: boolean()}}
          | {:error, term()}
  def generate_clip(zh_text, opts \\ []) when is_binary(zh_text) do
    zh_text = String.trim(zh_text)

    if zh_text == "" do
      {:error, :invalid_text}
    else
      language = normalize_language(Keyword.get(opts, :language, "zh"))
      force? = Keyword.get(opts, :force, false)
      key = key(zh_text, language: language)
      get_opts = Keyword.get(opts, :storage_get_opts, [])

      if not force? and object_exists?(key, Keyword.delete(opts, :assume_remote_exists)) do
        {:ok, %{key: key, url: Storage.signed_get_url(key, get_opts), synthesized: false}}
      else
        speech_opts =
          opts
          |> Keyword.get(:speech_opts, [])
          |> Keyword.put(:language, language)
          |> Keyword.put(:voice, Speech.default_voice(language))

        with {:ok, %{audio: audio}} when is_binary(audio) and audio != "" <-
               Speech.synthesize(zh_text, speech_opts),
             {:ok, stored_key} <- Storage.put(key, audio, "audio/mpeg") do
          {:ok,
           %{
             key: stored_key,
             url: Storage.signed_get_url(stored_key, get_opts),
             synthesized: true
           }}
        else
          {:ok, _empty} -> {:error, :empty_audio}
          {:error, reason} -> {:error, reason}
        end
      end
    end
  end

  defp key_for(text, voice, language) do
    digest =
      :crypto.hash(:sha256, to_string(voice) <> <<0>> <> text)
      |> Base.encode16(case: :lower)
      |> binary_part(0, 32)

    "#{key_prefix(language)}/#{digest}.mp3"
  end

  defp key_prefix(language) do
    data = Languages.data(language)
    "#{data.storage_prefix}/audio/numbers"
  end

  defp language_for_voice(voice) do
    cond do
      is_binary(voice) and String.starts_with?(voice, "fr-") -> "fr"
      is_binary(voice) and String.starts_with?(voice, "es-") -> "es"
      true -> "zh"
    end
  end

  defp normalize_language(language) when is_atom(language) and not is_nil(language),
    do: normalize_language(Atom.to_string(language))

  defp normalize_language(language) when is_binary(language) do
    case Languages.normalize(language) do
      nil -> "zh"
      code -> code
    end
  end

  defp normalize_language(_language), do: "zh"

  defp object_exists?(key, opts) do
    if Storage.adapter() == LanguageApp.Storage.Local do
      LanguageApp.Storage.Local.file_exists?(key)
    else
      if Keyword.get(opts, :assume_remote_exists, false) do
        # Gameplay can opt into avoiding a HEAD request per clip; generation
        # never uses this shortcut.
        true
      else
        Storage.exists?(key, Keyword.get(opts, :storage_exists_opts, []))
      end
    end
  end
end
