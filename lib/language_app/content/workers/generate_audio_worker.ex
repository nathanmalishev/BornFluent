defmodule LanguageApp.Content.Workers.GenerateAudioWorker do
  @moduledoc """
  Oban worker (queue `:audio`) that generates sentence TTS clips, normalized
  token timings, concatenated chapter MP3s and a cover for an existing story.

  Idempotent: if every chapter has audio and every token has timings, the
  worker returns immediately without calling the speech provider. Otherwise it
  regenerates the story's audio through `Pipeline.attach_audio/2` and writes
  keys/timings back with `Pipeline.save_audio_to_db/2`.

  Unique for `[story_id]` during a 24h period; `max_attempts: 3`.
  """

  use Oban.Worker,
    queue: :audio,
    max_attempts: 3,
    unique: [period: 86_400, keys: [:story_id]]

  require Logger

  alias LanguageApp.Content.{Cover, Pipeline}
  alias LanguageApp.Library

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    story_id = parse_id(args["story_id"])

    case story_id && Library.get_story_with_content(story_id) do
      nil ->
        {:cancel, "story not found: #{inspect(args["story_id"])}"}

      story ->
        key_prefix = args["key_prefix"] || "seed"
        record = Pipeline.story_to_record(story)

        if Pipeline.audio_complete?(record) do
          ensure_cover(story, record, key_prefix)
          # Idempotent coordination: if verification already passed, publish
          # now that audio is confirmed complete.
          _ = Pipeline.maybe_publish(story.id)
          {:ok, %{story_id: story.id, skipped: true}}
        else
          record = ensure_cover(story, record, key_prefix)

          case Pipeline.attach_audio(record, key_prefix: key_prefix) do
            {:ok, updated} ->
              case Pipeline.save_audio_to_db(story.id, updated) do
                {:ok, _story} ->
                  _ = Pipeline.maybe_publish(story.id)
                  {:ok, %{story_id: story.id, skipped: false}}

                {:error, reason} ->
                  {:error, {:save_audio_failed, reason}}
              end

            {:error, failure} ->
              {:error, failure}
          end
        end
    end
  end

  ## Internal

  defp ensure_cover(story, record, key_prefix) do
    if is_binary(story.cover_image_url) and story.cover_image_url != "" do
      record
    else
      cover_story =
        record
        |> Map.put("hsk_level", story.hsk_level)
        |> Map.put("slug", record["slug"])

      case Cover.put(cover_story, key_prefix: key_prefix) do
        {:ok, key} ->
          _ =
            Library.update_story(story, %{
              cover_image_url: key
            })

          Map.put(record, "cover_image_url", key)

        {:error, reason} ->
          Logger.warning("cover generation failed for story #{story.id}: #{inspect(reason)}")
          record
      end
    end
  end

  defp parse_id(id) when is_integer(id), do: id

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {int, _} -> int
      :error -> nil
    end
  end

  defp parse_id(_), do: nil
end
