defmodule LanguageApp.Library.ListeningRounds do
  @moduledoc """
  Builds listening-game rounds from published official story sentences,
  grouped by HSK category.

  Each HSK category keeps a randomized pool of up to 200 usable sentences, and
  a session draws its rounds from a fresh shuffle of that pool. Optional
  `:focus_sentence_ids` (for example the learner's persisted listening misses)
  are placed first, then the remaining slots are filled from the seeded fresh
  pool. Rounds are selected deterministically from the session seed and focus
  ids so reloading the same session URL restores the exact same ten sentences.
  Only published, non-custom stories with non-empty Chinese and English
  sentence text are eligible.

  When `:last_seen_by_sentence_id` is supplied, sentence recency takes priority:
  unseen sentences come first (in seeded focus/shuffled order), then seen
  sentences from least recently listened to most recently listened. A sentence
  just practiced therefore drops behind unseen and older sentences instead of
  repeating immediately. Tie-breaking within the same timestamp stays
  deterministic for the seed.

  `:sentence_ids` restores an exact previously chosen session order, keeping an
  in-progress game stable even after grading updates the learner's recency
  history.

  `list_rounds/1` accepts:

    * `:hsk_level` - required integer 1..9; restricts sentences to that HSK level
    * `:seed` - non-negative integer (or numeric string) used for deterministic
      shuffling; omit for a random order
    * `:limit` - maximum number of rounds (default 10)
    * `:focus_sentence_ids` - optional ordered sentence ids (for example the
      learner's unresolved misses) placed first before seeded fresh sentences
    * `:exclude_sentence_ids` - optional sentence ids excluded from the
      non-focus fill pool (e.g. unresolved misses beyond the per-game focus cap)
    * `:last_seen_by_sentence_id` - optional `%{sentence_id => DateTime | integer}`
      map enabling unseen-first / least-recently-seen ordering
    * `:sentence_ids` - optional ordered sentence ids snapshot to restore exactly

  `available_counts/0` returns the number of usable sentences per HSK level so
  the setup screen can show counts and disable categories that cannot supply a
  full ten-question game.
  """

  import Ecto.Query

  alias LanguageApp.Library.{Chapter, Sentence, Story}
  alias LanguageApp.Repo

  @default_limit 10
  @minimum_questions 10
  @pool_limit 200

  @type round :: %{
          question_key: String.t(),
          sentence: Sentence.t()
        }

  @doc "Number of questions in one listening game."
  @spec minimum_questions() :: pos_integer()
  def minimum_questions, do: @minimum_questions

  @doc "Default maximum number of rounds returned by `list_rounds/1`."
  @spec default_limit() :: pos_integer()
  def default_limit, do: @default_limit

  @doc "Maximum number of sentences kept in each HSK category pool."
  @spec pool_limit() :: pos_integer()
  def pool_limit, do: @pool_limit

  @doc """
  Builds a deterministic (when `:seed` is given) list of listening rounds for
  the given HSK level.
  """
  @spec list_rounds(keyword()) :: [round()]
  def list_rounds(opts \\ []) do
    limit = normalize_limit(Keyword.get(opts, :limit, @default_limit)) |> min(@pool_limit)
    hsk_level = normalize_hsk_level(Keyword.get(opts, :hsk_level))
    seed = normalize_seed(Keyword.get(opts, :seed))
    focus_ids = normalize_focus_ids(Keyword.get(opts, :focus_sentence_ids))
    exclude_ids = normalize_focus_ids(Keyword.get(opts, :exclude_sentence_ids))
    snapshot_ids = normalize_sentence_ids(Keyword.get(opts, :sentence_ids))

    if is_nil(hsk_level) or limit == 0 do
      []
    else
      sentences = fetch_sentences(hsk_level)

      selected =
        cond do
          snapshot_ids != [] ->
            select_snapshot_sentences(sentences, snapshot_ids, limit)

          Keyword.has_key?(opts, :last_seen_by_sentence_id) ->
            last_seen =
              opts
              |> Keyword.get(:last_seen_by_sentence_id)
              |> normalize_last_seen()

            recency_sentences(sentences, focus_ids, exclude_ids, last_seen, seed, limit)

          true ->
            default_sentences(sentences, focus_ids, exclude_ids, seed, limit)
        end

      selected
      |> Enum.with_index()
      |> Enum.map(fn {sentence, index} ->
        %{question_key: "#{index}-#{sentence.id}", sentence: sentence}
      end)
    end
  end

  @doc """
  Returns usable sentence counts keyed by HSK level 1..9.
  """
  @spec available_counts() :: %{(1..9) => non_neg_integer()}
  def available_counts do
    counts =
      Repo.all(
        from s in Sentence,
          join: c in Chapter,
          on: c.id == s.chapter_id,
          join: story in Story,
          on: story.id == c.story_id,
          where: story.status == "published" and story.source != "custom",
          where:
            fragment(
              "TRIM(COALESCE(?, ''), ' ' || CHAR(9) || CHAR(10) || CHAR(13)) <> ''",
              s.zh_text
            ),
          where:
            fragment(
              "TRIM(COALESCE(?, ''), ' ' || CHAR(9) || CHAR(10) || CHAR(13)) <> ''",
              s.en_text
            ),
          group_by: coalesce(s.hsk_level, story.hsk_level),
          select: {coalesce(s.hsk_level, story.hsk_level), count(s.id)}
      )
      |> Map.new()

    Map.new(1..9, fn level -> {level, Map.get(counts, level, 0)} end)
  end

  defp fetch_sentences(hsk_level) do
    from(s in Sentence,
      join: c in Chapter,
      on: c.id == s.chapter_id,
      join: story in Story,
      on: story.id == c.story_id,
      where: story.status == "published" and story.source != "custom",
      where: coalesce(s.hsk_level, story.hsk_level) == ^hsk_level,
      where: not is_nil(s.zh_text) and s.zh_text != "",
      where: not is_nil(s.en_text) and s.en_text != "",
      order_by: [asc: story.id, asc: c.position, asc: s.position, asc: s.id],
      select: s
    )
    |> Repo.all()
    |> Enum.filter(&(usable_text?(&1.zh_text) and usable_text?(&1.en_text)))
  end

  defp default_sentences(sentences, focus_ids, exclude_ids, seed, limit) do
    {focus, regular} = split_focus_sentences(sentences, focus_ids, limit)
    regular = exclude_regular(regular, exclude_ids)

    {shuffled, rng} = seeded_shuffle(regular, seed_rng(seed))

    {pool, _rng} =
      shuffled
      |> Enum.take(@pool_limit)
      |> seeded_shuffle(rng)

    remaining = max(limit - length(focus), 0)

    (focus ++ Enum.take(pool, remaining))
    |> Enum.take(limit)
  end

  defp recency_sentences(sentences, focus_ids, exclude_ids, last_seen, seed, limit) do
    {focus, regular} = split_focus_sentences(sentences, focus_ids, limit)
    regular = exclude_regular(regular, exclude_ids)

    {shuffled, rng} = seeded_shuffle(regular, seed_rng(seed))

    {pool, _rng} =
      shuffled
      |> Enum.take(@pool_limit)
      |> seeded_shuffle(rng)

    (focus ++ pool)
    |> Enum.with_index()
    |> Enum.sort_by(fn {sentence, index} ->
      case Map.get(last_seen, sentence.id) do
        nil -> {0, 0, index}
        seen_at -> {1, seen_at, index}
      end
    end)
    |> Enum.map(fn {sentence, _index} -> sentence end)
    |> Enum.take(limit)
  end

  defp select_snapshot_sentences(sentences, snapshot_ids, limit) do
    by_id = Map.new(sentences, &{&1.id, &1})

    snapshot_ids
    |> Enum.map(&Map.get(by_id, &1))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(& &1.id)
    |> Enum.take(limit)
  end

  defp normalize_last_seen(%{} = last_seen) do
    last_seen
    |> Enum.flat_map(fn
      {id, value} when is_integer(id) ->
        case normalize_seen_value(value) do
          nil -> []
          timestamp -> [{id, timestamp}]
        end

      _other ->
        []
    end)
    |> Map.new()
  end

  defp normalize_last_seen(_last_seen), do: %{}

  defp normalize_seen_value(%DateTime{} = dt), do: DateTime.to_unix(dt, :microsecond)

  defp normalize_seen_value(%NaiveDateTime{} = dt),
    do: NaiveDateTime.diff(dt, ~N[1970-01-01 00:00:00], :microsecond)

  defp normalize_seen_value(value) when is_integer(value), do: value
  defp normalize_seen_value(_value), do: nil

  defp normalize_sentence_ids(ids) when is_list(ids) do
    ids
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  defp normalize_sentence_ids(_ids), do: []

  defp split_focus_sentences(sentences, focus_ids, limit) do
    by_id = Map.new(sentences, &{&1.id, &1})

    focus =
      focus_ids
      |> Enum.map(&Map.get(by_id, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.take(limit)

    focus_set = MapSet.new(focus, & &1.id)
    regular = Enum.reject(sentences, &MapSet.member?(focus_set, &1.id))

    {focus, regular}
  end

  defp exclude_regular(regular, exclude_ids) do
    exclude_set = MapSet.new(exclude_ids)
    Enum.reject(regular, &MapSet.member?(exclude_set, &1.id))
  end

  defp normalize_focus_ids(ids) when is_list(ids) do
    ids
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  defp normalize_focus_ids(_ids), do: []

  defp usable_text?(text) when is_binary(text), do: String.trim(text) != ""
  defp usable_text?(_text), do: false

  defp normalize_limit(limit) when is_integer(limit) and limit >= 0, do: limit
  defp normalize_limit(_limit), do: @default_limit

  defp normalize_hsk_level(level) when is_integer(level) and level in 1..9, do: level

  defp normalize_hsk_level(level) when is_binary(level) do
    case Integer.parse(String.trim(level)) do
      {parsed, ""} when parsed in 1..9 -> parsed
      _ -> nil
    end
  end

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
