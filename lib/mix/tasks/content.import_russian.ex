defmodule Mix.Tasks.Content.ImportRussian do
  @shortdoc "Import Russian CEFR vocabulary into dictionary_entries and dictionary_forms"
  @moduledoc """
  Imports `priv/data/ru/words.json` (curated CEFR A1–B1 starter vocabulary)
  into `dictionary_entries` and its inflected surface forms into
  `dictionary_forms`.

      mix content.import_russian
      mix content.import_russian --file path/to/words.json
      mix content.import_russian --no-verify
      mix content.import_russian --batch-size 200

  Options:

    * `--file` - source JSON path (default `priv/data/ru/words.json`)
    * `--no-verify` - skip the post-import database verification
    * `--batch-size` - rows per upsert batch (default 100)

  Levels are CEFR mapped to integers: 1=A1, 2=A2, 3=B1, 4=B2, 5=C1, 6=C2.
  Entries are upserted on `(language_code, simplified, pinyin)` and forms on
  `(language_code, normalized, dictionary_entry_id)`, so the import is
  idempotent and updates existing rows in place without duplicating.

  Attribution/license: see `priv/data/ru/ATTRIBUTION.md`. The bundled starter
  dataset is an original development fixture; production Russian dictionary
  data should derive from CC BY-SA sources (OpenRussian/Wiktionary/Kaikki) and
  permissive frequency lists (Leipzig CC BY 4.0, Leeds CC BY 2.5, DetCorpus
  CC0).
  """

  use Mix.Task

  require Logger

  alias LanguageApp.Content.RussianImport

  @cefr_labels %{1 => "A1", 2 => "A2", 3 => "B1", 4 => "B2", 5 => "C1", 6 => "C2"}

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

    path = opts[:file] || RussianImport.default_path()

    report =
      RussianImport.import_file!(path,
        verify: Keyword.get(opts, :verify, true),
        batch_size: opts[:batch_size] || 100
      )

    Mix.shell().info("""
    Russian import complete:
      source file:       #{report.source_path}
      source records:    #{report.source_records}
      unique entries:    #{report.unique_entries}
      upserted rows:     #{report.upserted}
      forms upserted:    #{report.forms_upserted}
      database matched:  #{report.db_matched}
      per CEFR level:    #{format_levels(report.count_by_level)}
      attribution:       #{report.attribution}
      notices:           #{RussianImport.attribution_path()}
    """)
  end

  defp format_levels(counts) do
    counts
    |> Enum.sort_by(fn {level, _count} -> level end)
    |> Enum.map_join(", ", fn {level, count} ->
      "#{Map.get(@cefr_labels, level, "Level #{level}")}: #{count}"
    end)
  end
end
