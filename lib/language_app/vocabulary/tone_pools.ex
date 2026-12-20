defmodule LanguageApp.Vocabulary.TonePools do
  @moduledoc """
  Curated word pools for the tone guesser's Easy / Medium / Hard / Expert levels.

  The pools are generated deterministically from `priv/data/hsk_words.json` by
  `scripts/generate_tone_pools.py` into `priv/data/tone_pools.json` (50 tone-pair
  groups / 100 words per level). They are organized around the tone-acquisition
  findings that Tone 1/Tone 4 are the easiest anchors, Tone 2/Tone 3 is the most
  confused contrast, and neutral tone / connected-speech sandhi are the hardest:

    * **Easy** - high-frequency single syllables in T1/T3/T4 anchors (T1/T4
      first, then T1/T3 and T3/T4); no Tone 2, no neutral tone, no sandhi.
    * **Medium** - adds Tone 2 vs Tone 1/Tone 4 and high-frequency disyllables
      without Tone 2/Tone 3 or neutral-tone/sandhi items.
    * **Hard** - mid-frequency words including Tone 2/Tone 3 minimal pairs,
      multi-tone contrasts and Tone 3 sandhi patterns.
    * **Expert** - advanced lower-frequency HSK 6-9 words, prioritizing neutral
      tone, Tone 3 sandhi, 一/不 sandhi and subtle multi-syllable contrasts.

  The JSON is embedded at compile time so runtime filtering is an in-memory
  `MapSet` membership check. Each word is matched to `dictionary_entries` by its
  `{simplified, pinyin}` key (the same unique key used by the HSK importer).
  """

  @pool_path Path.expand("../../../priv/data/tone_pools.json", __DIR__)
  @external_resource @pool_path
  @data @pool_path |> File.read!() |> Jason.decode!()

  @levels [:easy, :medium, :hard, :expert]
  @level_strings Enum.map(@levels, &Atom.to_string/1)

  @words Map.new(@levels, fn level ->
           level_data = get_in(@data, ["levels", Atom.to_string(level)]) || %{}

           words =
             Enum.map(level_data["words"] || [], fn word ->
               %{
                 simplified: word["simplified"],
                 pinyin: word["pinyin"],
                 hsk_level: word["hsk_level"],
                 frequency_rank: word["frequency_rank"],
                 tones: word["tones"] || []
               }
             end)

           {level, words}
         end)

  @keys Map.new(@words, fn {level, words} ->
          {level, MapSet.new(words, &{&1.simplified, &1.pinyin})}
        end)

  @meta Map.new(@levels, fn level ->
          level_data = get_in(@data, ["levels", Atom.to_string(level)]) || %{}

          {level,
           %{
             key: level,
             label: level_data["label"],
             description: level_data["description"],
             focus: level_data["focus"],
             tone_contrasts: level_data["tone_contrasts"] || %{},
             word_count: length(@words[level])
           }}
        end)

  @doc "Ordered difficulty levels."
  @spec levels() :: [atom()]
  def levels, do: @levels

  @doc "Returns the metadata map for a difficulty level, or nil."
  @spec meta(atom() | String.t() | term()) :: map() | nil
  def meta(level) do
    case normalize_level(level) do
      nil -> nil
      level -> Map.get(@meta, level)
    end
  end

  @doc "Returns the curated word maps for a level (empty for unknown)."
  @spec words(atom() | String.t() | term()) :: [map()]
  def words(level) do
    case normalize_level(level) do
      nil -> []
      level -> Map.get(@words, level, [])
    end
  end

  @doc "Number of curated words in a level."
  @spec word_count(atom() | String.t() | term()) :: non_neg_integer()
  def word_count(level), do: length(words(level))

  @doc "Set of `{simplified, pinyin}` keys in a level's pool."
  @spec keys(atom() | String.t() | term()) :: MapSet.t()
  def keys(level) do
    case normalize_level(level) do
      nil -> MapSet.new()
      level -> Map.get(@keys, level, MapSet.new())
    end
  end

  @doc "Filters dictionary entries to those in the given difficulty pool."
  @spec filter_entries([map() | struct()], atom() | String.t() | term()) :: [map() | struct()]
  def filter_entries(entries, level) when is_list(entries) do
    allowed = keys(level)

    if MapSet.size(allowed) == 0 do
      []
    else
      Enum.filter(entries, fn entry ->
        MapSet.member?(allowed, {Map.get(entry, :simplified), Map.get(entry, :pinyin)})
      end)
    end
  end

  @doc "True for a valid level atom or string."
  @spec valid_level?(term()) :: boolean()
  def valid_level?(level) when level in @levels, do: true
  def valid_level?(level) when is_binary(level), do: String.trim(level) in @level_strings
  def valid_level?(_level), do: false

  @doc "Normalizes a level atom/string to an atom, or nil when invalid."
  @spec normalize_level(term()) :: atom() | nil
  def normalize_level(level) when level in @levels, do: level

  def normalize_level(level) when is_binary(level) do
    case String.trim(level) do
      "easy" -> :easy
      "medium" -> :medium
      "hard" -> :hard
      "expert" -> :expert
      _ -> nil
    end
  end

  def normalize_level(_level), do: nil
end
