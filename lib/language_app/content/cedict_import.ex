defmodule LanguageApp.Content.CedictImport do
  @moduledoc """
  Idempotent importer for the full CC-CEDICT dataset
  (`priv/data/cedict_1_0_ts_utf-8_mdbg.txt.gz`).

  Parses CC-CEDICT's plain-text format (`traditional simplified [numbered
  pinyin] /gloss/gloss/`) and upserts rows into `cedict_entries`, keeping the
  tone-marked pinyin display form and the original numbered pinyin key. Used as
  a free local lookup fallback before `LookupWordDefinitionsWorker` calls
  DeepSeek.

  Attribution/license: CC-CEDICT is licensed under CC BY-SA 4.0; see
  `priv/data/ATTRIBUTION.md`.
  """

  alias LanguageApp.Practice.Pinyin
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary.CedictEntry

  @default_path "priv/data/cedict_1_0_ts_utf-8_mdbg.txt.gz"
  @attribution_path "priv/data/ATTRIBUTION.md"
  @batch_size 500
  @attribution_summary "CC-CEDICT (https://www.mdbg.net/chinese/dictionary?page=cc-cedict) CC BY-SA 4.0; CEDICT Copyright (C) 1997, 1998 Paul Andrew Denisowski"

  @line_regex ~r/^(\S+)\s+(\S+)\s+\[([^\]]+)\]\s+\/(.*)\/\s*$/u

  @type report :: %{
          source_path: String.t(),
          source_entries: non_neg_integer(),
          skipped_lines: non_neg_integer(),
          upserted: non_neg_integer(),
          db_count: non_neg_integer(),
          attribution: String.t()
        }

  @doc "Default path to the packaged CC-CEDICT gzip relative to the project root."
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
      {:error, reason} -> raise "CC-CEDICT import failed: #{inspect(reason)}"
    end
  end

  @doc """
  Imports a CC-CEDICT file (plain text or gzip) into `cedict_entries`.

  Options:

    * `:batch_size` - rows per `insert_all` batch (default #{@batch_size})
    * `:verify` - verify the DB count covers the parsed rows (default true)
  """
  @spec import_file(String.t(), keyword()) :: {:ok, report()} | {:error, term()}
  def import_file(path \\ @default_path, opts \\ []) do
    batch_size = max(1, Keyword.get(opts, :batch_size, @batch_size))

    with {:ok, content} <- read_content(path),
         {:ok, stats} <- upsert_lines(content, batch_size) do
      db_count = Repo.aggregate(CedictEntry, :count)

      report = %{
        source_path: to_string(path),
        source_entries: stats.parsed,
        skipped_lines: stats.skipped,
        upserted: stats.parsed,
        db_count: db_count,
        attribution: @attribution_summary
      }

      if Keyword.get(opts, :verify, true) do
        if db_count >= stats.parsed do
          {:ok, report}
        else
          {:error, {:verify_failed, expected_at_least: stats.parsed, actual: db_count}}
        end
      else
        {:ok, report}
      end
    end
  end

  @doc "Parses one CC-CEDICT data line into an import row."
  @spec parse_line(String.t()) :: {:ok, map()} | :skip
  def parse_line(line) when is_binary(line) do
    line = String.trim(line)

    if line == "" or String.starts_with?(line, "#") do
      :skip
    else
      case Regex.run(@line_regex, line) do
        [_, traditional, simplified, numbered, raw_definitions] ->
          definitions =
            raw_definitions
            |> String.split("/", trim: true)
            |> Enum.map(&String.trim/1)
            |> Enum.reject(&(&1 == ""))
            |> Enum.uniq()

          if definitions == [] do
            :skip
          else
            {:ok,
             %{
               traditional: traditional,
               simplified: simplified,
               pinyin: display_pinyin(numbered),
               pinyin_numbered: numbered,
               definitions: definitions
             }}
          end

        _ ->
          :skip
      end
    end
  end

  def parse_line(_line), do: :skip

  defp display_pinyin(numbered) do
    case Pinyin.to_display(numbered) do
      {:ok, display} -> display
      {:error, _} -> numbered
    end
  end

  defp read_content(path) do
    case File.read(path) do
      {:ok, <<0x1F, 0x8B, _::binary>> = raw} ->
        try do
          {:ok, :zlib.gunzip(raw)}
        rescue
          error -> {:error, {:gunzip_failed, Exception.message(error)}}
        end

      {:ok, raw} ->
        {:ok, raw}

      {:error, reason} ->
        {:error, {:file_read_failed, reason}}
    end
  end

  defp upsert_lines(content, batch_size) do
    lines = String.split(content, ~r/\r?\n/u, trim: true)
    do_upsert_lines(lines, batch_size, [], 0, 0, 0)
  end

  defp do_upsert_lines([], _batch_size, batch, _batch_count, parsed, skipped) do
    with :ok <- insert_batch(Enum.reverse(batch)) do
      {:ok, %{parsed: parsed + length(batch), skipped: skipped}}
    end
  end

  defp do_upsert_lines([line | rest], batch_size, batch, batch_count, parsed, skipped) do
    case parse_line(line) do
      {:ok, row} ->
        batch = [row | batch]
        batch_count = batch_count + 1

        if batch_count >= batch_size do
          with :ok <- insert_batch(Enum.reverse(batch)) do
            do_upsert_lines(rest, batch_size, [], 0, parsed + batch_count, skipped)
          end
        else
          do_upsert_lines(rest, batch_size, batch, batch_count, parsed, skipped)
        end

      :skip ->
        do_upsert_lines(rest, batch_size, batch, batch_count, parsed, skipped + 1)
    end
  end

  defp insert_batch([]), do: :ok

  defp insert_batch(rows) do
    Repo.insert_all(
      CedictEntry,
      rows,
      on_conflict: {:replace, [:pinyin, :definitions]},
      conflict_target: [:traditional, :simplified, :pinyin_numbered]
    )

    :ok
  rescue
    error -> {:error, {:upsert_failed, Exception.message(error)}}
  end
end
