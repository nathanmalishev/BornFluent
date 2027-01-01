defmodule LanguageApp.Content.Workers.GenerateAudioWorker do
  @moduledoc """
  Oban worker (queue `:audio`) that generates sentence TTS clips, normalized
  token timings, concatenated chapter MP3s and a cover for an existing story.

  Idempotent: if every chapter has audio and every token has timings, the
  worker returns immediately without calling the speech provider. Otherwise it
  regenerates the story's audio through `Pipeline.attach_audio/2` and writes
  keys/timings back with `Pipeline.save_audio_to_db/2`.

  When `args["voice"]` is present, it is the selected voice. For custom
  stories (`args["request_id"]` present) it is the narrator's **main voice**;
  other character voices are chosen randomly with gender-appropriate
  preferences via `LanguageApp.Content.Cast.assign_voices/2`. For legacy
  callers without `request_id` it remains a single pinned voice for every
  speaker. If speech synthesis fails for the selected voice it falls back once
  to the default voice before returning a retryable error (Oban default
  retries/backoff apply).

  Unique for `[story_id]` during a 24h period; `max_attempts: 3`.
  """

  use Oban.Worker,
    queue: :audio,
    max_attempts: 3,
    unique: [period: 86_400, keys: [:story_id]]

  require Logger

  alias LanguageApp.Content.{Cover, Pipeline, Speech}
  alias LanguageApp.Library

  @impl Oban.Worker
  def perform(%Oban.Job{args: args}) do
    story_id = parse_id(args["story_id"])

    case story_id && Library.get_story_with_content(story_id) do
      nil ->
        {:cancel, "story not found: #{inspect(args["story_id"])}"}

      story ->
        language = story.language_code || "zh"
        key_prefix = args["key_prefix"] || default_key_prefix(story, language)
        record = Pipeline.story_to_record(story)

        if Pipeline.audio_complete?(record) do
          ensure_cover(story, record, key_prefix)
          # Idempotent coordination: if verification already passed, publish
          # now that audio is confirmed complete.
          _ = Pipeline.maybe_publish(story.id)
          {:ok, %{story_id: story.id, skipped: true}}
        else
          record = ensure_cover(story, record, key_prefix)
          speech_opts = speech_opts(args, language)

          case attach_audio_with_fallback(record, key_prefix, speech_opts) do
            {:ok, updated, used_fallback?} ->
              case Pipeline.save_audio_to_db(story.id, updated) do
                {:ok, _story} ->
                  _ = Pipeline.maybe_publish(story.id)

                  {:ok,
                   %{
                     story_id: story.id,
                     skipped: false,
                     fallback_voice: used_fallback?
                   }}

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

  defp speech_opts(args, language) do
    case args["voice"] do
      voice when is_binary(voice) and voice != "" ->
        resolved = Speech.resolve_voice(voice, language)

        if args["request_id"] do
          [main_voice: resolved, language: language]
        else
          [voice: resolved, language: language]
        end

      _ ->
        [language: language]
    end
  end

  @max_voice_fallbacks 2

  defp attach_audio_with_fallback(record, key_prefix, speech_opts) do
    attach_with_voice_fallbacks(record, key_prefix, speech_opts, 0)
  end

  defp attach_with_voice_fallbacks(record, key_prefix, speech_opts, fallbacks) do
    language = speech_opts[:language] || record["language"] || "zh"

    case Pipeline.attach_audio(record,
           key_prefix: key_prefix,
           speech_opts: speech_opts,
           language: language
         ) do
      {:ok, updated} ->
        {:ok, updated, fallbacks > 0}

      {:error, failure} ->
        cond do
          fallbacks >= @max_voice_fallbacks ->
            {:error, failure}

          chinese_speech_failure?(failure) ->
            retry_with_voice_fallback(
              failure,
              record,
              key_prefix,
              fallbacks,
              fallback_chinese_speech_opts(speech_opts)
            )

          english_speech_failure?(failure) ->
            retry_with_voice_fallback(
              failure,
              record,
              key_prefix,
              fallbacks,
              fallback_english_speech_opts(speech_opts)
            )

          true ->
            {:error, failure}
        end
    end
  end

  defp retry_with_voice_fallback(
         failure,
         record,
         key_prefix,
         fallbacks,
         fallback_opts_result
       ) do
    case fallback_opts_result do
      {:ok, fallback_opts, current_voice, fallback_voice} ->
        Logger.warning(
          "audio generation failed with voice #{inspect(current_voice)}; " <>
            "falling back to #{inspect(fallback_voice)}"
        )

        attach_with_voice_fallbacks(
          record,
          key_prefix,
          fallback_opts,
          fallbacks + 1
        )

      :no_fallback ->
        {:error, failure}
    end
  end

  defp chinese_speech_failure?(%{reason: {:speech_failed, _chapter, _sentence, _reason}}),
    do: true

  defp chinese_speech_failure?(%{reason: {:tts_task_exited, _reason}}), do: true
  defp chinese_speech_failure?(%{reason: {:word_audio_task_exited, _reason}}), do: true

  defp chinese_speech_failure?(%{reason: {:word_audio_failed, _word, reason}}) do
    match?({:speech_failed, _, _}, reason)
  end

  defp chinese_speech_failure?(_), do: false

  defp english_speech_failure?(%{reason: {:english_speech_failed, _chapter, _sentence, _reason}}),
    do: true

  defp english_speech_failure?(_), do: false

  defp fallback_chinese_speech_opts(speech_opts) do
    key = speech_voice_key(speech_opts)
    current = if key, do: Keyword.get(speech_opts, key)
    default = Speech.default_voice(Keyword.get(speech_opts, :language, "zh"))

    if is_binary(current) and current != default do
      {:ok, Keyword.put(speech_opts, key, default), current, default}
    else
      :no_fallback
    end
  end

  defp fallback_english_speech_opts(speech_opts) do
    current = Speech.english_voice(speech_opts)
    default = Speech.default_english_voice()

    if is_binary(current) and current != default do
      {:ok, Keyword.put(speech_opts, :english_voice, default), current, default}
    else
      :no_fallback
    end
  end

  defp speech_voice_key(speech_opts) do
    cond do
      Keyword.has_key?(speech_opts, :main_voice) -> :main_voice
      Keyword.has_key?(speech_opts, :voice) -> :voice
      true -> nil
    end
  end

  defp default_key_prefix(%{source: "custom"}, language) do
    case LanguageApp.Languages.code_or_default(language) do
      "zh" -> "custom"
      code -> "#{code}/custom"
    end
  end

  defp default_key_prefix(_story, language) do
    LanguageApp.Languages.data(LanguageApp.Languages.code_or_default(language))[:storage_prefix] ||
      "seed"
  end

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
