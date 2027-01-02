defmodule LanguageApp.Content.Tokenizer.French do
  @moduledoc """
  Deterministic French tokenizer over whitespace/punctuation with dictionary
  form lookup.

  French is an inflected language whose orthography carries its accents, so
  this module segments runs of contiguous Latin letters (including accented
  letters such as á, é, è, ê, ë, ç, œ, ù and ü, plus combining marks) and
  resolves each surface form against `dictionary_entries` (and, when
  populated, `dictionary_forms`). Character offsets are 0-based grapheme
  indices matching `Library.Sentence`/`Content.Timing` contracts.

  Unlike Spanish, apostrophes (`'`, `’`) and hyphens (`-`) are **separators**,
  not joiners: `"l'école d'aujourd'hui"` tokenizes to
  `["l", "école", "d", "aujourd", "hui"]` and `"peut-être"` to
  `["peut", "être"]`.

  Surface forms are normalized by trimming, lowercasing, and applying Unicode
  NFC while **preserving accents**: `cote` and `côte` remain distinct entries.
  """

  import Ecto.Query

  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, DictionaryForm}

  @latin_letter_regex ~r/^\p{Latin}[\p{Latin}\p{M}]*$/u
  @combining_mark_regex ~r/^\p{M}+$/u
  @latin_regex ~r/\p{Latin}/u
  @allowed_text_regex ~r/^[\p{Latin}\p{M}\s\d.,!?;:()«»"—–\-…'"’]+$/u

  @type entry :: %{
          id: integer() | nil,
          simplified: String.t(),
          pinyin: String.t(),
          headword_pinyin: String.t() | nil,
          hsk_level: integer() | nil,
          frequency_rank: integer() | nil,
          lemma: String.t() | nil
        }

  @type index :: %{
          by_surface: %{String.t() => entry()},
          by_simplified: %{String.t() => entry()},
          max_length: non_neg_integer()
        }

  @type token :: %{
          position: non_neg_integer(),
          surface: String.t(),
          lemma: String.t() | nil,
          pinyin: String.t(),
          dictionary_pinyin: String.t() | nil,
          hsk_level: integer() | nil,
          dictionary_entry_id: integer() | nil,
          char_start: non_neg_integer(),
          char_end: non_neg_integer()
        }

  @doc "Builds a French lookup index from dictionary entries."
  @spec build_index([DictionaryEntry.t() | map()]) :: index()
  def build_index(entries) when is_list(entries) do
    normalized =
      entries |> Enum.map(&normalize_entry/1) |> Enum.reject(&(&1.simplified in [nil, ""]))

    by_surface =
      Enum.reduce(normalized, %{}, fn entry, acc ->
        key = normalize_form(entry.simplified)
        acc = Map.put_new(acc, key, entry)
        Map.put_new(acc, normalize_form(entry.lemma || entry.simplified), entry)
      end)

    by_simplified = Map.new(normalized, fn entry -> {entry.simplified, entry} end)

    %{by_surface: by_surface, by_simplified: by_simplified, max_length: 1}
  end

  @doc "Adds extra entries to an index without overriding existing entries."
  @spec augment_index(index(), [DictionaryEntry.t() | map()]) :: index()
  def augment_index(
        %{by_surface: existing, by_simplified: existing_simplified, max_length: max} = index,
        entries
      )
      when is_list(entries) do
    {surface, simplified} =
      Enum.reduce(entries, {existing, existing_simplified}, fn entry, {acc, simp_acc} ->
        normalized = normalize_entry(entry)

        if normalized.simplified in [nil, ""] do
          {acc, simp_acc}
        else
          {
            acc
            |> Map.put_new(normalize_form(normalized.simplified), normalized)
            |> Map.put_new(normalize_form(normalized.lemma || normalized.simplified), normalized),
            Map.put_new(simp_acc, normalized.simplified, normalized)
          }
        end
      end)

    %{index | by_surface: surface, by_simplified: simplified, max_length: max}
  end

  @doc "Loads French dictionary entries and optional inflected forms from the DB."
  @spec load_index(keyword()) :: index()
  def load_index(opts \\ []) do
    query = from d in DictionaryEntry, where: d.language_code == "fr"

    query =
      case Keyword.get(opts, :hsk_level) do
        nil ->
          query

        level when is_integer(level) ->
          where(query, [d], is_nil(d.hsk_level) or d.hsk_level <= ^level)
      end

    entries = query |> Repo.all()
    index = build_index(entries)

    forms = load_forms(entries)
    %{index | by_surface: Map.merge(forms, index.by_surface), by_simplified: index.by_simplified}
  end

  @doc "Tokenizes French text against an index or entry list."
  @spec tokenize(String.t(), index() | [DictionaryEntry.t() | map()] | nil) :: [token()]
  def tokenize(text, index_or_entries \\ nil) when is_binary(text) do
    index = normalize_index(index_or_entries)
    graphemes = text |> String.graphemes() |> List.to_tuple()
    total = tuple_size(graphemes)

    do_tokenize(graphemes, total, 0, 0, index, [])
    |> Enum.reverse()
  end

  @doc "Convenience wrapper loading the French dictionary from the DB."
  @spec tokenize_with_dictionary(String.t(), keyword()) :: [token()]
  def tokenize_with_dictionary(text, opts \\ []) do
    tokenize(text, load_index(opts))
  end

  @doc "Gap spans (punctuation/whitespace/separators/unknown) not covered by tokens."
  @spec gaps(String.t(), [token()]) :: [{non_neg_integer(), non_neg_integer(), String.t()}]
  def gaps(text, tokens), do: LanguageApp.Content.Tokenizer.gaps(text, tokens)

  @doc "True when `grapheme` is a Latin letter (optionally with combining marks)."
  @spec latin_letter?(String.t()) :: boolean()
  def latin_letter?(grapheme) when is_binary(grapheme) do
    Regex.match?(@latin_letter_regex, grapheme)
  end

  def latin_letter?(_), do: false

  @doc "Normalizes a French surface form for lookup, preserving accents and NFC."
  @spec normalize_form(String.t()) :: String.t()
  def normalize_form(form) when is_binary(form) do
    form
    |> String.trim()
    |> String.downcase()
    |> String.normalize(:nfc)
  end

  def normalize_form(_), do: ""

  @doc "Returns true for French (Latin-script) target text with French punctuation."
  @spec french_text?(String.t()) :: boolean()
  def french_text?(text) when is_binary(text) do
    Regex.match?(@allowed_text_regex, text) and Regex.match?(@latin_regex, text)
  end

  def french_text?(_), do: false

  ## Internal

  defp do_tokenize(_graphemes, total, pos, _position, _index, acc) when pos >= total, do: acc

  defp do_tokenize(graphemes, total, pos, position, index, acc) do
    grapheme = elem(graphemes, pos)

    if latin_letter?(grapheme) do
      {surface, start_pos, end_pos} = collect_word(graphemes, total, pos, pos, "")

      entry = lookup(index, surface)

      token = %{
        position: position,
        surface: surface,
        lemma: entry && (entry.lemma || entry.simplified),
        pinyin: (entry && (entry.pinyin || "")) || "",
        dictionary_pinyin: entry && (entry.headword_pinyin || entry.pinyin),
        hsk_level: entry && entry.hsk_level,
        dictionary_entry_id: entry && entry.id,
        char_start: start_pos,
        char_end: end_pos
      }

      do_tokenize(graphemes, total, end_pos, position + 1, index, [token | acc])
    else
      do_tokenize(graphemes, total, pos + 1, position, index, acc)
    end
  end

  defp collect_word(_graphemes, total, pos, start_pos, acc) when pos >= total do
    {acc, start_pos, pos}
  end

  defp collect_word(graphemes, total, pos, start_pos, acc) do
    grapheme = elem(graphemes, pos)

    cond do
      latin_letter?(grapheme) ->
        collect_word(graphemes, total, pos + 1, start_pos, acc <> grapheme)

      acc != "" and Regex.match?(@combining_mark_regex, grapheme) ->
        collect_word(graphemes, total, pos + 1, start_pos, acc <> grapheme)

      true ->
        {acc, start_pos, pos}
    end
  end

  defp lookup(%{by_surface: by_surface}, surface) do
    normalized = normalize_form(surface)
    Map.get(by_surface, normalized)
  end

  defp normalize_index(nil), do: load_index()
  defp normalize_index(%{by_surface: _} = index), do: index
  defp normalize_index(entries) when is_list(entries), do: build_index(entries)

  defp normalize_entry(%DictionaryEntry{} = entry) do
    pinyin = entry.pinyin || ""

    %{
      id: entry.id,
      simplified: entry.simplified,
      pinyin: pinyin,
      headword_pinyin: pinyin,
      hsk_level: entry.hsk_level,
      frequency_rank: entry.frequency_rank,
      lemma: Map.get(entry, :lemma)
    }
  end

  defp normalize_entry(%{} = entry) do
    pinyin = fetch(entry, :pinyin) || fetch(entry, :reading) || ""

    %{
      id: fetch(entry, :id),
      simplified: fetch(entry, :simplified) || fetch(entry, :headword),
      pinyin: pinyin,
      headword_pinyin: pinyin,
      hsk_level: fetch(entry, :hsk_level) || fetch(entry, :level),
      frequency_rank: fetch(entry, :frequency_rank),
      lemma: fetch(entry, :lemma)
    }
  end

  defp load_forms([]), do: %{}

  defp load_forms(entries) do
    try do
      entry_ids = Enum.map(entries, & &1.id)

      Repo.all(
        from f in DictionaryForm,
          join: d in DictionaryEntry,
          on: d.id == f.dictionary_entry_id,
          where:
            f.language_code == "fr" and d.language_code == "fr" and
              f.dictionary_entry_id in ^entry_ids,
          select: {f.surface, f.reading, d}
      )
      |> Enum.reduce(%{}, fn {surface, reading, entry}, acc ->
        normalized = normalize_entry(entry)

        normalized =
          if is_binary(reading) and String.trim(reading) != "" do
            Map.put(normalized, :pinyin, String.trim(reading))
          else
            normalized
          end

        Map.put_new(acc, normalize_form(surface), normalized)
      end)
    rescue
      _ -> %{}
    end
  end

  defp fetch(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end
end
