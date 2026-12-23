defmodule LanguageApp.Content.NumberAudio do
  @moduledoc """
  Pre-generated Mandarin audio for listening-game numbers.

  Number clips are generated ahead of time by `mix content.generate_number_audio`
  using Azure Speech (the default Mandarin voice) and saved under the seed
  asset tree (`seed/audio/numbers/<hash>.mp3`) so they are deployed with seed
  assets and synced to R2 by `LanguageApp.Content.SeedAssets`.

  Runtime playback only reads pre-generated clips. There is no lazy synthesis
  and no browser SpeechSynthesis fallback, so learners always hear the same
  Azure voice.
  """

  alias LanguageApp.Content.Speech
  alias LanguageApp.Storage

  @key_prefix "seed/audio/numbers"

  @doc "Deterministic storage key for a spoken number clip."
  @spec key(String.t(), String.t()) :: String.t()
  def key(zh_text, voice \\ Speech.default_voice()) when is_binary(zh_text) do
    digest =
      :crypto.hash(:sha256, to_string(voice) <> <<0>> <> zh_text)
      |> Base.encode16(case: :lower)
      |> binary_part(0, 32)

    "#{@key_prefix}/#{digest}.mp3"
  end

  @doc """
  Returns a signed URL for a pre-generated number clip.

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
      key = key(zh_text)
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
  `LanguageApp.Content.Speech` and stores it under the seed asset prefix.

  Options: `:force`, `:speech_opts` (adapter overrides for tests),
  `:storage_get_opts`.
  """
  @spec generate_clip(String.t(), keyword()) ::
          {:ok, %{key: String.t(), url: String.t(), synthesized: boolean()}}
          | {:error, term()}
  def generate_clip(zh_text, opts \\ []) when is_binary(zh_text) do
    zh_text = String.trim(zh_text)

    if zh_text == "" do
      {:error, :invalid_text}
    else
      force? = Keyword.get(opts, :force, false)
      key = key(zh_text)
      get_opts = Keyword.get(opts, :storage_get_opts, [])

      if not force? and object_exists?(key, Keyword.delete(opts, :assume_remote_exists)) do
        {:ok, %{key: key, url: Storage.signed_get_url(key, get_opts), synthesized: false}}
      else
        speech_opts =
          opts
          |> Keyword.get(:speech_opts, [])
          |> Keyword.put(:voice, Speech.default_voice())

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
