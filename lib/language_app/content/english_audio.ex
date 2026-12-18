defmodule LanguageApp.Content.EnglishAudio do
  @moduledoc """
  Backfills optional English narration clips for existing sentences.

  English clips use the same storage-key convention as the content pipeline
  (`sentence-<n>-en.mp3`) and are derived from each sentence's existing Chinese
  `audio_url` when present. Already-present English audio and sentences with
  blank `en_text` are skipped; synthesis failures are collected per sentence so
  a run can finish and be safely retried.
  """

  import Ecto.Query

  alias LanguageApp.Content.{Pipeline, Speech}
  alias LanguageApp.Library
  alias LanguageApp.Library.Story
  alias LanguageApp.Repo
  alias LanguageApp.Storage

  @doc """
  Backfills missing English clips for published stories.

  Options:
    * `:story_id` - limit to one story id
    * `:limit` - limit number of stories processed
    * `:dry_run` - count candidates without synthesizing/storing/updating
    * `:prefix` - fallback storage prefix when a sentence has no Chinese audio key
    * `:english_voice` - override the English voice
    * `:adapter` - override the Speech adapter (tests)
  """
  @spec backfill_all(keyword()) :: map()
  def backfill_all(opts \\ []) do
    reports =
      opts
      |> story_ids()
      |> Enum.map(fn story_id ->
        case backfill_story(story_id, opts) do
          {:ok, report} ->
            report

          {:error, reason} ->
            %{
              story_id: story_id,
              backfilled: 0,
              skipped: 0,
              candidates: 0,
              failed: [%{story_id: story_id, sentence_id: nil, reason: reason}],
              dry_run: Keyword.get(opts, :dry_run, false)
            }
        end
      end)

    %{
      stories: length(reports),
      backfilled: reports |> Enum.map(& &1.backfilled) |> Enum.sum(),
      skipped: reports |> Enum.map(& &1.skipped) |> Enum.sum(),
      candidates: reports |> Enum.map(& &1.candidates) |> Enum.sum(),
      failed: Enum.flat_map(reports, & &1.failed),
      dry_run: Keyword.get(opts, :dry_run, false),
      reports: reports
    }
  end

  @doc "Backfills missing English clips for one story by id."
  @spec backfill_story(integer(), keyword()) :: {:ok, map()} | {:error, :story_not_found}
  def backfill_story(story_id, opts \\ []) when is_integer(story_id) do
    case Library.get_story_with_content(story_id) do
      nil ->
        {:error, :story_not_found}

      story ->
        {:ok, backfill_story_struct(story, opts)}
    end
  end

  defp story_ids(opts) do
    query =
      from story in Story,
        where: story.status == "published",
        order_by: [asc: story.id],
        select: story.id

    query =
      case Keyword.get(opts, :story_id) do
        id when is_integer(id) -> where(query, [story], story.id == ^id)
        _ -> query
      end

    query =
      case Keyword.get(opts, :limit) do
        limit when is_integer(limit) and limit > 0 -> limit(query, ^limit)
        _ -> query
      end

    Repo.all(query)
  end

  defp backfill_story_struct(story, opts) do
    dry_run = Keyword.get(opts, :dry_run, false)
    record = Pipeline.story_to_record(story)
    chapters = (story.chapters || []) |> Enum.sort_by(& &1.position)

    Enum.reduce(Enum.with_index(chapters), initial_report(story.id, dry_run), fn {chapter,
                                                                                  chapter_idx},
                                                                                 acc ->
      sentences = (chapter.sentences || []) |> Enum.sort_by(& &1.position)

      Enum.reduce(Enum.with_index(sentences), acc, fn {sentence, sentence_idx}, acc ->
        process_sentence(story, record, chapter_idx, sentence_idx, sentence, acc, opts, dry_run)
      end)
    end)
  end

  defp initial_report(story_id, dry_run) do
    %{
      story_id: story_id,
      backfilled: 0,
      skipped: 0,
      candidates: 0,
      failed: [],
      dry_run: dry_run
    }
  end

  defp process_sentence(story, record, chapter_idx, sentence_idx, sentence, acc, opts, dry_run) do
    english_text = sentence.en_text || ""

    cond do
      present?(sentence.english_audio_url) ->
        %{acc | skipped: acc.skipped + 1}

      not is_binary(english_text) or String.trim(english_text) == "" ->
        %{acc | skipped: acc.skipped + 1}

      dry_run ->
        %{acc | candidates: acc.candidates + 1}

      true ->
        acc = %{acc | candidates: acc.candidates + 1}

        synthesize_and_store(
          acc,
          story,
          record,
          chapter_idx,
          sentence_idx,
          sentence,
          String.trim(english_text),
          opts
        )
    end
  end

  defp synthesize_and_store(
         acc,
         story,
         record,
         chapter_idx,
         sentence_idx,
         sentence,
         english_text,
         opts
       ) do
    key = english_clip_key(story, record, chapter_idx, sentence_idx, sentence, opts)

    speech_opts =
      opts
      |> Keyword.take([:adapter, :script, :python, :backend, :timeout, :check_env])
      |> Keyword.put(:english_voice, voice(opts))
      |> Keyword.put(:voice, voice(opts))

    with {:ok, result} <- Speech.synthesize(english_text, speech_opts),
         {:ok, _key} <- Storage.put(key, result.audio, "audio/mpeg"),
         {:ok, updated} <- Library.update_sentence(sentence, %{english_audio_url: key}) do
      _ = updated
      %{acc | backfilled: acc.backfilled + 1}
    else
      {:error, reason} ->
        %{
          acc
          | failed: [
              %{story_id: story.id, sentence_id: sentence.id, reason: reason} | acc.failed
            ]
        }

      _ ->
        %{
          acc
          | failed: [
              %{story_id: story.id, sentence_id: sentence.id, reason: :update_failed}
              | acc.failed
            ]
        }
    end
  end

  defp english_clip_key(story, record, chapter_idx, sentence_idx, sentence, opts) do
    case sentence.audio_url do
      url when is_binary(url) and url != "" ->
        if String.ends_with?(url, ".mp3") do
          String.replace_suffix(url, ".mp3", "-en.mp3")
        else
          fallback_english_key(story, record, chapter_idx, sentence_idx, opts)
        end

      _ ->
        fallback_english_key(story, record, chapter_idx, sentence_idx, opts)
    end
  end

  defp fallback_english_key(story, record, chapter_idx, sentence_idx, opts) do
    prefix =
      Keyword.get(opts, :prefix) ||
        case story.source do
          "custom" -> "custom"
          _ -> "seed"
        end

    Pipeline.sentence_english_audio_key(
      record["slug"],
      chapter_idx + 1,
      sentence_idx + 1,
      prefix
    )
  end

  defp voice(opts) do
    Keyword.get(opts, :english_voice) || Speech.english_voice(opts)
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""
end
