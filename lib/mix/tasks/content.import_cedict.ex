defmodule Mix.Tasks.Content.ImportCedict do
  @shortdoc "Import full CC-CEDICT into cedict_entries (idempotent)"
  @moduledoc """
  Imports `priv/data/cedict_1_0_ts_utf-8_mdbg.txt.gz` into `cedict_entries`.

      mix content.import_cedict
      mix content.import_cedict --file path/to/cedict.txt.gz
      mix content.import_cedict --no-verify

  Options:

    * `--file` - source CC-CEDICT path, plain text or gzip
      (default `priv/data/cedict_1_0_ts_utf-8_mdbg.txt.gz`)
    * `--no-verify` - skip the post-import database count verification
    * `--batch-size` - rows per upsert batch (default 500)

  The import is idempotent and upserts on
  `(traditional, simplified, pinyin_numbered)`, updating pinyin/definitions.

  Attribution/license: see `priv/data/ATTRIBUTION.md` (CC-CEDICT, CC BY-SA 4.0).
  """

  use Mix.Task

  require Logger

  alias LanguageApp.Content.CedictImport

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

    path = opts[:file] || CedictImport.default_path()

    report =
      CedictImport.import_file!(path,
        verify: Keyword.get(opts, :verify, true),
        batch_size: opts[:batch_size] || 500
      )

    Mix.shell().info("""
    CC-CEDICT import complete:
      source file:          #{report.source_path}
      source entries:       #{report.source_entries}
      skipped lines:        #{report.skipped_lines}
      upserted rows:        #{report.upserted}
      database rows:        #{report.db_count}
      attribution:          #{report.attribution}
      notices:              #{CedictImport.attribution_path()}
    """)
  end
end
