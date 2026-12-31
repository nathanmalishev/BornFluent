defmodule LanguageApp.Content.Tokenizer do
  @moduledoc """
  Deterministic longest-match segmentation for Mandarin text against the
  dictionary.

  ## Contract

  `char_start`/`char_end` are 0-based **grapheme** indices into the input
  text (`String.graphemes/1`), with `char_end` exclusive. They therefore match
  `String.length/1` and `String.slice/3`, regardless of UTF-8 byte length.

  Tokens cover dictionary words and unknown Han characters; punctuation and
  whitespace are gaps (the UI renders them directly from `zh_text`). When a
  Han character is not part of any dictionary entry, a single-character
  fallback token is emitted with `dictionary_entry_id: nil`, `hsk_level: nil`
  and `pinyin: ""`.

  ## Algorithm

  At each position in the text:

    1. If the character is not Han (`\\p{Han}`), skip it as a gap (punctuation,
       whitespace, symbols).
    2. Otherwise try the longest dictionary match starting at that position
       (bounded by the longest dictionary headword). The first match wins.
    3. If no multi-character match exists, look up the single character.
    4. If the single character is not in the dictionary, emit an unknown
       one-character token.

  Dictionary entries for the same `simplified` form (polyphones / duplicate
  HSK rows) are resolved deterministically: lowest `hsk_level` first, then
  lowest `frequency_rank` (nulls last), then `pinyin`, then `id`.

  ## Examples

      index = Tokenizer.load_index()
      Tokenizer.tokenize("你好世界。", index)
      #=> [
      #=>   %{position: 0, surface: "你好", ..., char_start: 0, char_end: 2},
      #=>   %{position: 1, surface: "世界", ..., char_start: 2, char_end: 4}
      #=> ]
  """

  import Ecto.Query

  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @type entry :: %{
          id: integer() | nil,
          simplified: String.t(),
          traditional: String.t() | nil,
          pinyin: String.t(),
          hsk_level: integer() | nil,
          frequency_rank: integer() | nil
        }

  @type index :: %{by_simplified: %{String.t() => entry()}, max_length: non_neg_integer()}

  @type token :: %{
          position: non_neg_integer(),
          surface: String.t(),
          pinyin: String.t(),
          hsk_level: integer() | nil,
          dictionary_entry_id: integer() | nil,
          char_start: non_neg_integer(),
          char_end: non_neg_integer()
        }

  @han_regex ~r/^\p{Han}$/u

  @doc """
  Builds a lookup index from a list of dictionary entries.

  Accepts `%LanguageApp.Vocabulary.DictionaryEntry{}` structs or plain maps with
  atom or string keys (`:id`/`:simplified`/`:pinyin`/`:hsk_level`/
  `:frequency_rank`). Duplicate simplified forms are collapsed deterministically
  (see module docs).
  """
  @spec build_index([DictionaryEntry.t() | map()]) :: index()
  def build_index(entries) when is_list(entries) do
    grouped =
      entries
      |> Enum.map(&normalize_entry/1)
      |> Enum.reject(&(&1.simplified in [nil, ""]))
      |> Enum.group_by(& &1.simplified)

    by_simplified =
      Map.new(grouped, fn {simplified, candidates} ->
        {simplified, Enum.min_by(candidates, &entry_sort_key/1)}
      end)

    max_length =
      by_simplified
      |> Map.keys()
      |> Enum.map(&String.length/1)
      |> Enum.max(fn -> 0 end)

    %{by_simplified: by_simplified, max_length: max_length}
  end

  @doc """
  Returns an index extended with extra entries (for example proper names with
  pinyin for authored stories). Existing dictionary entries win on conflicts;
  extra entries are typically emitted with `id: nil` and `hsk_level: nil`.
  """
  @spec augment_index(index(), [DictionaryEntry.t() | map()]) :: index()
  def augment_index(%{by_simplified: existing, max_length: max_length} = index, entries)
      when is_list(entries) do
    new_entries =
      entries
      |> Enum.map(&normalize_entry/1)
      |> Enum.reject(fn entry ->
        entry.simplified in [nil, ""] or Map.has_key?(existing, entry.simplified)
      end)

    if new_entries == [] do
      index
    else
      merged =
        Enum.reduce(new_entries, existing, fn entry, acc ->
          Map.put_new(acc, entry.simplified, entry)
        end)

      merged_max =
        merged
        |> Map.keys()
        |> Enum.map(&String.length/1)
        |> Enum.max(fn -> max_length end)

      %{index | by_simplified: merged, max_length: merged_max}
    end
  end

  @doc """
  Loads all dictionary entries from the database and builds an index.

  Options:

    * `:language` - language code to load (default `"zh"`); keeps entries from
      other languages (for example Russian) out of the Chinese index and prompt
    * `:hsk_level` - when given, include only entries with `hsk_level <= level`
      (still full lookup; normally omit so out-of-level words are detected).
  """
  @spec load_index(keyword()) :: index()
  def load_index(opts \\ []) do
    language = Keyword.get(opts, :language, "zh")
    query = from(d in DictionaryEntry, where: d.language_code == ^language)

    query =
      case Keyword.get(opts, :hsk_level) do
        nil ->
          query

        level when is_integer(level) ->
          where(query, [d], is_nil(d.hsk_level) or d.hsk_level <= ^level)
      end

    query
    |> Repo.all()
    |> build_index()
  end

  @doc """
  Tokenizes `zh_text` against an index (or a list of entries, which is indexed
  on the fly).
  """
  @spec tokenize(String.t(), index() | [DictionaryEntry.t() | map()]) :: [token()]
  def tokenize(zh_text, index_or_entries \\ nil) when is_binary(zh_text) do
    index = normalize_index(index_or_entries)
    graphemes = zh_text |> String.graphemes() |> List.to_tuple()

    do_tokenize(graphemes, tuple_size(graphemes), 0, index, 0, [])
    |> Enum.reverse()
  end

  @doc """
  Convenience wrapper that loads the database dictionary first.
  """
  @spec tokenize_with_dictionary(String.t(), keyword()) :: [token()]
  def tokenize_with_dictionary(zh_text, opts \\ []) do
    tokenize(zh_text, load_index(opts))
  end

  @doc """
  Returns the gap spans (punctuation/whitespace/unknown non-Han) as
  `{char_start, char_end, text}` tuples. Useful for UI/tests; not used by the
  tokenizer itself.
  """
  @spec gaps(String.t(), [token()]) :: [{non_neg_integer(), non_neg_integer(), String.t()}]
  def gaps(zh_text, tokens) when is_binary(zh_text) and is_list(tokens) do
    graphemes = String.graphemes(zh_text)
    count = length(graphemes)

    covers =
      Enum.map(tokens, fn %{char_start: start, char_end: finish} ->
        {start, finish}
      end)

    covered =
      Enum.reduce(covers, MapSet.new(), fn {start, finish}, acc ->
        Enum.reduce(start..(finish - 1)//1, acc, fn i, inner -> MapSet.put(inner, i) end)
      end)

    graphemes
    |> Enum.with_index()
    |> Enum.reduce([], fn {grapheme, idx}, acc ->
      if MapSet.member?(covered, idx) do
        acc
      else
        case acc do
          [{start, finish, text} | rest] when finish == idx ->
            [{start, idx + 1, text <> grapheme} | rest]

          _ ->
            [{idx, idx + 1, grapheme} | acc]
        end
      end
    end)
    |> Enum.reverse()
    |> Enum.map(fn {start, finish, text} ->
      # Clamp to glyph count for indexes beyond the text (should not happen).
      if start < count do
        {start, min(finish, count), text}
      else
        {start, finish, text}
      end
    end)
  end

  @doc """
  True when `grapheme` is a Han character.
  """
  @spec han?(String.t()) :: boolean()
  def han?(grapheme) when is_binary(grapheme), do: Regex.match?(@han_regex, grapheme)
  def han?(_), do: false

  ## Internal

  defp do_tokenize(_graphemes, total, pos, _index, _position, acc) when pos >= total do
    acc
  end

  defp do_tokenize(graphemes, total, pos, index, position, acc) do
    grapheme = elem(graphemes, pos)

    if han?(grapheme) do
      case longest_match(graphemes, total, pos, index) do
        {surface, entry, length} ->
          token = %{
            position: position,
            surface: surface,
            pinyin: entry.pinyin || "",
            hsk_level: entry.hsk_level,
            dictionary_entry_id: entry.id,
            char_start: pos,
            char_end: pos + length
          }

          do_tokenize(graphemes, total, pos + length, index, position + 1, [token | acc])

        nil ->
          token = %{
            position: position,
            surface: grapheme,
            pinyin: "",
            hsk_level: nil,
            dictionary_entry_id: nil,
            char_start: pos,
            char_end: pos + 1
          }

          do_tokenize(graphemes, total, pos + 1, index, position + 1, [token | acc])
      end
    else
      # Punctuation, whitespace, ASCII, symbols are gaps rendered by the UI.
      do_tokenize(graphemes, total, pos + 1, index, position, acc)
    end
  end

  defp longest_match(_graphemes, _total, _pos, %{max_length: 0}), do: nil

  defp longest_match(graphemes, total, pos, %{by_simplified: by_simplified, max_length: max}) do
    upper = min(max, total - pos)

    Enum.find_value(upper..1//-1, fn length ->
      surface = slice_tuple(graphemes, pos, length)

      case Map.get(by_simplified, surface) do
        nil -> nil
        entry -> {surface, entry, length}
      end
    end)
  end

  defp slice_tuple(graphemes, start, length) do
    start..(start + length - 1)//1
    |> Enum.map(&elem(graphemes, &1))
    |> Enum.join()
  end

  defp normalize_index(nil), do: load_index()

  defp normalize_index(%{by_simplified: _, max_length: _} = index), do: index

  defp normalize_index(entries) when is_list(entries), do: build_index(entries)

  defp normalize_index(%{} = map) do
    # Accept a plain `%{simplified => entry}` map for convenience.
    entries =
      Enum.map(map, fn {simplified, entry} ->
        entry
        |> normalize_entry()
        |> Map.put(:simplified, to_string(simplified))
      end)

    build_index(entries)
  end

  defp normalize_entry(%DictionaryEntry{} = entry) do
    %{
      id: entry.id,
      simplified: entry.simplified,
      traditional: entry.traditional,
      pinyin: entry.pinyin || "",
      hsk_level: entry.hsk_level,
      frequency_rank: entry.frequency_rank
    }
  end

  defp normalize_entry(%{} = entry) do
    %{
      id: fetch(entry, :id),
      simplified: fetch(entry, :simplified),
      traditional: fetch(entry, :traditional),
      pinyin: fetch(entry, :pinyin) || "",
      hsk_level: fetch(entry, :hsk_level),
      frequency_rank: fetch(entry, :frequency_rank)
    }
  end

  defp fetch(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} ->
        value

      :error ->
        Map.get(map, Atom.to_string(key))
    end
  end

  defp entry_sort_key(entry) do
    {
      entry.hsk_level || 99,
      entry.frequency_rank || 1_000_000_000,
      entry.pinyin || "",
      entry.id || 0
    }
  end
end
