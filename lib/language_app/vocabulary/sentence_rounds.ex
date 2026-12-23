defmodule LanguageApp.Vocabulary.SentenceRounds do
  @moduledoc """
  Builds fill-in-the-blank sentence rounds for the tone-guesser sentence mode
  (`/vocab/tone-guess`).

  Rounds are built from published library sentences (excluding user-submitted
  custom stories). One or two dictionary-linked tokens are blanked out in each
  sentence, and for each blank the learner chooses between the original word
  and a dictionary word with the same segmental pronunciation but a different
  tone (reusing the tone-pair rules from
  `LanguageApp.Vocabulary.TonePairs`). This turns an existing HSK sentence into
  a listening/tone exercise by swapping out words from the preloaded
  dictionary.

  Sentences with no token that has a tone-contrast counterpart in the
  dictionary are skipped.

  `list_rounds/1` accepts:

    * `:limit` - maximum number of rounds (default 20)
    * `:hsk_level` - restrict to published stories at HSK level 1..9
    * `:seed` - non-negative integer used for deterministic shuffling, choice
      of one/two blanks, distractor selection, and option order; omit for a
      random session. The same seed and data always return the same rounds.
  """

  import Ecto.Query

  alias LanguageApp.Library.{Chapter, Sentence, Story, Token}
  alias LanguageApp.Practice.Pinyin
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry
  alias LanguageApp.Vocabulary.TonePairs

  @default_limit 20

  @type blank :: %{
          index: non_neg_integer(),
          token_position: integer(),
          char_start: integer() | nil,
          char_end: integer() | nil,
          entry: DictionaryEntry.t(),
          options: [DictionaryEntry.t()]
        }

  @type round :: %{
          question_key: String.t(),
          sentence: Sentence.t(),
          blanks: [blank()]
        }

  @doc """
  Builds a deterministic (when `:seed` is given) list of sentence rounds.
  """
  @spec list_rounds(keyword()) :: [round()]
  def list_rounds(opts \\ []) do
    limit = normalize_limit(Keyword.get(opts, :limit, @default_limit))
    hsk_level = normalize_hsk_level(Keyword.get(opts, :hsk_level))
    seed = normalize_seed(Keyword.get(opts, :seed))

    if limit == 0 do
      []
    else
      rng = seed_rng(seed)
      variants_by_base = fetch_variants_by_base()

      sentence_items =
        hsk_level
        |> fetch_sentences()
        |> Enum.map(&sentence_candidates(&1, variants_by_base))
        |> Enum.reject(&(&1.candidates == []))

      {sentence_items, rng} = seeded_shuffle(sentence_items, rng)

      {rounds, _rng} =
        Enum.reduce_while(sentence_items, {[], rng}, fn %{
                                                          sentence: sentence,
                                                          candidates: candidates
                                                        },
                                                        {acc, rng} ->
          if length(acc) >= limit do
            {:halt, {acc, rng}}
          else
            {round, rng} = build_round(sentence, candidates, rng)
            {:cont, {[round | acc], rng}}
          end
        end)

      Enum.reverse(rounds)
    end
  end

  defp fetch_sentences(hsk_level) do
    tokens_query = from t in Token, order_by: t.position, preload: [:dictionary_entry]

    query =
      from s in Sentence,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: story in Story,
        on: story.id == c.story_id,
        where: story.status == "published" and story.source != "custom",
        where: not is_nil(s.zh_text) and s.zh_text != "",
        order_by: [
          asc: coalesce(s.hsk_level, story.hsk_level),
          asc: story.id,
          asc: c.position,
          asc: s.position,
          asc: s.id
        ],
        preload: [tokens: ^tokens_query]

    query =
      if is_integer(hsk_level) do
        where(query, [s, _c, story], coalesce(s.hsk_level, story.hsk_level) == ^hsk_level)
      else
        query
      end

    Repo.all(query)
  end

  defp fetch_variants_by_base do
    Repo.all(
      from d in DictionaryEntry,
        where: not is_nil(d.pinyin),
        order_by: [asc_nulls_last: d.frequency_rank, asc: d.id]
    )
    |> Enum.group_by(&TonePairs.base_pinyin(&1.pinyin))
    |> Enum.reject(fn {base, _entries} -> base == "" end)
    |> Map.new()
  end

  defp sentence_candidates(sentence, variants_by_base) do
    candidates =
      (sentence.tokens || [])
      |> Enum.flat_map(fn
        %{dictionary_entry: %{} = entry} = token ->
          case token_context_pinyin(sentence, token, entry) do
            {:ok, pinyin} ->
              contextual_entry = %{entry | pinyin: pinyin}
              base = TonePairs.base_pinyin(contextual_entry.pinyin)

              variants =
                variants_by_base
                |> Map.get(base, [])
                |> Enum.filter(&pair_with?(contextual_entry, &1))

              if base != "" and contextual_entry.simplified not in [nil, ""] and variants != [] do
                [%{token: token, entry: contextual_entry, variants: variants}]
              else
                []
              end

            :error ->
              []
          end

        _other ->
          []
      end)

    %{sentence: sentence, candidates: candidates}
  end

  defp token_context_pinyin(sentence, token, entry) do
    sentence_pinyin = Map.get(sentence, :pinyin)

    if is_binary(sentence_pinyin) and String.trim(sentence_pinyin) != "" do
      text = Map.get(sentence, :zh_text) || ""
      char_start = Map.get(token, :char_start)
      char_end = Map.get(token, :char_end)

      with {:ok, syllables} <- Pinyin.syllables_from_text_and_pinyin(text, sentence_pinyin),
           mapping <- syllable_by_grapheme(text, syllables),
           true <- is_integer(char_start) and is_integer(char_end) and char_end > char_start,
           parts <- Enum.map(char_start..(char_end - 1), &Map.get(mapping, &1)),
           true <- Enum.all?(parts, &is_binary/1) do
        {:ok, Enum.join(parts, " ")}
      else
        _ -> :error
      end
    else
      {:ok, entry.pinyin}
    end
  end

  defp syllable_by_grapheme(text, syllables) do
    hanzi_indices =
      text
      |> String.graphemes()
      |> Enum.with_index()
      |> Enum.filter(fn {grapheme, _index} -> Regex.match?(~r/^\p{Han}$/u, grapheme) end)
      |> Enum.map(&elem(&1, 1))

    Enum.zip(hanzi_indices, syllables)
    |> Map.new(fn {index, syllable} -> {index, syllable.citation_pinyin} end)
  end

  defp pair_with?(left, right) do
    left.id != right.id and
      left.simplified != right.simplified and
      TonePairs.tone_signature(left.pinyin) != TonePairs.tone_signature(right.pinyin) and
      TonePairs.base_pinyin(left.pinyin) != "" and
      TonePairs.base_pinyin(left.pinyin) == TonePairs.base_pinyin(right.pinyin)
  end

  defp build_round(sentence, candidates, rng) do
    {blank_count, rng} =
      if length(candidates) >= 2 do
        {pick, rng} = :rand.uniform_s(2, rng)
        {if(pick == 1, do: 1, else: 2), rng}
      else
        {1, rng}
      end

    {candidates, rng} = seeded_shuffle(candidates, rng)

    selected =
      candidates
      |> Enum.take(blank_count)
      |> Enum.sort_by(& &1.token.position)

    {blanks, rng} =
      Enum.map_reduce(Enum.with_index(selected), rng, fn {candidate, index}, rng ->
        {variants, rng} = seeded_shuffle(candidate.variants, rng)
        variant = hd(variants)
        {options, rng} = seeded_shuffle([candidate.entry, variant], rng)

        blank = %{
          index: index,
          token_position: candidate.token.position,
          char_start: candidate.token.char_start,
          char_end: candidate.token.char_end,
          entry: candidate.entry,
          options: options
        }

        {blank, rng}
      end)

    question_key =
      "#{sentence.id}-" <>
        Enum.map_join(blanks, "-", &"#{&1.token_position}:#{&1.entry.id}")

    {%{question_key: question_key, sentence: sentence, blanks: blanks}, rng}
  end

  defp normalize_limit(limit) when is_integer(limit) and limit >= 0, do: limit
  defp normalize_limit(_limit), do: @default_limit

  defp normalize_hsk_level(level) when is_integer(level) and level in 1..9, do: level
  defp normalize_hsk_level(_level), do: nil

  defp normalize_seed(seed) when is_integer(seed) and seed >= 0 do
    rem(seed, 1_000_000_000)
  end

  defp normalize_seed(seed) when is_binary(seed) do
    case Integer.parse(String.trim(seed)) do
      {parsed, ""} when parsed >= 0 -> rem(parsed, 1_000_000_000)
      _ -> random_seed()
    end
  end

  defp normalize_seed(_seed), do: random_seed()

  defp random_seed, do: :rand.uniform(999_999_999)

  defp seed_rng(seed) do
    :rand.seed_s(:exsss, {seed, seed + 1, seed + 2})
  end

  defp seeded_shuffle(list, rng) do
    tuple = List.to_tuple(list)
    {tuple, rng} = shuffle_tuple(tuple, tuple_size(tuple) - 1, rng)
    {Tuple.to_list(tuple), rng}
  end

  defp shuffle_tuple(tuple, index, rng) when index <= 0, do: {tuple, rng}

  defp shuffle_tuple(tuple, index, rng) do
    {pick, rng} = :rand.uniform_s(index + 1, rng)
    tuple = swap(tuple, index, pick - 1)
    shuffle_tuple(tuple, index - 1, rng)
  end

  defp swap(tuple, index, index), do: tuple

  defp swap(tuple, index, other_index) do
    tuple
    |> put_elem(index, elem(tuple, other_index))
    |> put_elem(other_index, elem(tuple, index))
  end
end
