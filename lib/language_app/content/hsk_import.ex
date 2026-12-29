defmodule LanguageApp.Content.HskImport do
  @moduledoc """
  Idempotent importer for the HSK 3.0 vocabulary dataset
  (`priv/data/hsk_words.json`).

  Maps each record to `dictionary_entries`:

      %{
        simplified: "...",
        traditional: "...",
        pinyin: "...",
        definitions: [...],   # list of CC-CEDICT gloss strings
        hsk_level: 1..9,      # discrete level, never nil/banded
        pos: "...",
        frequency_rank: int | nil
      }

  ## Duplicate handling

  The source has 11,092 records but only 11,008 unique
  `(simplified, pinyin)` pairs: 82 keys appear 2+ times (mostly the same word
  listed at multiple HSK levels). The schema has a unique index on
  `(simplified, pinyin)`, so duplicates are merged deterministically before
  upsert:

    * `hsk_level` = minimum level among duplicates (so a word is gradeable at
      its earliest HSK level);
    * `frequency_rank` = minimum non-null rank;
    * `traditional`, `pos` = first non-empty value in deterministic order
      (lowest level, lowest frequency rank, lowest source_id);
    * `definitions` = union in that same order, deduplicated preserving order.

  Data is upserted in batches with `on_conflict: {:replace, ...}` on
  `(simplified, pinyin)`, so re-running the import is idempotent and also
  updates changed fields. `verify/2` checks that every expected key exists in
  the database and that the per-level counts match.

  Attribution/license: see `priv/data/ATTRIBUTION.md` (HSK 3.0 terms:
  ivankra/hsk30 MIT; English definitions: CC-CEDICT CC BY-SA 4.0; frequency
  ranks: drkameleon/complete-hsk-vocabulary MIT).
  """

  import Ecto.Query

  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.DictionaryEntry

  @default_path "priv/data/hsk_words.json"
  @attribution_path "priv/data/ATTRIBUTION.md"
  @batch_size 100
  @attribution_summary "HSK 3.0 terms: ivankra/hsk30 (MIT); English definitions: CC-CEDICT (CC BY-SA 4.0); frequency ranks: drkameleon/complete-hsk-vocabulary (MIT). Full notices: priv/data/ATTRIBUTION.md"

  @type report :: %{
          source_records: non_neg_integer(),
          unique_entries: non_neg_integer(),
          merged_duplicate_keys: non_neg_integer(),
          merged_extra_rows: non_neg_integer(),
          count_by_level: %{integer() => non_neg_integer()},
          db_matched: non_neg_integer(),
          upserted: non_neg_integer(),
          source_path: String.t(),
          attribution: String.t()
        }

  @doc "Default path to `hsk_words.json` relative to the project root."
  def default_path, do: @default_path

  @doc "Path to the attribution/license notice."
  def attribution_path, do: @attribution_path

  @doc "One-line attribution summary."
  def attribution_summary, do: @attribution_summary

  @doc "Raises on failure; returns the import report."
  @spec import_file!(String.t(), keyword()) :: report()
  def import_file!(path \\ @default_path, opts \\ []) do
    case import_file(path, opts) do
      {:ok, report} -> report
      {:error, reason} -> raise "HSK import failed: #{inspect(reason)}"
    end
  end

  @doc """
  Imports the HSK dataset from `path` (default `priv/data/hsk_words.json`).

  Options: `:verify` (default true) checks DB counts after upsert; `:batch_size`
  defaults to 100.
  """
  @spec import_file(String.t(), keyword()) :: {:ok, report()} | {:error, term()}
  def import_file(path \\ @default_path, opts \\ []) do
    with {:ok, raw} <- read_json(path),
         {:ok, rows, source_records, duplicate_keys, extra_rows} <- merge_records(raw) do
      batch_size = Keyword.get(opts, :batch_size, @batch_size)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      upsert_rows =
        Enum.map(rows, fn row ->
          row
          |> Map.put(:inserted_at, now)
          |> Map.put(:updated_at, now)
        end)

      with :ok <- upsert_batches(upsert_rows, batch_size) do
        report_base = %{
          source_records: source_records,
          unique_entries: length(rows),
          merged_duplicate_keys: duplicate_keys,
          merged_extra_rows: extra_rows,
          count_by_level: count_levels(rows),
          upserted: length(rows),
          source_path: to_string(path),
          attribution: @attribution_summary
        }

        if Keyword.get(opts, :verify, true) do
          case verify(rows) do
            {:ok, db_matched} ->
              {:ok, Map.put(report_base, :db_matched, db_matched)}

            {:error, reason} ->
              {:error, reason}
          end
        else
          {:ok, Map.put(report_base, :db_matched, 0)}
        end
      end
    end
  end

  @doc """
  Verifies that every expected `(simplified, pinyin)` key exists in the
  database and that per-level counts match. Returns `{:ok, matched_count}` or
  `{:error, details}`.
  """
  @spec verify([map()]) :: {:ok, non_neg_integer()} | {:error, term()}
  def verify(rows) when is_list(rows) do
    expected_keys = MapSet.new(rows, &{&1.simplified, &1.pinyin})
    expected_levels = count_levels(rows)

    db_pairs =
      Repo.all(
        from d in DictionaryEntry,
          where: d.language_code == "zh",
          select: {d.simplified, d.pinyin, d.hsk_level}
      )

    db_map =
      Map.new(db_pairs, fn {simplified, pinyin, level} -> {{simplified, pinyin}, level} end)

    missing =
      expected_keys
      |> Enum.reject(&Map.has_key?(db_map, &1))

    db_levels =
      db_pairs
      |> Enum.filter(fn {simplified, pinyin, _} ->
        MapSet.member?(expected_keys, {simplified, pinyin})
      end)
      |> Enum.reduce(%{}, fn {_s, _p, level}, acc ->
        Map.update(acc, level, 1, &(&1 + 1))
      end)

    cond do
      missing != [] ->
        {:error, {:missing_entries, length(missing), Enum.take(missing, 5)}}

      db_levels != expected_levels ->
        {:error, {:level_count_mismatch, expected: expected_levels, actual: db_levels}}

      true ->
        {:ok, MapSet.size(expected_keys)}
    end
  end

  @doc "Pure helper: loads JSON, validates records, merges duplicate keys."
  @spec prepare(String.t()) ::
          {:ok, [map()], non_neg_integer(), non_neg_integer(), non_neg_integer()}
          | {:error, term()}
  def prepare(path \\ @default_path) do
    with {:ok, raw} <- read_json(path),
         {:ok, rows, total, dup_keys, extra} <- merge_records(raw) do
      {:ok, rows, total, dup_keys, extra}
    end
  end

  @doc "Counts merged rows by HSK level."
  def count_levels(rows) do
    Enum.reduce(rows, %{}, fn row, acc ->
      Map.update(acc, row.hsk_level, 1, &(&1 + 1))
    end)
  end

  ## Internal

  defp read_json(path) do
    case File.read(path) do
      {:ok, binary} ->
        case Jason.decode(binary) do
          {:ok, list} when is_list(list) -> {:ok, list}
          {:ok, _other} -> {:error, :invalid_json_root}
          {:error, reason} -> {:error, {:invalid_json, reason}}
        end

      {:error, reason} ->
        {:error, {:file_read_failed, path, reason}}
    end
  end

  defp merge_records(records) do
    parsed = Enum.map(records, &normalize_record/1)

    case Enum.find(parsed, &match?({:error, _}, &1)) do
      {:error, reason} ->
        {:error, reason}

      nil ->
        rows = Enum.map(parsed, fn {:ok, row} -> row end)

        rows_by_key =
          Enum.group_by(rows, &{&1.simplified, &1.pinyin})

        merged =
          Enum.map(rows_by_key, fn {{simplified, pinyin}, group} ->
            sorted = Enum.sort_by(group, &merge_sort_key/1)
            first = hd(sorted)

            hsk_levels = group |> Enum.map(& &1.hsk_level) |> Enum.reject(&is_nil/1)
            ranks = group |> Enum.map(& &1.frequency_rank) |> Enum.reject(&is_nil/1)

            definitions =
              sorted
              |> Enum.flat_map(& &1.definitions)
              |> Enum.reduce([], fn gloss, acc ->
                if gloss in acc, do: acc, else: acc ++ [gloss]
              end)

            traditional =
              Enum.find_value(sorted, first.traditional, fn row ->
                if row.traditional not in [nil, ""], do: row.traditional
              end)

            pos =
              Enum.find_value(sorted, first.pos, fn row ->
                if row.pos not in [nil, ""], do: row.pos
              end)

            %{
              language_code: "zh",
              simplified: simplified,
              traditional: traditional,
              pinyin: pinyin,
              definitions: definitions,
              hsk_level: Enum.min(hsk_levels),
              pos: pos || "",
              frequency_rank: if(ranks == [], do: nil, else: Enum.min(ranks))
            }
          end)
          |> Enum.sort_by(&{&1.hsk_level, &1.simplified, &1.pinyin})

        duplicate_keys = Enum.count(rows_by_key, fn {_key, group} -> length(group) > 1 end)
        extra_rows = length(rows) - length(merged)
        {:ok, merged, length(rows), duplicate_keys, extra_rows}
    end
  end

  defp merge_sort_key(row) do
    {
      row.hsk_level || 99,
      row.frequency_rank || 1_000_000_000,
      row.source_id || "",
      row.simplified || ""
    }
  end

  defp normalize_record(%{} = record) do
    simplified = fetch(record, "simplified")
    pinyin = fetch(record, "pinyin")
    hsk_level = fetch(record, "hsk_level")
    definitions = fetch(record, "definitions")

    cond do
      not is_binary(simplified) or String.trim(simplified) == "" ->
        {:error, {:invalid_record, :simplified, record}}

      not is_binary(pinyin) ->
        {:error, {:invalid_record, :pinyin, record}}

      not (is_integer(hsk_level) and hsk_level in 1..9) ->
        {:error, {:invalid_record, :hsk_level, record}}

      not (is_nil(definitions) or is_list(definitions)) ->
        {:error, {:invalid_record, :definitions, record}}

      true ->
        definitions =
          definitions
          |> List.wrap()
          |> Enum.filter(&is_binary/1)
          |> Enum.map(&String.trim/1)
          |> Enum.reject(&(&1 == ""))

        frequency_rank =
          case fetch(record, "frequency_rank") do
            rank when is_integer(rank) and rank >= 1 -> rank
            _ -> nil
          end

        {:ok,
         %{
           language_code: "zh",
           simplified: String.trim(simplified),
           traditional: trim_or_nil(fetch(record, "traditional")),
           pinyin: String.trim(pinyin),
           definitions: definitions,
           hsk_level: hsk_level,
           pos: trim_or_empty(fetch(record, "pos")),
           frequency_rank: frequency_rank,
           source_id: fetch(record, "source_id")
         }}
    end
  end

  defp normalize_record(other), do: {:error, {:invalid_record, :not_a_map, other}}

  defp upsert_batches(rows, batch_size) do
    rows
    |> Enum.chunk_every(batch_size)
    |> Enum.reduce_while(:ok, fn batch, _acc ->
      try do
        Repo.insert_all(DictionaryEntry, batch,
          on_conflict:
            {:replace,
             [:traditional, :definitions, :hsk_level, :pos, :frequency_rank, :updated_at]},
          conflict_target: [:language_code, :simplified, :pinyin]
        )

        {:cont, :ok}
      rescue
        error -> {:halt, {:error, {:upsert_failed, Exception.message(error)}}}
      end
    end)
  end

  defp trim_or_nil(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp trim_or_nil(_), do: nil

  defp trim_or_empty(value) when is_binary(value), do: String.trim(value)
  defp trim_or_empty(_), do: ""

  defp fetch(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, String.to_atom(key))
    end
  end
end
