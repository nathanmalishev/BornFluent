defmodule LanguageApp.Content.Cast do
  @moduledoc """
  Story cast and per-speaker voice assignment for multi-voice narration.

  Cast shape (stored on `stories.cast` and in manifest records):

      %{
        "characters" => ["妈妈", "老师"],
        "voices" => %{
          "narrator" => "zh-CN-XiaoxiaoNeural",
          "妈妈" => "zh-CN-XiaoyiNeural",
          "老师" => "zh-CN-YunxiNeural"
        }
      }

  `"narrator"` is always implicit and never listed in `"characters"`.
  Characters are HSK role nouns (no proper names) validated by
  `LanguageApp.Content.Validator`.

  Voice assignment rules:

    * Pinned voice (`opts[:voice]` or non-blank `AZURE_SPEECH_VOICE`) is used
      for every speaker (legacy single-voice behavior).
    * Existing voice assignments for speakers in the cast are preserved, so
      regenerating audio for a story keeps each character's voice.
    * Missing speakers get distinct random voices from `Speech.voices/0`.
  """

  alias LanguageApp.Content.Speech

  @narrator "narrator"
  @max_characters 3

  @type t :: %{String.t() => term()}

  @doc "Speaker label used for narration."
  def narrator, do: @narrator

  @doc "Maximum number of speaking characters per story (plus narrator)."
  def max_characters, do: @max_characters

  @doc "Normalizes any cast-ish value into `%{\"characters\" => [...], \"voices\" => %{...}}`."
  @spec normalize(term()) :: %{String.t() => term()}
  def normalize(%{} = cast) do
    characters =
      cast
      |> Map.get("characters", Map.get(cast, :characters, []))
      |> List.wrap()
      |> Enum.filter(&is_binary/1)

    voices =
      cast
      |> Map.get("voices", Map.get(cast, :voices, %{}))
      |> case do
        %{} = map ->
          Map.new(map, fn {speaker, voice} -> {to_string(speaker), voice} end)

        _ ->
          %{}
      end

    %{"characters" => characters, "voices" => voices}
  end

  def normalize(_), do: %{"characters" => [], "voices" => %{}}

  @doc "Returns the ordered list of characters in a cast/story record."
  @spec characters(map()) :: [String.t()]
  def characters(%{} = cast_or_story) do
    cast =
      case Map.get(cast_or_story, "cast") do
        nil -> cast_or_story
        value -> value
      end

    normalize(cast)["characters"]
  end

  def characters(_), do: []

  @doc "Returns the list of speaker labels for a cast (narrator first)."
  @spec speakers(map()) :: [String.t()]
  def speakers(cast) do
    [@narrator | characters(cast)]
  end

  @doc """
  Returns an updated cast with a complete voice map for every speaker.

  Existing voice assignments are preserved unless a voice is pinned via
  `opts[:voice]` / `AZURE_SPEECH_VOICE`, in which case every speaker uses that
  voice.
  """
  @spec assign_voices(map(), keyword()) :: %{String.t() => term()}
  def assign_voices(cast, opts \\ []) do
    cast = normalize(cast)
    needed = speakers(cast)
    existing = Map.take(cast["voices"], needed)

    voices =
      case Speech.pinned_voice(opts) do
        pinned when is_binary(pinned) and pinned != "" ->
          Map.new(needed, fn speaker -> {speaker, pinned} end)

        _ ->
          missing = Enum.reject(needed, &Map.has_key?(existing, &1))

          available =
            Speech.voices()
            |> Enum.reject(&(&1 in Map.values(existing)))
            |> Enum.shuffle()

          assigned = assign_missing(missing, available, Speech.voices())

          Map.merge(existing, assigned)
      end

    %{"characters" => cast["characters"], "voices" => voices}
  end

  @doc "Voice for `speaker` from a cast, falling back to the narrator voice."
  @spec voice_for(map(), String.t() | nil) :: String.t() | nil
  def voice_for(cast, speaker) do
    cast = normalize(cast)
    voices = cast["voices"]
    voices[speaker] || voices[@narrator]
  end

  @doc "Whether `speaker` is a valid cast speaker (`\"narrator\"` or listed)."
  @spec member?(map(), term()) :: boolean()
  def member?(cast, speaker) when is_binary(speaker) do
    speaker == @narrator or speaker in characters(cast)
  end

  def member?(_cast, _speaker), do: false

  defp assign_missing([], _available, _pool), do: %{}

  defp assign_missing(missing, available, pool) do
    # Recycle the pool if a custom AZURE_SPEECH_VOICES list is smaller than
    # the requested cast; normally there are always enough voices.
    candidates = available ++ pool

    missing
    |> Enum.with_index()
    |> Map.new(fn {speaker, idx} ->
      {speaker, Enum.at(candidates, idx, Enum.at(pool, idx))}
    end)
  end
end
