defmodule Mix.Tasks.Content.BackfillEnglishAudio do
  @shortdoc "Backfill missing English narration clips for published stories"
  @moduledoc """
  Synthesizes and stores English narration clips for published sentences that
  are missing `english_audio_url`.

      mix content.backfill_english_audio
      mix content.backfill_english_audio --story-id 12 --dry-run
      mix content.backfill_english_audio --limit 20

  Uses the configured Speech adapter and English voice
  (`AZURE_SPEECH_ENGLISH_VOICE`, default `en-US-AriaNeural`). Re-running is
  idempotent: sentences that already have English audio and sentences with
  blank `en_text` are skipped. Chinese audio and timings are never modified.
  """

  use Mix.Task

  alias LanguageApp.Content.EnglishAudio

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, rest, invalid} =
      OptionParser.parse(args,
        strict: [
          story_id: :integer,
          limit: :integer,
          dry_run: :boolean,
          english_voice: :string
        ]
      )

    if invalid != [], do: Mix.raise("invalid options: #{inspect(invalid)}")
    if rest != [], do: Mix.raise("unexpected arguments: #{inspect(rest)}")

    if opts[:limit] && opts[:limit] < 1 do
      Mix.raise("--limit must be >= 1")
    end

    report = EnglishAudio.backfill_all(opts)

    if report.dry_run do
      Mix.shell().info(
        "Backfill English audio (dry run): stories=#{report.stories} candidates=#{report.candidates} " <>
          "skipped=#{report.skipped} failed=#{length(report.failed)}"
      )
    else
      Mix.shell().info(
        "Backfilled English audio: stories=#{report.stories} backfilled=#{report.backfilled} " <>
          "candidates=#{report.candidates} skipped=#{report.skipped} failed=#{length(report.failed)}"
      )
    end

    if report.failed != [] do
      Enum.each(report.failed, fn failure ->
        Mix.shell().error(
          "  story=#{failure.story_id} sentence=#{inspect(failure.sentence_id)} reason=#{inspect(failure.reason)}"
        )
      end)

      Mix.raise("#{length(report.failed)} sentence(s) failed to backfill; rerun to retry")
    end

    :ok
  end
end
