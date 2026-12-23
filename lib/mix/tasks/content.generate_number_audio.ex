defmodule Mix.Tasks.Content.GenerateNumberAudio do
  @shortdoc "Pre-generate Azure number audio for listening number games"
  @moduledoc """
  Pre-generates all number clips used by the listening-game number modes.

      mix content.generate_number_audio
      mix content.generate_number_audio --force --concurrency 8

  Generates every catalog reading with Azure Speech using the default Mandarin
  voice and writes clips under
  `priv/static/uploads/seed/audio/numbers/<hash>.mp3` (deployed with seed
  assets). Existing clips are skipped unless `--force` is passed.
  """

  use Mix.Task

  alias LanguageApp.Content.NumberAudio
  alias LanguageApp.Numbers

  @default_concurrency 8

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    run(args, [])
  end

  @doc false
  def run(args, runtime_opts) when is_list(runtime_opts) do
    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [force: :boolean, concurrency: :integer, limit: :integer]
      )

    if invalid != [], do: Mix.raise("invalid options: #{inspect(invalid)}")
    if rest != [], do: Mix.raise("unexpected arguments: #{inspect(rest)}")

    force? = Keyword.get(opts, :force, false)
    concurrency = max(1, opts[:concurrency] || @default_concurrency)
    speech_opts = Keyword.get(runtime_opts, :speech_opts, [])

    texts = Numbers.pregen_texts()

    texts =
      if is_integer(opts[:limit]) and opts[:limit] >= 0,
        do: Enum.take(texts, opts[:limit]),
        else: texts

    summary = generate(texts, force: force?, concurrency: concurrency, speech_opts: speech_opts)

    Mix.shell().info("""
    Number audio summary:
      generated: #{summary.generated}
      skipped:   #{summary.skipped}
      failed:    #{length(summary.failed)}
    """)

    if summary.failed != [] do
      Mix.raise("number audio generation failed: #{inspect(Enum.take(summary.failed, 5))}")
    end

    :ok
  end

  @doc false
  def generate(texts, opts \\ []) do
    force? = Keyword.get(opts, :force, false)
    concurrency = max(1, Keyword.get(opts, :concurrency, @default_concurrency))
    speech_opts = Keyword.get(opts, :speech_opts, [])

    results =
      texts
      |> Task.async_stream(
        fn text ->
          NumberAudio.generate_clip(text, force: force?, speech_opts: speech_opts)
        end,
        max_concurrency: concurrency,
        timeout: :infinity,
        ordered: true
      )
      |> Enum.to_list()

    texts
    |> Enum.zip(results)
    |> Enum.reduce(%{generated: 0, skipped: 0, failed: []}, fn {text, outcome}, acc ->
      case outcome do
        {:ok, {:ok, %{synthesized: true}}} -> %{acc | generated: acc.generated + 1}
        {:ok, {:ok, %{synthesized: false}}} -> %{acc | skipped: acc.skipped + 1}
        {:ok, {:error, reason}} -> %{acc | failed: [{text, reason} | acc.failed]}
        {:exit, reason} -> %{acc | failed: [{text, {:task_exit, reason}} | acc.failed]}
      end
    end)
  end
end
