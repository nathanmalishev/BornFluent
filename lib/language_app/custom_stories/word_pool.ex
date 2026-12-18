defmodule LanguageApp.CustomStories.WordPool do
  @moduledoc """
  Parsing and validation helpers for custom-story word pools.

  A submitted entry is accepted when it is either:

    * an exact HSK dictionary headword, or
    * a phrase that tokenizes completely into known HSK dictionary words using
      the app tokenizer (for example `对了` -> `对` + `了`, or `会话` ->
      `会` + `话`).

  This lets learners include natural colloquial phrases built from HSK words
  without needing a dedicated headword for every combination. The HSK level of
  a phrase is the highest level among its tokens (used only for non-blocking
  level suggestions).

  Words that cannot be recognized are discarded by custom-story requests and
  surfaced to the learner as an "Unrecognized words" list rather than blocking
  submission (`partition_recognized/1`).
  """

  import Ecto.Query

  alias LanguageApp.Content.Tokenizer
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @han_word_regex ~r/^\p{Han}+$/u

  @doc """
  Splits `words` into `{recognized, unrecognized}` preserving order.

  A word is recognized when it is a Han-only string that is either an exact
  HSK dictionary headword with an HSK level or a phrase that tokenizes
  completely into HSK dictionary words with HSK levels. Everything else is
  returned in the unrecognized list so callers can discard and report it.
  """
  @spec partition_recognized([String.t()]) :: {[String.t()], [String.t()]}
  def partition_recognized(words) when is_list(words) do
    candidates = Enum.filter(words, &is_binary/1)
    levels = levels_by_word(candidates)

    Enum.split_with(words, fn word ->
      is_binary(word) and Regex.match?(@han_word_regex, word) and
        is_integer(Map.get(levels, word))
    end)
  end

  @doc """
  Parses raw word-list input (string separated by whitespace/commas/newlines,
  or a list) into a de-duplicated list of Han-word/phrase strings.
  """
  @spec parse(term()) :: [String.t()]
  def parse(input) when is_binary(input) do
    input
    |> String.split(~r/[^\p{Han}]+/u, trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  def parse(words) when is_list(words) do
    words
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  def parse(_), do: []

  @doc """
  Returns a map of `word => hsk_level` for each entry, where `hsk_level` is
  `nil` when the entry is neither a dictionary headword nor a fully tokenizable
  phrase of known words.
  """
  @spec levels_by_word([String.t()]) :: %{String.t() => integer() | nil}
  def levels_by_word(words) when is_list(words) do
    words = Enum.uniq(words)

    if words == [] do
      %{}
    else
      levels = exact_levels(words)
      unresolved = Enum.filter(words, &(not is_integer(Map.get(levels, &1))))

      if unresolved == [] do
        levels
      else
        index = Tokenizer.load_index()

        Enum.reduce(unresolved, levels, fn word, acc ->
          Map.put(acc, word, phrase_level(word, index))
        end)
      end
    end
  end

  @doc "Returns the max HSK level for the given phrase, or nil if any token is unknown."
  @spec phrase_level(String.t(), Tokenizer.index() | nil) :: integer() | nil
  def phrase_level(word, index \\ nil) when is_binary(word) do
    index = index || Tokenizer.load_index()

    tokens = Tokenizer.tokenize(word, index)

    if tokens != [] and
         Enum.all?(tokens, &(&1.dictionary_entry_id != nil and is_integer(&1.hsk_level))) do
      tokens
      |> Enum.map(& &1.hsk_level)
      |> Enum.max()
    end
  end

  defp exact_levels(words) do
    Repo.all(
      from d in DictionaryEntry,
        where: d.simplified in ^words,
        group_by: d.simplified,
        select: {d.simplified, max(d.hsk_level)}
    )
    |> Map.new()
  end
end
