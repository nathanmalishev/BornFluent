defmodule LanguageApp.Content.Cedict do
  @moduledoc """
  Local CC-CEDICT lookup used as a free fallback before calling DeepSeek for
  dictionary definitions.

  Matches by simplified or traditional form, prefers entries matching a known
  pinyin reading, and otherwise prefers common (lowercase) readings over
  proper-noun entries.
  """

  import Ecto.Query

  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.CedictEntry
  alias LanguageApp.Vocabulary.TonePairs

  @type result :: %{
          simplified: String.t(),
          traditional: String.t(),
          pinyin: String.t(),
          definitions: [String.t()],
          hsk_level: nil
        }

  @doc """
  Looks up a word in the local CC-CEDICT table.

  Options: `:pinyin` - optional known reading used to prefer the matching entry.
  """
  @spec lookup(String.t(), keyword()) :: {:ok, result()} | :not_found
  def lookup(word, opts \\ []) when is_binary(word) do
    word = String.trim(word)

    if word == "" do
      :not_found
    else
      entries =
        Repo.all(
          from c in CedictEntry,
            where: c.simplified == ^word or c.traditional == ^word
        )

      case choose(entries, word, opts) do
        nil ->
          :not_found

        entry ->
          {:ok, to_result(entry)}
      end
    end
  end

  @doc """
  Batched CC-CEDICT lookup for many words/characters.

  Runs at most one query per chunk of 300 terms and returns a map of trimmed
  term to the same result shape as `lookup/2`. Missing terms are omitted.

  Options: `:readings` - a map of term to known pinyin reading used to prefer
  the matching polyphone entry (same semantics as `lookup/2`'s `:pinyin`).
  """
  @spec lookup_many([String.t()], keyword()) :: %{String.t() => result()}
  def lookup_many(words, opts \\ []) when is_list(words) do
    readings = Keyword.get(opts, :readings, %{})

    words
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.map(fn term -> {term, normalize_reading(Map.get(readings, term))} end)
    |> lookup_many_by_reading()
    |> Map.new(fn {{term, _reading}, result} -> {term, result} end)
  end

  @doc """
  Batched list of distinct CC-CEDICT readings for each term.

  Used to validate/disambiguate pinyin syllable boundaries against known
  character readings. Queries at most 300 terms per chunk.
  """
  @spec readings_for([String.t()]) :: %{String.t() => [String.t()]}
  def readings_for(terms) when is_list(terms) do
    terms
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.chunk_every(300)
    |> Enum.reduce(%{}, fn chunk, acc ->
      Repo.all(
        from c in CedictEntry,
          where: c.simplified in ^chunk or c.traditional in ^chunk,
          select: %{simplified: c.simplified, traditional: c.traditional, pinyin: c.pinyin}
      )
      |> Enum.reduce(acc, fn entry, grouped ->
        pinyin = normalize_reading(entry.pinyin)

        if pinyin == "" do
          grouped
        else
          grouped = Map.update(grouped, entry.simplified, [pinyin], &[pinyin | &1])

          if entry.traditional == entry.simplified do
            grouped
          else
            Map.update(grouped, entry.traditional, [pinyin], &[pinyin | &1])
          end
        end
      end)
    end)
    |> Map.new(fn {term, readings} -> {term, readings |> Enum.uniq() |> Enum.reverse()} end)
  end

  def readings_for(_), do: %{}

  @doc """
  Batched CC-CEDICT lookup keyed by `{term, reading}` pairs.

  Tokens with the same surface but different readings (for example `行/háng`
  and `行/xíng`) each get their own selected entry while still sharing the
  same chunked database queries. Returns `%{{term, reading} => result}`.
  """
  @spec lookup_many_by_reading([{String.t(), String.t() | nil}]) ::
          %{{String.t(), String.t()} => result()}
  def lookup_many_by_reading(pairs) when is_list(pairs) do
    normalized_pairs =
      pairs
      |> Enum.map(fn {term, reading} ->
        {term |> to_string() |> String.trim(), normalize_reading(reading)}
      end)
      |> Enum.reject(fn {term, _reading} -> term == "" end)
      |> Enum.uniq()

    by_term =
      normalized_pairs
      |> Enum.map(&elem(&1, 0))
      |> Enum.uniq()
      |> Enum.chunk_every(300)
      |> Enum.reduce(%{}, fn chunk, acc ->
        entries =
          Repo.all(
            from c in CedictEntry,
              where: c.simplified in ^chunk or c.traditional in ^chunk
          )

        Enum.reduce(entries, acc, fn entry, grouped ->
          grouped = Map.update(grouped, entry.simplified, [entry], &[entry | &1])

          if entry.traditional == entry.simplified do
            grouped
          else
            Map.update(grouped, entry.traditional, [entry], &[entry | &1])
          end
        end)
      end)

    Enum.reduce(normalized_pairs, %{}, fn {term, reading} = pair, acc ->
      pinyin = if reading == "", do: nil, else: reading

      case choose(Map.get(by_term, term, []), term, pinyin: pinyin) do
        nil -> acc
        entry -> Map.put(acc, pair, to_result(entry))
      end
    end)
  end

  defp normalize_reading(value) when is_binary(value), do: String.trim(value)
  defp normalize_reading(_value), do: ""

  defp to_result(entry) do
    %{
      simplified: entry.simplified,
      traditional: entry.traditional,
      pinyin: entry.pinyin,
      definitions: entry.definitions,
      hsk_level: nil
    }
  end

  defp choose([], _word, _opts), do: nil

  defp choose(entries, word, opts) do
    pinyin =
      case Keyword.get(opts, :pinyin) do
        value when is_binary(value) -> String.trim(value)
        _ -> ""
      end

    entries
    |> Enum.sort_by(fn entry ->
      {
        exact_reading_penalty(entry, pinyin),
        if(entry.simplified == word, do: 0, else: 1),
        base_pinyin_penalty(entry, pinyin),
        proper_noun_penalty(entry.pinyin_numbered),
        entry.id
      }
    end)
    |> List.first()
  end

  defp exact_reading_penalty(entry, pinyin) when pinyin != "" do
    target = TonePairs.tone_signature(pinyin)
    candidate = TonePairs.tone_signature(entry.pinyin)

    if target != "" and candidate == target, do: 0, else: 1
  end

  defp exact_reading_penalty(_entry, _pinyin), do: 0

  defp base_pinyin_penalty(entry, pinyin) when pinyin != "" do
    target = TonePairs.base_pinyin(pinyin)
    candidate = TonePairs.base_pinyin(entry.pinyin)

    if target != "" and candidate == target, do: 0, else: 1
  end

  defp base_pinyin_penalty(_entry, _pinyin), do: 0

  defp proper_noun_penalty(pinyin_numbered) when is_binary(pinyin_numbered) do
    if Regex.match?(~r/^[A-Z]/, pinyin_numbered), do: 1, else: 0
  end

  defp proper_noun_penalty(_pinyin_numbered), do: 0
end
