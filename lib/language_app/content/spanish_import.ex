defmodule LanguageApp.Content.SpanishImport do
  @moduledoc """
  Idempotent importer for the curated Spanish CEFR starter vocabulary dataset
  (`priv/data/es/words.json`).

  Maps each record to `dictionary_entries` with `language_code: "es"`:

      %{
        simplified: "...",        # Spanish headword
        traditional: nil,         # optional alternate form
        pinyin: "...",            # Spanish reading/orthography with accents
        definitions: [...],       # 1-3 English glosses
        hsk_level: 1..6,          # CEFR: 1=A1, 2=A2, 3=B1, 4=B2, 5=C1, 6=C2
        pos: "...",
        frequency_rank: integer,
        forms: [...]              # surface strings or %{surface, reading} maps
      }

  Every entry's `forms` (falling back to the headword when `forms` is absent
  or empty) is normalized with `LanguageApp.Content.Tokenizer.Spanish` and
  upserted into `dictionary_forms` with unique key
  `(language_code, normalized, dictionary_entry_id)`. Form readings are stored
  as provided or fall back to the surface spelling. Duplicate normalized forms
  within an entry are collapsed before writing, so re-running the import never
  rolls back on unique constraints and updates existing rows in place.

  Duplicate `(simplified, pinyin)` source records, if any, are merged
  deterministically: minimum `hsk_level`, minimum non-null `frequency_rank`,
  ordered union of definitions, first non-empty `traditional`/`pos`, and the
  union of forms deduplicated by normalized surface.

  Attribution/license: see `priv/data/es/ATTRIBUTION.md`.
  """

  import Ecto.Query

  alias LanguageApp.Content.Tokenizer.Spanish, as: SpanishTokenizer
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.{DictionaryEntry, DictionaryForm}

  @default_path "priv/data/es/words.json"
  @attribution_path "priv/data/es/ATTRIBUTION.md"
  @language_code "es"
  @batch_size 100

  @attribution_summary "Spanish starter vocabulary: original curated development fixture. Production data should derive from CC BY-SA sources (Wiktionary/Spanish Wiktionary) and permissive frequency lists (Leipzig CC BY 4.0, CREA/Corpus del Español). Full notices: priv/data/es/ATTRIBUTION.md"

  @type report :: %{
          source_records: non_neg_integer(),
          unique_entries: non_neg_integer(),
          count_by_level: %{integer() => non_neg_integer()},
          upserted: non_neg_integer(),
          forms_upserted: non_neg_integer(),
          db_matched: non_neg_integer(),
          source_path: String.t(),
          attribution: String.t()
        }

  @doc "Default path to `words.json` relative to the project root."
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
      {:error, reason} -> raise "Spanish import failed: #{inspect(reason)}"
    end
  end

  @doc """
  Imports the Spanish dataset from `path` (default `priv/data/es/words.json`).

  Options: `:verify` (default true) checks DB keys/levels after upsert;
  `:batch_size` defaults to 100.
  """
  @spec import_file(String.t(), keyword()) :: {:ok, report()} | {:error, term()}
  def import_file(path \\ @default_path, opts \\ []) do
    with {:ok, raw} <- read_json(path),
         {:ok, rows, source_records, _duplicate_keys, _extra_rows} <- merge_records(raw) do
      batch_size = Keyword.get(opts, :batch_size, @batch_size)
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      entry_rows =
        Enum.map(rows, fn row ->
          %{
            language_code: @language_code,
            simplified: row.simplified,
            traditional: row.traditional,
            pinyin: row.pinyin,
            definitions: row.definitions,
            hsk_level: row.hsk_level,
            pos: row.pos,
            frequency_rank: row.frequency_rank,
            inserted_at: now,
            updated_at: now
          }
        end)

      with :ok <- upsert_entries(entry_rows, batch_size),
           {:ok, entry_ids} <- fetch_entry_ids(),
           {:ok, form_rows} <- build_form_rows(rows, entry_ids, now),
           :ok <- upsert_forms(form_rows, batch_size) do
        report_base = %{
          source_records: source_records,
          unique_entries: length(rows),
          count_by_level: count_levels(rows),
          upserted: length(entry_rows),
          forms_upserted: length(form_rows),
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
  Verifies that every expected `(language_code, simplified, pinyin)` key
  exists in the database and that per-level counts match. Accepts a list of
  prepared rows or a JSON path (defaults to the bundled dataset). Returns
  `{:ok, matched_count}` or `{:error, details}`.
  """
  @spec verify([map()] | String.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  def verify(path_or_rows \\ @default_path)

  def verify(path) when is_binary(path) do
    with {:ok, rows, _total, _dup_keys, _extra_rows} <- prepare(path) do
      verify(rows)
    end
  end

  def verify(rows) when is_list(rows) do
    languages =
      rows
      |> Enum.map(&Map.get(&1, :language_code, @language_code))
      |> Enum.uniq()
      |> case do
        [] -> [@language_code]
        list -> list
      end

    expected_keys =
      MapSet.new(rows, fn row ->
        {Map.get(row, :language_code, @language_code), row.simplified, row.pinyin}
      end)

    expected_levels = count_levels(rows)

    db_rows =
      Repo.all(
        from d in DictionaryEntry,
          where: d.language_code in ^languages,
          select: {d.language_code, d.simplified, d.pinyin, d.hsk_level}
      )

    db_map =
      Map.new(db_rows, fn {language_code, simplified, pinyin, level} ->
        {{language_code, simplified, pinyin}, level}
      end)

    missing =
      expected_keys
      |> Enum.reject(&Map.has_key?(db_map, &1))
      |> Enum.sort()

    db_levels =
      db_rows
      |> Enum.filter(fn {language_code, simplified, pinyin, _level} ->
        MapSet.member?(expected_keys, {language_code, simplified, pinyin})
      end)
      |> Enum.reduce(%{}, fn {_lang, _simplified, _pinyin, level}, acc ->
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

  @doc "Counts merged rows by level (CEFR 1=A1..6=C2)."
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
        rows_by_key = Enum.group_by(rows, &{&1.simplified, &1.pinyin})

        merged =
          Enum.map(rows_by_key, fn {{simplified, pinyin}, group} ->
            sorted = Enum.sort_by(group, &merge_sort_key/1)
            first = hd(sorted)

            levels = group |> Enum.map(& &1.hsk_level) |> Enum.reject(&is_nil/1)
            ranks = group |> Enum.map(& &1.frequency_rank) |> Enum.reject(&is_nil/1)

            definitions = union_preserving_order(Enum.flat_map(sorted, & &1.definitions))
            forms = dedupe_forms(Enum.flat_map(sorted, & &1.forms))

            traditional =
              Enum.find_value(sorted, first.traditional, fn row ->
                if row.traditional not in [nil, ""], do: row.traditional
              end)

            pos =
              Enum.find_value(sorted, first.pos, fn row ->
                if row.pos not in [nil, ""], do: row.pos
              end)

            %{
              language_code: @language_code,
              simplified: simplified,
              traditional: traditional,
              pinyin: pinyin,
              definitions: definitions,
              hsk_level: Enum.min(levels),
              pos: pos || "",
              frequency_rank: if(ranks == [], do: nil, else: Enum.min(ranks)),
              forms: forms
            }
          end)
          |> Enum.sort_by(
            &{&1.hsk_level, &1.frequency_rank || 1_000_000_000, &1.simplified, &1.pinyin}
          )

        duplicate_keys = Enum.count(rows_by_key, fn {_key, group} -> length(group) > 1 end)
        extra_rows = length(rows) - length(merged)
        {:ok, merged, length(rows), duplicate_keys, extra_rows}
    end
  end

  defp merge_sort_key(row) do
    {
      row.hsk_level || 99,
      row.frequency_rank || 1_000_000_000,
      row.simplified || "",
      row.pinyin || ""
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

      not is_binary(pinyin) or String.trim(pinyin) == "" ->
        {:error, {:invalid_record, :pinyin, record}}

      not (is_integer(hsk_level) and hsk_level in 1..6) ->
        {:error, {:invalid_record, :hsk_level, record}}

      not (is_nil(definitions) or is_list(definitions)) ->
        {:error, {:invalid_record, :definitions, record}}

      true ->
        simplified = String.trim(simplified)

        with {:ok, forms} <- normalize_forms(fetch(record, "forms"), simplified) do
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
             language_code: @language_code,
             simplified: simplified,
             traditional: trim_or_nil(fetch(record, "traditional")),
             pinyin: String.trim(pinyin),
             definitions: definitions,
             hsk_level: hsk_level,
             pos: trim_or_empty(fetch(record, "pos")),
             frequency_rank: frequency_rank,
             forms: forms
           }}
        end
    end
  end

  defp normalize_record(other), do: {:error, {:invalid_record, :not_a_map, other}}

  defp normalize_forms(nil, simplified), do: headword_form(simplified)
  defp normalize_forms([], simplified), do: headword_form(simplified)

  defp normalize_forms(forms, _simplified) when is_list(forms) do
    parsed =
      Enum.reduce_while(forms, {:ok, []}, fn form, {:ok, acc} ->
        case normalize_form_entry(form) do
          {:ok, parsed_form} -> {:cont, {:ok, [parsed_form | acc]}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)

    case parsed do
      {:ok, parsed_forms} ->
        {:ok, parsed_forms |> Enum.reverse() |> dedupe_forms()}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp normalize_forms(_other, _simplified), do: {:error, :invalid_forms}

  defp normalize_form_entry(surface) when is_binary(surface) do
    trimmed = String.trim(surface)

    if trimmed == "" do
      {:error, {:invalid_form, surface}}
    else
      {:ok, %{surface: trimmed, reading: nil}}
    end
  end

  defp normalize_form_entry(%{} = form) do
    surface = fetch(form, "surface")
    reading = fetch(form, "reading")

    cond do
      not is_binary(surface) or String.trim(surface) == "" ->
        {:error, {:invalid_form, form}}

      not (is_nil(reading) or is_binary(reading)) ->
        {:error, {:invalid_form, form}}

      true ->
        reading =
          if is_binary(reading) do
            case String.trim(reading) do
              "" -> nil
              value -> value
            end
          end

        {:ok, %{surface: String.trim(surface), reading: reading}}
    end
  end

  defp normalize_form_entry(other), do: {:error, {:invalid_form, other}}

  defp headword_form(simplified), do: {:ok, [%{surface: simplified, reading: nil}]}

  defp dedupe_forms(forms) do
    forms
    |> Enum.map(fn form ->
      Map.put(form, :normalized, SpanishTokenizer.normalize_form(form.surface))
    end)
    |> Enum.reject(&(&1.normalized == ""))
    |> Enum.uniq_by(& &1.normalized)
  end

  defp upsert_entries(entry_rows, batch_size) do
    entry_rows
    |> Enum.chunk_every(batch_size)
    |> Enum.reduce_while(:ok, fn batch, _acc ->
      try do
        Repo.insert_all(DictionaryEntry, batch,
          on_conflict:
            {:replace,
             [
               :traditional,
               :definitions,
               :hsk_level,
               :pos,
               :frequency_rank,
               :updated_at
             ]},
          conflict_target: [:language_code, :simplified, :pinyin]
        )

        {:cont, :ok}
      rescue
        error -> {:halt, {:error, {:upsert_failed, Exception.message(error)}}}
      end
    end)
  end

  defp fetch_entry_ids do
    ids =
      Repo.all(
        from d in DictionaryEntry,
          where: d.language_code == ^@language_code,
          select: {d.simplified, d.pinyin, d.id}
      )
      |> Map.new(fn {simplified, pinyin, id} -> {{simplified, pinyin}, id} end)

    {:ok, ids}
  end

  defp build_form_rows(rows, entry_ids, now) do
    rows
    |> Enum.reduce_while({:ok, []}, fn row, {:ok, acc} ->
      key = {row.simplified, row.pinyin}

      case Map.fetch(entry_ids, key) do
        {:ok, entry_id} ->
          form_rows =
            row.forms
            |> dedupe_forms()
            |> Enum.map(fn form ->
              %{
                language_code: @language_code,
                dictionary_entry_id: entry_id,
                surface: form.surface,
                normalized: form.normalized,
                reading: form.reading || form.surface,
                inserted_at: now,
                updated_at: now
              }
            end)

          {:cont, {:ok, [form_rows | acc]}}

        :error ->
          {:halt, {:error, {:missing_entry_id, key}}}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, acc |> Enum.reverse() |> List.flatten()}
      error -> error
    end
  end

  defp upsert_forms(form_rows, batch_size) do
    form_rows
    |> Enum.chunk_every(batch_size)
    |> Enum.reduce_while(:ok, fn batch, _acc ->
      try do
        Repo.insert_all(DictionaryForm, batch,
          on_conflict: {:replace, [:surface, :reading, :updated_at]},
          conflict_target: [:language_code, :normalized, :dictionary_entry_id]
        )

        {:cont, :ok}
      rescue
        error -> {:halt, {:error, {:upsert_failed, Exception.message(error)}}}
      end
    end)
  end

  defp union_preserving_order(values) do
    Enum.reduce(values, [], fn value, acc ->
      if value in acc, do: acc, else: acc ++ [value]
    end)
  end

  defp trim_or_nil(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp trim_or_nil(_), do: nil

  defp trim_or_empty(value) when is_binary(value), do: String.trim(value)
  defp trim_or_empty(_), do: ""

  defp fetch(map, key) when is_map(map) and is_binary(key) do
    case Map.fetch(map, key) do
      {:ok, value} ->
        value

      :error ->
        try do
          Map.get(map, String.to_existing_atom(key))
        rescue
          ArgumentError -> nil
        end
    end
  end
end
