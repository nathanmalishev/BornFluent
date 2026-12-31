defmodule LanguageApp.Content.Coverage do
  @moduledoc """
  HSK vocabulary coverage analysis and missing-word batching for the seed
  story corpus.

  The coverage report is computed from the HSK dictionary pool and a list of
  manifest-shaped stories (`priv/repo/seed_data/stories.json`). A word is
  considered covered when it appears as a token in at least one seed story.

  Two coverage views are reported per HSK level:

    * **anywhere** - the word appears in any seed story, regardless of the
      story's HSK level;
    * **at or below level** - the word appears in a story whose level is at or
      below the word's own HSK level (what a learner at that level can actually
      read).

  `missing_words/4` and `plan_batches/5` are used by coverage-targeted seed
  generation: they pick missing words and split them into disjoint batches,
  one batch per new story, so each new story is asked to include a specific
  set of previously missing words. Words are scheduled by ease first
  (multi-character content words before function/single-character words) and
  then by frequency rank; within an ease tier, globally missing words are
  preferred over words that only need at-level coverage.

  Entries are deduplicated by Simplified form (matching the tokenizer index
  rule: lowest HSK level, then lowest frequency rank, then pinyin) so that
  coverage and batching use one canonical entry per word form.
  """

  alias LanguageApp.Content.HskImport

  @scope_anywhere :anywhere
  @scope_by_level :by_level
  @default_missing_rank 1_000_000_000

  # Words that conflict with the story safety rules (politics, violence,
  # self-harm, weapons, drugs, gambling, sexual content) or that models tend
  # to avoid, so requiring them wastes retries. They remain in the coverage
  # report and can still appear naturally; batching just skips them.
  @excluded_words ~w(政治 政府 共产党 战争 军事 军队 士兵 战士 兵 武器 枪 刀
                     死亡 自杀 杀 杀人 毒品 吸毒 色情 赌博 宗教 罪犯 犯罪 监狱
                     性 性别)

  @type entry :: %{
          simplified: String.t(),
          pinyin: String.t(),
          hsk_level: integer() | nil,
          frequency_rank: integer() | nil,
          definitions: list() | term(),
          pos: String.t() | nil
        }

  @doc """
  Loads the canonical HSK dictionary entries from `priv/data/hsk_words.json`
  (via `HskImport.prepare/1`) without touching the database.

  Returns normalized, deduplicated entries sorted by HSK level and frequency.
  """
  @spec load_dictionary_entries(String.t()) :: [entry()]
  def load_dictionary_entries(path \\ HskImport.default_path()) do
    case HskImport.prepare(path) do
      {:ok, rows, _total, _duplicate_keys, _extra_rows} ->
        normalize_entries(rows)

      {:error, reason} ->
        raise "could not load HSK dictionary #{path}: #{inspect(reason)}"
    end
  end

  @doc """
  Computes per-level HSK coverage for `stories` against `entries`.

  Options:

    * `:levels` - levels to include in the report (default: every HSK level
      present in `entries`)
  """
  @spec analyze([map()], [map()], keyword()) :: map()
  def analyze(stories, entries, opts \\ []) when is_list(stories) and is_list(entries) do
    entries = normalize_entries(entries)
    usage = usage_by_word(stories)
    levels = Keyword.get(opts, :levels) || dictionary_levels(entries)

    per_level =
      Map.new(levels, fn level ->
        level_entries = Enum.filter(entries, &(&1.hsk_level == level))

        missing_anywhere =
          Enum.reject(level_entries, &Map.has_key?(usage, &1.simplified))

        missing_by_level =
          Enum.reject(level_entries, fn entry ->
            used_levels = Map.get(usage, entry.simplified, MapSet.new())
            Enum.any?(used_levels, &(&1 <= level))
          end)

        covered_anywhere = length(level_entries) - length(missing_anywhere)
        covered_by_level = length(level_entries) - length(missing_by_level)

        {level,
         %{
           level: level,
           stories: count_stories_at_level(stories, level),
           total: length(level_entries),
           covered: covered_anywhere,
           missing: length(missing_anywhere),
           coverage_percent: percent(covered_anywhere, length(level_entries)),
           covered_by_level: covered_by_level,
           missing_by_level: length(missing_by_level),
           coverage_by_level_percent: percent(covered_by_level, length(level_entries)),
           missing_words: sort_entries(missing_anywhere),
           missing_by_level_words: sort_entries(missing_by_level)
         }}
      end)

    totals = %{
      total: sum_levels(per_level, :total),
      covered: sum_levels(per_level, :covered),
      missing: sum_levels(per_level, :missing),
      coverage_percent: percent(sum_levels(per_level, :covered), sum_levels(per_level, :total)),
      covered_by_level: sum_levels(per_level, :covered_by_level),
      missing_by_level: sum_levels(per_level, :missing_by_level),
      coverage_by_level_percent:
        percent(sum_levels(per_level, :covered_by_level), sum_levels(per_level, :total))
    }

    %{
      stories: length(stories),
      used_words: map_size(usage),
      totals: totals,
      levels: per_level
    }
  end

  @doc """
  Words at `level` that are not yet covered by `stories`.

  Options:

    * `:scope` - `:anywhere` (default; missing from every story) or
      `:by_level` (missing from stories at or below `level`)
  """
  @spec missing_words([map()], integer(), [map()], keyword()) :: [entry()]
  def missing_words(stories, level, entries, opts \\ [])
      when is_integer(level) and is_list(stories) and is_list(entries) do
    scope = Keyword.get(opts, :scope, @scope_anywhere)
    usage = usage_by_word(stories)

    entries
    |> normalize_entries()
    |> Enum.filter(&(&1.hsk_level == level))
    |> Enum.reject(&covered?(&1.simplified, usage, level, scope))
    |> sort_entries()
  end

  @doc """
  Splits the missing words for `level` into disjoint batches of `batch_size`
  entries, most frequent first.

  The missing pool combines globally missing words (`:anywhere`) with words
  that are only missing at or below their own level (`:by_level`), so new
  level-L stories also improve learner-level coverage for words that only
  appear in higher-level stories. Story-friendly words are scheduled first:
  multi-character content words (POS containing N/V/Adj) before function
  words, and multi-character words before single-character words; within the
  same ease tier, globally missing words come before by-level-only words, and
  then lowest `frequency_rank` wins.
  Single-character bound morphemes such as 女/日/分 are usually absorbed into
  longer words by the longest-match tokenizer, so requiring them as standalone
  tokens produces awkward stories and frequent validation retries. Single
  character and function words are still included once the easier pool for
  the level is exhausted.

  Safety-sensitive words (politics, violence, weapons, drugs, gambling, sexual
  content) and their kin are skipped by default (override with `:exclude_words`).

  Returns a list of batches (each a list of normalized entry maps). Fewer than
  `max_batches` batches are returned when the missing pool is exhausted.
  """
  @spec plan_batches([map()], integer(), [map()], pos_integer(), keyword()) :: [[entry()]]
  def plan_batches(stories, level, entries, batch_size, opts \\ [])
      when is_integer(level) and is_list(stories) and is_list(entries) and
             is_integer(batch_size) and batch_size > 0 do
    max_batches = Keyword.get(opts, :max_batches)
    excluded = MapSet.new(Keyword.get(opts, :exclude_words, @excluded_words))
    usage = usage_by_word(stories)

    normalized =
      entries
      |> normalize_entries()
      |> Enum.filter(&(&1.hsk_level == level and not MapSet.member?(excluded, &1.simplified)))

    anywhere =
      Enum.reject(normalized, &covered?(&1.simplified, usage, level, @scope_anywhere))

    by_level =
      Enum.reject(normalized, &covered?(&1.simplified, usage, level, @scope_by_level))

    anywhere_set = MapSet.new(anywhere, & &1.simplified)

    pool =
      (anywhere ++ Enum.reject(by_level, &MapSet.member?(anywhere_set, &1.simplified)))
      |> sort_for_batching(anywhere_set)

    batches = Enum.chunk_every(pool, batch_size)

    case max_batches do
      nil ->
        batches

      limit when is_integer(limit) and limit >= 0 ->
        Enum.take(batches, limit)

      other ->
        raise ArgumentError,
              ":max_batches must be a non-negative integer or nil, got: #{inspect(other)}"
    end
  end

  @doc "Returns the words used in `stories` mapped to their set of story levels."
  @spec usage_by_word([map()]) :: %{String.t() => MapSet.t(integer())}
  def usage_by_word(stories) when is_list(stories) do
    Enum.reduce(stories, %{}, fn story, acc ->
      case story_level(story) do
        level when is_integer(level) ->
          Enum.reduce(story_words(story), acc, fn word, inner ->
            Map.update(inner, word, MapSet.new([level]), &MapSet.put(&1, level))
          end)

        _ ->
          acc
      end
    end)
  end

  @doc "Normalizes entries (structs or maps) and deduplicates by Simplified form."
  @spec normalize_entries([map()]) :: [entry()]
  def normalize_entries(entries) when is_list(entries) do
    entries
    |> Enum.map(&normalize_entry/1)
    |> Enum.reject(&(&1.simplified in [nil, ""]))
    |> Enum.group_by(& &1.simplified)
    |> Enum.map(fn {_simplified, group} ->
      Enum.min_by(group, fn entry ->
        {
          entry.hsk_level || 99,
          entry.frequency_rank || @default_missing_rank,
          entry.pinyin || ""
        }
      end)
    end)
    |> sort_entries()
  end

  @doc "Sorts entries by frequency rank (nulls last), then Simplified form."
  @spec sort_entries([entry()]) :: [entry()]
  def sort_entries(entries) when is_list(entries) do
    Enum.sort_by(entries, fn entry ->
      {entry.frequency_rank || @default_missing_rank, entry.simplified}
    end)
  end

  ## Internal

  defp normalize_entry(entry) when is_map(entry) do
    %{
      simplified: get(entry, :simplified),
      pinyin: get(entry, :pinyin) || "",
      hsk_level: get(entry, :hsk_level),
      frequency_rank: get(entry, :frequency_rank),
      definitions: get(entry, :definitions) || [],
      pos: get(entry, :pos)
    }
  end

  defp get(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} ->
        value

      :error ->
        Map.get(map, Atom.to_string(key))
    end
  end

  defp dictionary_levels(entries) do
    entries
    |> Enum.map(& &1.hsk_level)
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp covered?(simplified, usage, level, scope) do
    case Map.get(usage, simplified) do
      nil -> false
      levels -> if scope == @scope_by_level, do: Enum.any?(levels, &(&1 <= level)), else: true
    end
  end

  defp story_level(story) do
    value = get(story, :hsk_level)
    if is_integer(value), do: value, else: nil
  end

  defp story_words(story) do
    (get(story, :chapters) || [])
    |> Enum.flat_map(fn chapter -> get(chapter, :sentences) || [] end)
    |> Enum.flat_map(fn sentence -> get(sentence, :tokens) || [] end)
    |> Enum.map(fn token ->
      get(token, :dictionary_simplified) || get(token, :surface)
    end)
    |> Enum.filter(&(is_binary(&1) and &1 != ""))
    |> Enum.uniq()
  end

  defp sort_for_batching(entries, anywhere_set) do
    Enum.sort_by(entries, fn entry ->
      {if(String.length(entry.simplified) >= 2, do: 0, else: 1),
       if(story_friendly?(entry), do: 0, else: 1),
       if(MapSet.member?(anywhere_set, entry.simplified), do: 0, else: 1),
       entry.frequency_rank || @default_missing_rank, entry.simplified}
    end)
  end

  defp story_friendly?(entry) do
    pos = entry.pos || ""
    String.contains?(pos, ["N", "V", "Adj"])
  end

  defp count_stories_at_level(stories, level) do
    Enum.count(stories, fn story -> story_level(story) == level end)
  end

  defp sum_levels(per_level, key) do
    Enum.reduce(per_level, 0, fn {_level, stats}, acc -> acc + Map.get(stats, key, 0) end)
  end

  defp percent(_covered, 0), do: 0.0
  defp percent(covered, total), do: Float.round(covered * 100 / total, 1)
end
