defmodule LanguageApp.Content.WordBreakdown do
  @moduledoc """
  Builds fast, preloadable dictionary cards for story tokens.

  A card combines the token's own dictionary entry with fallbacks from the
  local CC-CEDICT table and breaks Chinese words into characters, components,
  radicals, and etymology hints (`LanguageApp.Content.HanziComponents`).

  All database work is batched per story: one CC-CEDICT query for every unique
  word/character term and one query for single-character dictionary entries.
  The reader embeds the resulting cards as server-rendered hover templates so
  desktop hovers never hit the network or database.
  """

  import Ecto.Query

  alias LanguageApp.Content.{Cedict, HanziComponents, Tokenizer}
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @max_char_definitions 3
  @max_component_definitions 2
  @max_components 6

  @type word_input :: map()
  @type character :: %{
          char: String.t(),
          pinyin: String.t() | nil,
          definitions: [String.t()],
          hsk_level: integer() | nil,
          decomposition: String.t() | nil,
          radical: String.t() | nil,
          hint: String.t() | nil,
          etymology_type: String.t() | nil,
          components: [
            %{
              char: String.t(),
              pinyin: String.t() | nil,
              definitions: [String.t()]
            }
          ]
        }
  @type card :: %{
          key: String.t(),
          surface: String.t(),
          traditional: String.t(),
          pinyin: String.t(),
          definitions: [String.t()],
          hsk_level: integer() | nil,
          entry_id: integer() | nil,
          language: String.t(),
          lemma: String.t() | nil,
          chars: [character()]
        }

  @doc """
  Stable client/server key for a token's hover card.

  Includes the token surface as well as the dictionary entry id because an
  entry can be shared by multiple inflected forms (e.g. Russian case forms) and
  each surface must show its own headword/reading.
  """
  @spec card_key(integer() | nil, String.t() | nil) :: String.t()
  def card_key(entry_id, surface) when is_integer(entry_id) and is_binary(surface),
    do: "e#{entry_id}:#{String.trim(surface)}"

  def card_key(entry_id, _surface) when is_integer(entry_id), do: "e#{entry_id}:"
  def card_key(_entry_id, surface) when is_binary(surface), do: "s:" <> String.trim(surface)
  def card_key(_entry_id, _surface), do: "s:"

  @doc """
  Builds a map of `card_key => card` for a list of token-like maps.

  Word maps use `:surface`, `:pinyin`, `:definitions`, `:hsk_level`, `:entry_id`,
  and optional `:lemma` keys (extra keys are ignored).
  """
  @spec build_cards([word_input()], String.t() | nil) :: %{String.t() => card()}
  def build_cards(words, language_code \\ "zh") when is_list(words) do
    entries =
      words
      |> Enum.map(&normalize_word/1)
      |> Enum.reject(&(&1.surface == ""))
      |> Enum.reduce(%{}, fn word, acc -> Map.put_new(acc, word.key, word) end)

    if map_size(entries) == 0 do
      %{}
    else
      language = normalize_language(language_code)
      cedict = lookup_cedict(entries, language)
      dict_chars = lookup_dictionary_chars(entries, language)

      Map.new(entries, fn {key, word} ->
        {key, build_card(word, language, cedict, dict_chars)}
      end)
    end
  end

  defp normalize_language(nil), do: "zh"
  defp normalize_language(language), do: language |> to_string() |> String.trim()

  defp normalize_word(word) do
    surface = word |> Map.get(:surface) |> to_string() |> String.trim()
    entry_id = Map.get(word, :entry_id)

    %{
      key: card_key(entry_id, surface),
      surface: surface,
      pinyin: word |> Map.get(:pinyin) |> to_string() |> String.trim(),
      definitions: normalize_definitions(Map.get(word, :definitions)),
      hsk_level: Map.get(word, :hsk_level),
      entry_id: entry_id,
      lemma: Map.get(word, :lemma)
    }
  end

  defp build_card(word, language, cedict, dict_chars) do
    cedict_word = Map.get(cedict, word.surface)
    pinyin = first_present(word.pinyin, cedict_word && cedict_word.pinyin)

    definitions =
      cond do
        word.definitions != [] -> word.definitions
        cedict_word -> normalize_definitions(cedict_word.definitions)
        true -> []
      end

    traditional =
      case cedict_word do
        %{traditional: value} when is_binary(value) and value != "" -> value
        _ -> word.surface
      end

    chars =
      if language == "zh" do
        build_chars(word.surface, pinyin, cedict, dict_chars)
      else
        []
      end

    %{
      key: word.key,
      surface: word.surface,
      traditional: traditional,
      pinyin: pinyin,
      definitions: definitions,
      hsk_level: word.hsk_level,
      entry_id: word.entry_id,
      language: language,
      lemma: word.lemma,
      chars: chars
    }
  end

  defp build_chars(surface, word_pinyin, cedict, dict_chars) do
    graphemes = String.graphemes(surface)
    syllables = String.split(word_pinyin, ~r/\s+/u, trim: true)
    aligned? = length(syllables) == length(graphemes)

    graphemes
    |> Enum.with_index()
    |> Enum.filter(fn {grapheme, _index} -> Tokenizer.han?(grapheme) end)
    |> Enum.map(fn {grapheme, index} ->
      dict_char = Map.get(dict_chars, grapheme)
      cedict_char = Map.get(cedict, grapheme)
      meta = HanziComponents.get(grapheme)

      pinyin =
        cond do
          aligned? -> Enum.at(syllables, index)
          dict_char && present?(dict_char.pinyin) -> String.trim(dict_char.pinyin)
          cedict_char && present?(cedict_char.pinyin) -> String.trim(cedict_char.pinyin)
          true -> nil
        end

      dict_definitions = normalize_definitions(dict_char && dict_char.definitions)
      cedict_definitions = normalize_definitions(cedict_char && cedict_char.definitions)

      definitions =
        if(dict_definitions != [], do: dict_definitions, else: cedict_definitions)
        |> Enum.take(@max_char_definitions)

      decomposition = meta && meta.decomposition

      components =
        decomposition
        |> HanziComponents.component_chars()
        |> Enum.reject(&(&1 == grapheme))
        |> Enum.take(@max_components)
        |> Enum.map(fn component ->
          component_dict = Map.get(dict_chars, component)
          component_cedict = Map.get(cedict, component)

          component_pinyin =
            first_present(
              component_dict && component_dict.pinyin,
              component_cedict && component_cedict.pinyin
            )

          component_definitions =
            cond do
              component_dict && normalize_definitions(component_dict.definitions) != [] ->
                normalize_definitions(component_dict.definitions)

              component_cedict ->
                normalize_definitions(component_cedict.definitions)

              true ->
                []
            end
            |> Enum.take(@max_component_definitions)

          %{
            char: component,
            pinyin: component_pinyin,
            definitions: component_definitions
          }
        end)

      %{
        char: grapheme,
        pinyin: pinyin,
        definitions: definitions,
        hsk_level: dict_char && dict_char.hsk_level,
        decomposition: decomposition,
        radical: meta && meta.radical,
        hint: meta && meta.hint,
        etymology_type: meta && meta.etymology_type,
        components: components
      }
    end)
  end

  defp lookup_cedict(_entries, language) when language != "zh", do: %{}

  defp lookup_cedict(entries, "zh") do
    readings =
      Enum.reduce(entries, %{}, fn {_key, word}, acc ->
        if present?(word.pinyin), do: Map.put(acc, word.surface, word.pinyin), else: acc
      end)

    words = entries |> Map.values() |> Enum.map(& &1.surface)

    (words ++ all_char_terms(entries))
    |> Enum.uniq()
    |> Cedict.lookup_many(readings: readings)
  end

  defp lookup_dictionary_chars(_entries, language) when language != "zh", do: %{}

  defp lookup_dictionary_chars(entries, "zh") do
    chars =
      entries
      |> all_char_terms()
      |> Enum.filter(&Tokenizer.han?/1)

    if chars == [] do
      %{}
    else
      chars
      |> Enum.chunk_every(300)
      |> Enum.flat_map(fn chunk ->
        Repo.all(
          from d in DictionaryEntry,
            where: d.language_code == "zh" and d.simplified in ^chunk
        )
      end)
      |> Enum.group_by(& &1.simplified)
      |> Map.new(fn {char, list} -> {char, Enum.min_by(list, &entry_sort_key/1)} end)
    end
  end

  # Characters needed for a card: every grapheme in the word plus the
  # top-level components of those graphemes (for component chips).
  defp all_char_terms(entries) do
    graphemes =
      entries
      |> Map.values()
      |> Enum.flat_map(fn word -> String.graphemes(word.surface) end)

    components =
      Enum.flat_map(graphemes, fn grapheme ->
        case HanziComponents.get(grapheme) do
          nil -> []
          meta -> HanziComponents.component_chars(meta.decomposition)
        end
      end)

    (graphemes ++ components) |> Enum.uniq()
  end

  # Matches the tokenizer's deterministic preference for polyphones/duplicates.
  defp entry_sort_key(entry) do
    {
      entry.hsk_level || 99,
      entry.frequency_rank || 1_000_000_000,
      entry.pinyin || "",
      entry.id || 0
    }
  end

  defp first_present(primary, fallback) do
    cond do
      present?(primary) -> String.trim(to_string(primary))
      present?(fallback) -> String.trim(to_string(fallback))
      true -> ""
    end
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_), do: false

  defp normalize_definitions(nil), do: []

  defp normalize_definitions(definitions) when is_binary(definitions) do
    case String.trim(definitions) do
      "" -> []
      trimmed -> [trimmed]
    end
  end

  defp normalize_definitions(definitions) when is_list(definitions) do
    definitions
    |> Enum.map(&definition_to_string/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp normalize_definitions(%{} = definitions) do
    definitions
    |> Enum.map(fn {key, value} -> "#{key}: #{definition_to_string(value)}" end)
    |> Enum.reject(&(&1 == ""))
  end

  defp normalize_definitions(other), do: [definition_to_string(other)]

  defp definition_to_string(value) when is_binary(value), do: String.trim(value)

  defp definition_to_string(value) when is_list(value),
    do: Enum.map_join(value, ", ", &to_string/1)

  defp definition_to_string(value) when is_map(value), do: inspect(value)
  defp definition_to_string(value), do: to_string(value)
end
