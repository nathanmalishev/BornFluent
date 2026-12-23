defmodule LanguageApp.Library.ListeningRounds do
  @moduledoc """
  Builds listening-game rounds from published official story sentences,
  grouped by HSK category.

  Each HSK category keeps a randomized pool of up to 200 usable sentences, and
  a session draws its rounds from a fresh shuffle of that pool. Rounds are
  selected deterministically from a session seed so reloading the same
  `(seed, hsk_level)` URL restores the exact same ten sentences. Only
  published, non-custom stories with non-empty Chinese and English sentence
  text are eligible.

  `list_rounds/1` accepts:

    * `:hsk_level` - required integer 1..9; restricts sentences to that HSK level
    * `:seed` - non-negative integer (or numeric string) used for deterministic
      shuffling; omit for a random order
    * `:limit` - maximum number of rounds (default 10)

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

    if is_nil(hsk_level) or limit == 0 do
      []
    else
      {shuffled, rng} =
        hsk_level
        |> fetch_sentences()
        |> seeded_shuffle(seed_rng(seed))

      {pool, _rng} =
        shuffled
        |> Enum.take(@pool_limit)
        |> seeded_shuffle(rng)

      pool
      |> Enum.take(limit)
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
          group_by: story.hsk_level,
          select: {story.hsk_level, count(s.id)}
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
      where: story.hsk_level == ^hsk_level,
      where: not is_nil(s.zh_text) and s.zh_text != "",
      where: not is_nil(s.en_text) and s.en_text != "",
      order_by: [asc: story.id, asc: c.position, asc: s.position, asc: s.id],
      select: s
    )
    |> Repo.all()
    |> Enum.filter(&(usable_text?(&1.zh_text) and usable_text?(&1.en_text)))
  end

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
