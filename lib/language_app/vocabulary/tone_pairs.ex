defmodule LanguageApp.Vocabulary.TonePairs do
  @moduledoc """
  Finds dictionary words that share the same segmental pronunciation but differ
  in tone, for the tone-guesser feature (`/vocab/tone-guess`).

  Pinyin comparison strips tone marks while preserving vowel quality (for
  example `lǜ` becomes `lü`, not `lu`, so it does not collide with `lù`).
  Spaces, apostrophes, hyphens and case are ignored. Two entries are only
  paired when they are different words (`simplified` differs) and their toned
  pinyin differs, so the learner always hears a meaningful tone contrast.

  `list_rounds/1` shuffles candidate groups and picks one pair per base
  pronunciation, choosing a random target side per round. Pass `:limit` to cap
  the number of rounds, `:difficulty` to restrict to a curated Easy / Medium /
  Hard / Expert word pool (`LanguageApp.Vocabulary.TonePools`), `:hsk_level` to
  restrict to a discrete HSK level, or `:entry_ids` to restrict to a specific
  set of dictionary entries (for example the signed-in user's vocabulary).
  """

  import Ecto.Query

  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, TonePools}

  @default_limit 20

  @tone_marks %{
    "ā" => "a",
    "á" => "a",
    "ǎ" => "a",
    "à" => "a",
    "ē" => "e",
    "é" => "e",
    "ě" => "e",
    "è" => "e",
    "ī" => "i",
    "í" => "i",
    "ǐ" => "i",
    "ì" => "i",
    "ō" => "o",
    "ó" => "o",
    "ǒ" => "o",
    "ò" => "o",
    "ū" => "u",
    "ú" => "u",
    "ǔ" => "u",
    "ù" => "u",
    "ǖ" => "ü",
    "ǘ" => "ü",
    "ǚ" => "ü",
    "ǜ" => "ü",
    "ü" => "ü",
    "ń" => "n",
    "ň" => "n",
    "ǹ" => "n",
    "ḿ" => "m"
  }

  @type round :: %{
          base: String.t(),
          left: DictionaryEntry.t(),
          right: DictionaryEntry.t(),
          target_side: :left | :right
        }

  @doc """
  Returns the pinyin with tone marks removed and spacing/punctuation ignored.

  Vowel quality is preserved: `ǜ`/`ü` become `ü`, which stays distinct from
  `u`. Non-binary input returns an empty string.
  """
  @spec base_pinyin(String.t() | term()) :: String.t()
  def base_pinyin(pinyin) when is_binary(pinyin) do
    pinyin
    |> normalize_pinyin()
    |> String.graphemes()
    |> Enum.map_join(fn grapheme -> Map.get(@tone_marks, grapheme, grapheme) end)
  end

  def base_pinyin(_pinyin), do: ""

  @doc """
  Returns normalized pinyin that keeps tone marks, used to check whether two
  entries actually differ by tone rather than formatting/case.
  """
  @spec tone_signature(String.t() | term()) :: String.t()
  def tone_signature(pinyin) when is_binary(pinyin) do
    normalize_pinyin(pinyin)
  end

  def tone_signature(_pinyin), do: ""

  @doc """
  Builds a shuffled list of tone-pair rounds.

  Options:

    * `:limit` - maximum number of rounds (default #{@default_limit})
    * `:difficulty` - restrict pairs to a curated pool (`:easy`, `:medium`,
      `:hard`, or `:expert`) from `LanguageApp.Vocabulary.TonePools`
    * `:hsk_level` - restrict pairs to dictionary entries at HSK level 1..9
    * `:entry_ids` - restrict pairs to the given dictionary entry ids (an empty
      list returns no rounds; `nil` means no restriction)
    * `:seed` - non-negative integer used for deterministic shuffling and target
      side selection; omit for a random session. Passing the same seed and
      dictionary data always returns the same rounds in the same order.
  """
  @spec list_rounds(keyword()) :: [round()]
  def list_rounds(opts \\ []) do
    limit = normalize_limit(Keyword.get(opts, :limit, @default_limit))
    hsk_level = normalize_hsk_level(Keyword.get(opts, :hsk_level))
    difficulty = normalize_difficulty(Keyword.get(opts, :difficulty))
    entry_ids = normalize_entry_ids(Keyword.get(opts, :entry_ids))
    seed = normalize_seed(Keyword.get(opts, :seed))

    cond do
      limit == 0 ->
        []

      entry_ids == [] ->
        []

      true ->
        rng = seed_rng(seed)

        entries =
          hsk_level
          |> fetch_entries()
          |> filter_by_difficulty(difficulty)
          |> filter_by_entry_ids(entry_ids)

        groups =
          entries
          |> Enum.group_by(&base_pinyin(&1.pinyin))
          |> Enum.reject(fn {base, group} ->
            base == "" or length(group) < 2
          end)
          |> Enum.sort_by(fn {base, group} -> {base, Enum.map(group, & &1.id)} end)

        {groups, rng} = seeded_shuffle(groups, rng)

        {rounds, _rng} =
          Enum.reduce_while(groups, {[], rng}, fn {base, group}, {acc, rng} ->
            if length(acc) >= limit do
              {:halt, {acc, rng}}
            else
              {group, rng} = seeded_shuffle(group, rng)

              case find_pair(group) do
                nil ->
                  {:cont, {acc, rng}}

                {left, right} ->
                  {target_side, rng} = random_side(rng)

                  round = %{
                    base: base,
                    left: left,
                    right: right,
                    target_side: target_side
                  }

                  {:cont, {[round | acc], rng}}
              end
            end
          end)

        Enum.reverse(rounds)
    end
  end

  defp fetch_entries(nil) do
    Repo.all(
      from d in DictionaryEntry,
        where: not is_nil(d.pinyin),
        order_by: [asc_nulls_last: d.frequency_rank, asc: d.id]
    )
  end

  defp fetch_entries(hsk_level) do
    Repo.all(
      from d in DictionaryEntry,
        where: not is_nil(d.pinyin) and d.hsk_level == ^hsk_level,
        order_by: [asc_nulls_last: d.frequency_rank, asc: d.id]
    )
  end

  defp filter_by_difficulty(entries, nil), do: entries

  defp filter_by_difficulty(entries, difficulty) do
    TonePools.filter_entries(entries, difficulty)
  end

  defp filter_by_entry_ids(entries, nil), do: entries

  defp filter_by_entry_ids(entries, entry_ids) do
    allowed = MapSet.new(entry_ids)
    Enum.filter(entries, &MapSet.member?(allowed, &1.id))
  end

  defp find_pair([first | rest]) do
    case Enum.find(rest, &pair_with?(first, &1)) do
      nil -> find_pair(rest)
      second -> {first, second}
    end
  end

  defp find_pair(_entries), do: nil

  defp pair_with?(left, right) do
    left.simplified != right.simplified and
      tone_signature(left.pinyin) != tone_signature(right.pinyin) and
      base_pinyin(left.pinyin) != "" and
      base_pinyin(left.pinyin) == base_pinyin(right.pinyin)
  end

  defp normalize_pinyin(pinyin) do
    pinyin
    |> String.normalize(:nfc)
    |> String.trim()
    |> String.downcase()
    |> String.replace(~r/[\s'’\-·]/u, "")
  end

  defp normalize_limit(limit) when is_integer(limit) and limit > 0, do: limit
  defp normalize_limit(_limit), do: @default_limit

  defp normalize_hsk_level(level) when is_integer(level) and level in 1..9, do: level
  defp normalize_hsk_level(_level), do: nil

  defp normalize_difficulty(difficulty), do: TonePools.normalize_level(difficulty)

  defp normalize_entry_ids(nil), do: nil

  defp normalize_entry_ids(entry_ids) when is_list(entry_ids) do
    entry_ids
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  defp normalize_entry_ids(_entry_ids), do: nil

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

  defp random_side(rng) do
    {pick, rng} = :rand.uniform_s(2, rng)
    {if(pick == 1, do: :left, else: :right), rng}
  end
end
