defmodule LanguageApp.Content.Workers.GenerateStoryWorker do
  @moduledoc """
  Oban worker (queue `:content`) that generates a story draft:

    1. `Pipeline.generate_draft/2` - LLM generation + deterministic validation
       with bounded feedback retries (no AI verifier yet).
    2. Persists the draft (`source: "generated"`, `status: "draft"`,
       `verification_status: "pending"`) with chapters, sentences, tokens and a
       cover.
    3. Enqueues `GenerateAudioWorker` (queue `:audio`) and
       `VerifyStoryWorker` (queue `:verification`), both unique per story.

  Regeneration attempts are triggered by `VerifyStoryWorker` when the AI
  verifier rejects a story. They pass `"feedback"` and `"regeneration_attempt"`
  in the job args; the attempt counter is part of the unique key and bounded by
  `VerifyStoryWorker`.

  If generation/validation fails after retries, a failed draft story is kept
  (`verification_status: "failed"`, notes explaining the failure) and the job
  is cancelled so it does not burn retries on deterministic failures.

  Unique for `[hsk_level, slug, regeneration_attempt]` during a 24h period;
  `max_attempts: 3`.
  """

  use Oban.Worker,
    queue: :content,
    max_attempts: 3,
    unique: [period: 86_400, keys: [:hsk_level, :slug, :regeneration_attempt]]

  require Logger

  alias LanguageApp.Content.{Pipeline, Workers}
  alias LanguageApp.Library

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    level = parse_level(args["hsk_level"])
    slug = args["slug"] || "hsk#{level}-#{System.unique_integer([:positive])}"

    if level in 1..9 do
      key_prefix = args["key_prefix"] || "seed"
      regeneration_attempt = parse_non_neg_int(args["regeneration_attempt"])
      base_slug = args["base_slug"] || slug

      opts = [
        slug: slug,
        source: "generated",
        key_prefix: key_prefix,
        feedback: normalize_feedback(args["feedback"]),
        avoid_words: normalize_avoid_words(args["avoid_words"])
      ]

      case Pipeline.generate_draft(level, opts) do
        {:ok, draft} ->
          case Pipeline.persist_draft(level, draft, opts) do
            {:ok, story} ->
              enqueue_audio(story.id, slug, args)

              enqueue_verification(story.id, %{
                "slug" => slug,
                "base_slug" => base_slug,
                "key_prefix" => key_prefix,
                "regeneration_attempt" => regeneration_attempt
              })

              {:ok,
               %{
                 story_id: story.id,
                 slug: slug,
                 level: level,
                 regeneration_attempt: regeneration_attempt
               }}

            {:error, reason} ->
              failure_notes = "Persisting draft failed: #{inspect(reason)}"
              record_failed_draft(level, slug, failure_notes, regeneration_attempt)
              {:cancel, failure_notes}
          end

        {:error, failure} ->
          notes = failure_notes(level, failure)
          record_failed_draft(level, slug, notes, regeneration_attempt)
          {:cancel, notes}
      end
    else
      {:cancel, "invalid hsk_level: #{inspect(args["hsk_level"])}"}
    end
  end

  ## Internal

  defp enqueue_audio(story_id, slug, args) do
    args =
      %{"story_id" => story_id, "slug" => slug}
      |> maybe_put("key_prefix", args["key_prefix"])

    insert_job(Workers.GenerateAudioWorker, args)
  end

  defp enqueue_verification(story_id, extra_args) do
    insert_job(Workers.VerifyStoryWorker, Map.put(extra_args, "story_id", story_id))
  end

  defp insert_job(worker, args) do
    result = args |> worker.new() |> Oban.insert()

    case result do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        # Unique conflicts (or insert issues) should not fail generation; the
        # corresponding job already exists or will be retried separately.
        Logger.warning("#{inspect(worker)} could not be enqueued: #{inspect(reason)}")
        :ok
    end
  end

  defp record_failed_draft(level, slug, notes, regeneration_attempt) do
    title_zh = "未完成的故事（HSK #{level}）"
    title_en = "Unfinished Story (HSK #{level})"

    attempts_note =
      if regeneration_attempt > 0,
        do: "Regeneration attempt #{regeneration_attempt}. ",
        else: ""

    attrs = %{
      title_zh: title_zh,
      title_en: title_en,
      description: "Automatic generation failed and was kept as a failed draft for inspection.",
      hsk_level: level,
      status: "draft",
      source: "generated",
      verification_status: "failed",
      verification_notes:
        attempts_note <> "slug=#{slug}\n" <> String.slice(to_string(notes), 0, 1800)
    }

    case Library.system_create_story(attrs) do
      {:ok, _story} ->
        :ok

      {:error, changeset} ->
        Logger.warning("could not record failed draft: #{inspect(changeset.errors)}")
    end

    :ok
  end

  defp failure_notes(level, failure) do
    errors_text =
      case Map.get(failure, :errors) do
        errors when is_list(errors) -> LanguageApp.Content.Validator.build_feedback(errors)
        _ -> ""
      end

    message = "#{failure.stage}: #{inspect(Map.get(failure, :reason))}"
    String.slice("HSK #{level} generation failed. #{message}\n#{errors_text}", 0, 1800)
  end

  defp normalize_feedback(feedback) when is_binary(feedback) do
    case String.trim(feedback) do
      "" -> nil
      trimmed -> String.slice(trimmed, 0, 2000)
    end
  end

  defp normalize_feedback(_), do: nil

  defp normalize_avoid_words(words) when is_list(words) do
    cleaned =
      words |> Enum.filter(&is_binary/1) |> Enum.map(&String.trim/1) |> Enum.reject(&(&1 == ""))

    if cleaned == [], do: nil, else: Enum.uniq(cleaned)
  end

  defp normalize_avoid_words(_), do: nil

  defp parse_level(level) when is_integer(level), do: level

  defp parse_level(level) when is_binary(level) do
    case Integer.parse(level) do
      {int, _} -> int
      :error -> nil
    end
  end

  defp parse_level(_), do: nil

  defp parse_non_neg_int(value) when is_integer(value) and value >= 0, do: value

  defp parse_non_neg_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, _} when int >= 0 -> int
      _ -> 0
    end
  end

  defp parse_non_neg_int(_), do: 0

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, []), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
