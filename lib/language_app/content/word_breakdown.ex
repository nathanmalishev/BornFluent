defmodule LanguageApp.Content.WordBreakdown do
  @moduledoc """
  Builds fast, preloadable dictionary cards for story tokens.

  A card combines the token's own dictionary entry with fallbacks from the
  local CC-CEDICT table and breaks Chinese words into characters, components,
  radicals, and etymology hints (`LanguageApp.Content.HanziComponents`).

  All database work is batched per story: one CC-CEDICT query set covering every
  unique word/character reading and one query set for single-character
  dictionary entries. The reader embeds the resulting cards as server-rendered
  hidden nodes so desktop hovers never hit the network or database.
  """

  import Ecto.Query

  alias LanguageApp.Content.{Cedict, HanziComponents, Tokenizer}
  alias LanguageApp.Practice.Pinyin
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, TonePairs}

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

  Includes the token surface, reading, and dictionary entry id: an entry can be
  shared by multiple inflected forms (e.g. Russian case forms), and the same
  surface can appear with different readings (e.g. 行/xíng vs 行/háng).
  """
  @spec card_key(integer() | nil, String.t() | nil, String.t() | nil) :: String.t()
  def card_key(entry_id, surface, pinyin \\ "") do
    surface = normalize_text(surface)
    pinyin = normalize_text(pinyin)

    case entry_id do
      id when is_integer(id) -> "e#{id}|#{surface}|#{pinyin}"
      _ -> "s|#{surface}|#{pinyin}"
    end
  end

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
      dict_chars = lookup_dictionary_chars(entries, language)
      char_readings = lookup_char_readings(entries, dict_chars, language)
      cedict = lookup_cedict(entries, language, dict_chars, char_readings)

      Map.new(entries, fn {key, word} ->
        {key, build_card(word, language, cedict, dict_chars, char_readings)}
      end)
    end
  end

  defp normalize_language(nil), do: "zh"
  defp normalize_language(language), do: language |> to_string() |> String.trim()

  defp normalize_word(word) do
    surface = word |> Map.get(:surface) |> normalize_text()
    pinyin = word |> Map.get(:pinyin) |> normalize_text()
    entry_id = Map.get(word, :entry_id)

    %{
      key: card_key(entry_id, surface, pinyin),
      surface: surface,
      pinyin: pinyin,
      definitions: normalize_definitions(Map.get(word, :definitions)),
      hsk_level: Map.get(word, :hsk_level),
      entry_id: entry_id,
      lemma: Map.get(word, :lemma)
    }
  end

  defp build_card(word, language, cedict, dict_chars, char_readings) do
    cedict_word =
      Map.get(cedict, {word.surface, word.pinyin}) ||
        Map.get(cedict, {word.surface, ""})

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
        build_chars(word.surface, pinyin, cedict, dict_chars, char_readings)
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

  defp build_chars(surface, word_pinyin, cedict, dict_chars, char_readings) do
    han_chars = han_graphemes(surface)

    aligned =
      case aligned_pinyin(surface, word_pinyin, char_readings) do
        list when is_list(list) and length(list) == length(han_chars) -> list
        _ -> nil
      end

    lookup_readings = char_lookup_readings(han_chars, aligned)

    han_chars
    |> Enum.with_index()
    |> Enum.map(fn {grapheme, index} ->
      display_reading = aligned && Enum.at(aligned, index)
      lookup_reading = Enum.at(lookup_readings, index)
      candidates = Map.get(dict_chars, grapheme, [])
      dict_first = List.first(candidates)

      cedict_reading =
        cond do
          present?(lookup_reading) -> lookup_reading
          dict_first && present?(dict_first.pinyin) -> normalize_text(dict_first.pinyin)
          true -> ""
        end

      cedict_char =
        Map.get(cedict, {grapheme, cedict_reading}) ||
          Map.get(cedict, {grapheme, ""})

      {dict_char, definitions, hsk_level} =
        choose_char_content(candidates, cedict_char, lookup_reading)

      meta = HanziComponents.get(grapheme)

      pinyin =
        cond do
          present?(display_reading) -> String.trim(display_reading)
          dict_char && present?(dict_char.pinyin) -> String.trim(dict_char.pinyin)
          cedict_char && present?(cedict_char.pinyin) -> String.trim(cedict_char.pinyin)
          true -> nil
        end

      decomposition = meta && meta.decomposition

      components =
        decomposition
        |> HanziComponents.component_chars()
        |> Enum.reject(&(&1 == grapheme))
        |> Enum.take(@max_components)
        |> Enum.map(fn component ->
          {component_pinyin, component_definitions, component_entry_id} =
            component_content(component, cedict, dict_chars)

          %{
            char: component,
            pinyin: component_pinyin,
            definitions: component_definitions,
            entry_id: component_entry_id,
            dependency_ids: candidate_ids(Map.get(dict_chars, component, []))
          }
        end)

      %{
        char: grapheme,
        pinyin: pinyin,
        definitions: definitions,
        hsk_level: hsk_level,
        entry_id: dict_char && dict_char.id,
        dependency_ids: candidate_ids(candidates),
        decomposition: decomposition,
        radical: meta && meta.radical,
        hint: meta && meta.hint,
        etymology_type: meta && meta.etymology_type,
        components: components
      }
    end)
  end

  # Contextual reading wins: exact dictionary entry, then exact CC-CEDICT,
  # then same-base dictionary entry (neutral tone / missing tone on one side),
  # then CC-CEDICT fallback. HSK level comes only from the selected dictionary
  # entry, never from a mismatched reading.
  defp choose_char_content(candidates, cedict_char, contextual) do
    cedict_definitions = normalize_definitions(cedict_char && cedict_char.definitions)

    {dict_char, definitions, hsk_level} =
      if present?(contextual) do
        dict_exact = find_char_entry(candidates, contextual, :exact)
        dict_base = find_char_entry(candidates, contextual, :base)

        cond do
          dict_exact ->
            definitions = choose_definitions(dict_exact, cedict_char, cedict_definitions)
            {dict_exact, definitions, dict_exact.hsk_level}

          cedict_exact_reading?(cedict_char, contextual) ->
            {nil, cedict_definitions, nil}

          dict_base ->
            definitions = choose_definitions(dict_base, cedict_char, cedict_definitions)
            {dict_base, definitions, dict_base.hsk_level}

          true ->
            {nil, cedict_definitions, nil}
        end
      else
        dict_char = List.first(candidates)
        dict_definitions = normalize_definitions(dict_char && dict_char.definitions)

        cond do
          dict_definitions != [] ->
            {dict_char, dict_definitions, dict_char && dict_char.hsk_level}

          dict_char && present?(dict_char.pinyin) ->
            definitions =
              if(cedict_exact_reading?(cedict_char, dict_char.pinyin),
                do: cedict_definitions,
                else: []
              )

            {dict_char, definitions, dict_char.hsk_level}

          true ->
            {dict_char, cedict_definitions, dict_char && dict_char.hsk_level}
        end
      end

    {dict_char, Enum.take(definitions, @max_char_definitions), hsk_level}
  end

  defp choose_definitions(dict_entry, cedict_char, cedict_definitions) do
    dict_definitions = normalize_definitions(dict_entry.definitions)

    cond do
      dict_definitions != [] -> dict_definitions
      cedict_reading_matches?(cedict_char, dict_entry.pinyin) -> cedict_definitions
      true -> []
    end
  end

  defp cedict_reading_matches?(%{pinyin: pinyin}, reading) do
    present?(reading) and present?(pinyin) and
      (TonePairs.tone_signature(pinyin) == TonePairs.tone_signature(reading) or
         TonePairs.base_pinyin(pinyin) == TonePairs.base_pinyin(reading))
  end

  defp cedict_reading_matches?(_cedict_char, _reading), do: false

  defp cedict_exact_reading?(%{pinyin: pinyin}, contextual) do
    present?(contextual) and
      TonePairs.tone_signature(pinyin || "") == TonePairs.tone_signature(contextual)
  end

  defp cedict_exact_reading?(_cedict_char, _contextual), do: false

  defp component_content(component, cedict, dict_chars) do
    component_dict = List.first(Map.get(dict_chars, component, []))
    dict_pinyin = component_dict && normalize_text(component_dict.pinyin)
    dict_definitions = normalize_definitions(component_dict && component_dict.definitions)

    cond do
      dict_definitions != [] ->
        {dict_pinyin, Enum.take(dict_definitions, @max_component_definitions),
         component_dict && component_dict.id}

      true ->
        cedict_entry =
          (dict_pinyin != "" && Map.get(cedict, {component, dict_pinyin})) ||
            Map.get(cedict, {component, ""})

        pinyin = first_present(cedict_entry && cedict_entry.pinyin, dict_pinyin)
        definitions = normalize_definitions(cedict_entry && cedict_entry.definitions)

        entry_id =
          cond do
            cedict_entry && present?(cedict_entry.pinyin) -> nil
            component_dict -> component_dict.id
            true -> nil
          end

        {pinyin, Enum.take(definitions, @max_component_definitions), entry_id}
    end
  end

  defp lookup_char_readings(_entries, _dict_chars, language) when language != "zh", do: %{}

  defp lookup_char_readings(entries, dict_chars, "zh") do
    chars =
      entries
      |> all_char_terms()
      |> Enum.filter(&Tokenizer.han?/1)
      |> Enum.uniq()

    cedict_readings = Cedict.readings_for(chars)

    Map.new(chars, fn char ->
      dict_readings =
        dict_chars
        |> Map.get(char, [])
        |> Enum.map(&normalize_text(&1.pinyin))
        |> Enum.filter(&present?/1)

      readings =
        (dict_readings ++ Map.get(cedict_readings, char, []))
        |> Enum.map(&single_syllable_reading/1)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      {char, readings}
    end)
  end

  defp single_syllable_reading(reading) do
    case Pinyin.split_syllables(reading) do
      {:ok, [_one]} -> String.trim(reading)
      _ -> nil
    end
  end

  defp lookup_cedict(_entries, language, _dict_chars, _char_readings) when language != "zh",
    do: %{}

  defp lookup_cedict(entries, "zh", dict_chars, char_readings) do
    words = Map.values(entries)

    word_pairs =
      Enum.flat_map(words, fn word ->
        if present?(word.pinyin) do
          [{word.surface, word.pinyin}, {word.surface, ""}]
        else
          [{word.surface, ""}]
        end
      end)

    word_cedict = Cedict.lookup_many_by_reading(word_pairs)

    char_pairs =
      Enum.flat_map(words, fn word ->
        han_chars = han_graphemes(word.surface)
        resolved_pinyin = resolve_word_pinyin(word, word_cedict)
        aligned = aligned_pinyin(word.surface, resolved_pinyin, char_readings)
        lookup_readings = char_lookup_readings(han_chars, aligned)

        char_pairs =
          han_chars
          |> Enum.with_index()
          |> Enum.flat_map(fn {char, index} ->
            dict_readings =
              dict_chars
              |> Map.get(char, [])
              |> Enum.map(&normalize_text(&1.pinyin))
              |> Enum.reject(&(&1 == ""))

            readings =
              [Enum.at(lookup_readings, index) | dict_readings]
              |> Enum.reject(&(&1 in [nil, ""]))
              |> Enum.uniq()

            [{char, ""} | Enum.map(readings, &{char, &1})]
          end)

        component_pairs =
          han_chars
          |> Enum.flat_map(&component_chars/1)
          |> Enum.flat_map(fn component ->
            readings =
              dict_chars
              |> Map.get(component, [])
              |> Enum.map(&normalize_text(&1.pinyin))
              |> Enum.reject(&(&1 == ""))
              |> Enum.uniq()

            [{component, ""} | Enum.map(readings, &{component, &1})]
          end)

        char_pairs ++ component_pairs
      end)

    Map.merge(word_cedict, Cedict.lookup_many_by_reading(char_pairs))
  end

  defp resolve_word_pinyin(word, cedict) do
    cedict_word =
      Map.get(cedict, {word.surface, word.pinyin}) ||
        Map.get(cedict, {word.surface, ""})

    first_present(word.pinyin, cedict_word && cedict_word.pinyin)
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
      |> Map.new(fn {char, list} -> {char, Enum.sort_by(list, &entry_sort_key/1)} end)
    end
  end

  # Characters needed for a card: every grapheme in the word plus the
  # top-level components of those graphemes (for component chips).
  defp all_char_terms(entries) do
    graphemes =
      entries
      |> Map.values()
      |> Enum.flat_map(fn word -> String.graphemes(word.surface) end)

    components = Enum.flat_map(graphemes, &component_chars/1)

    (graphemes ++ components) |> Enum.uniq()
  end

  defp component_chars(char) do
    case HanziComponents.get(char) do
      nil -> []
      meta -> HanziComponents.component_chars(meta.decomposition)
    end
  end

  defp han_graphemes(surface) do
    surface
    |> String.graphemes()
    |> Enum.filter(&Tokenizer.han?/1)
  end

  # Display readings preserve erhua (e.g. 空儿 -> ["kòngr", "r"]), but dictionary
  # and CC-CEDICT lookups need the suffixless syllable ("kòng") for the char
  # before 儿. Independent "r" / "èr" readings are left untouched.
  defp char_lookup_readings(han_chars, aligned)
       when is_list(aligned) and length(aligned) == length(han_chars) do
    han_chars
    |> Enum.with_index()
    |> Enum.map(fn {_char, index} -> lookup_reading(aligned, han_chars, index) end)
  end

  defp char_lookup_readings(_han_chars, _aligned), do: []

  defp lookup_reading(aligned, han_chars, index) do
    reading = aligned |> Enum.at(index) |> normalize_text()
    next_char = Enum.at(han_chars, index + 1)
    next_reading = aligned |> Enum.at(index + 1) |> normalize_text()

    if reading != "" and next_char == "儿" and next_reading == "r" and
         String.length(reading) > 1 and String.ends_with?(String.downcase(reading), "r") do
      String.slice(reading, 0, String.length(reading) - 1)
    else
      if reading == "", do: nil, else: reading
    end
  end

  # Segments spaced or concatenated tone-marked pinyin (e.g. "nǐ hǎo",
  # "yínháng", "kěnéng", "yīdiǎnr") into syllables aligned with Han characters.
  # Prefers candidate readings from the dictionary/CC-CEDICT so ambiguous
  # splits (kě+néng vs kěn+éng, bié+rén vs biér+én) resolve using the actual
  # characters; falls back to Practice.Pinyin (with erhua validation) when
  # character readings are unavailable.
  defp aligned_pinyin(_surface, pinyin, _readings) when not is_binary(pinyin), do: nil

  defp aligned_pinyin(surface, pinyin, char_readings) do
    pinyin = String.trim(pinyin)
    han_chars = han_graphemes(surface)

    if pinyin == "" or han_chars == [] do
      nil
    else
      align_by_candidates(han_chars, pinyin, char_readings) ||
        fallback_aligned_pinyin(surface, pinyin, han_chars)
    end
  end

  defp align_by_candidates(han_chars, pinyin, char_readings) do
    normalized = TonePairs.tone_signature(pinyin)
    base = TonePairs.base_pinyin(pinyin)
    graphemes = String.graphemes(normalized)

    if normalized == "" or base == "" or String.length(base) != length(graphemes) do
      nil
    else
      case do_align_candidates(han_chars, base, graphemes, 0, char_readings, []) do
        {:ok, syllables} -> syllables
        :error -> nil
      end
    end
  end

  defp do_align_candidates([], "", graphemes, offset, _char_readings, acc) do
    if offset == length(graphemes), do: {:ok, Enum.reverse(acc)}, else: :error
  end

  defp do_align_candidates([char | rest], remaining_base, graphemes, offset, char_readings, acc) do
    char_readings
    |> Map.get(char, [])
    |> Enum.find_value(fn reading ->
      reading_base = TonePairs.base_pinyin(reading)

      if reading_base != "" and String.starts_with?(remaining_base, reading_base) do
        consumed = String.length(reading_base)
        display = graphemes |> Enum.slice(offset, consumed) |> Enum.join()

        case do_align_candidates(
               rest,
               String.replace_prefix(remaining_base, reading_base, ""),
               graphemes,
               offset + consumed,
               char_readings,
               [display | acc]
             ) do
          {:ok, result} -> {:ok, result}
          :error -> nil
        end
      end
    end) || :error
  end

  defp do_align_candidates([], _remaining, _graphemes, _offset, _char_readings, _acc),
    do: :error

  defp fallback_aligned_pinyin(surface, pinyin, han_chars) do
    case Pinyin.syllables_from_text_and_pinyin(surface, pinyin) do
      {:ok, entries} ->
        syllables = Enum.map(entries, & &1.citation_pinyin)

        if length(syllables) == length(han_chars) and not false_erhua?(syllables, han_chars) do
          syllables
        else
          nil
        end

      {:error, _reason} ->
        nil
    end
  end

  defp false_erhua?(syllables, han_chars) do
    syllables
    |> Enum.with_index()
    |> Enum.any?(fn {syllable, index} ->
      trimmed = String.trim(syllable)
      next_char = Enum.at(han_chars, index + 1)

      String.length(trimmed) > 1 and String.ends_with?(String.downcase(trimmed), "r") and
        TonePairs.base_pinyin(trimmed) != "er" and next_char != "儿"
    end)
  end

  defp candidate_ids(candidates) when is_list(candidates) do
    candidates
    |> Enum.map(& &1.id)
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  defp candidate_ids(_candidates), do: []

  defp find_char_entry([], _pinyin, _mode), do: nil

  defp find_char_entry(candidates, pinyin, mode) when is_list(candidates) do
    target_signature = TonePairs.tone_signature(pinyin)
    target_base = TonePairs.base_pinyin(pinyin)

    Enum.find(candidates, fn entry ->
      case mode do
        :exact -> TonePairs.tone_signature(entry.pinyin || "") == target_signature
        :base -> TonePairs.base_pinyin(entry.pinyin || "") == target_base
      end
    end)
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

  defp normalize_text(nil), do: ""
  defp normalize_text(value), do: value |> to_string() |> String.trim()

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
