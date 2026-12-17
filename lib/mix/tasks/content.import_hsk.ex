defmodule Mix.Tasks.Content.ImportHsk do
  @shortdoc "Import HSK 3.0 vocabulary into dictionary_entries (idempotent)"
  @moduledoc """
  Imports `priv/data/hsk_words.json` (11,092 HSK 3.0 terms) into
  `dictionary_entries`.

      mix content.import_hsk
      mix content.import_hsk --file path/to/hsk_words.json
      mix content.import_hsk --no-verify

  Options:

    * `--file` - source JSON path (default `priv/data/hsk_words.json`)
    * `--no-verify` - skip the post-import database count verification
    * `--batch-size` - rows per upsert batch (default 100)

  Duplicate `(simplified, pinyin)` rows (82 keys / 84 extra rows in the source)
  are merged deterministically: minimum `hsk_level`, minimum frequency rank,
  ordered union of definitions. The import is idempotent and verifies that
  every expected key and per-level count exists in the database.

  Attribution/license: see `priv/data/ATTRIBUTION.md` (HSK 3.0 terms:
  ivankra/hsk30 MIT; definitions: CC-CEDICT CC BY-SA 4.0; frequency ranks:
  drkameleon/complete-hsk-vocabulary MIT).
  """

  use Mix.Task

  require Logger

  alias LanguageApp.Content.HskImport

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    Logger.configure(level: :warning)

    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [file: :string, verify: :boolean, batch_size: :integer],
        aliases: [f: :file]
      )

    if invalid != [] do
      Mix.raise("invalid options: #{inspect(invalid)}")
    end

    if rest != [] do
      Mix.raise("unexpected arguments: #{inspect(rest)}")
    end

    path = opts[:file] || HskImport.default_path()

    report =
      HskImport.import_file!(path,
        verify: Keyword.get(opts, :verify, true),
        batch_size: opts[:batch_size] || 100
      )

    Mix.shell().info("""
    HSK import complete:
      source file:          #{report.source_path}
      source records:       #{report.source_records}
      unique entries:       #{report.unique_entries}
      duplicate keys merged: #{report.merged_duplicate_keys} (#{report.merged_extra_rows} extra rows)
      upserted rows:        #{report.upserted}
      database matched:     #{report.db_matched}
      per HSK level:        #{format_levels(report.count_by_level)}
      attribution:          #{report.attribution}
      notices:              #{HskImport.attribution_path()}
    """)
  end

  defp format_levels(counts) do
    counts
    |> Enum.sort_by(fn {level, _} -> level end)
    |> Enum.map_join(", ", fn {level, count} -> "HSK #{level}: #{count}" end)
  end
end
