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
  alias LanguageApp.Library.{Sentence, Story}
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
    keys = precompute_clip_keys(story, record, chapters, opts)

    Enum.reduce(chapters, initial_report(story.id, dry_run), fn chapter, acc ->
      sentences = (chapter.sentences || []) |> Enum.sort_by(& &1.position)

      Enum.reduce(sentences, acc, fn sentence, acc ->
        process_sentence(story, sentence, acc, opts, dry_run, keys)
      end)
    end)
  end

  defp precompute_clip_keys(story, record, chapters, opts) do
    entries =
      for {chapter, chapter_idx} <- Enum.with_index(chapters),
          {sentence, sentence_idx} <-
            chapter.sentences |> Kernel.||([]) |> Enum.sort_by(& &1.position) |> Enum.with_index() do
        {sentence, planned_clip_key(story, record, chapter_idx, sentence_idx, sentence, opts)}
      end

    owners =
      Enum.reduce(entries, %{}, fn {sentence, planned}, acc ->
        acc =
          case normalize_key(sentence.english_audio_url) do
            nil -> acc
            existing -> add_key_owner(acc, existing, sentence.id)
          end

        add_key_owner(acc, planned, sentence.id)
      end)

    reserved = owners |> Map.keys() |> MapSet.new()

    {keys, _reserved} =
      Enum.reduce(entries, {%{}, reserved}, fn {sentence, planned}, {keys, reserved} ->
        cond do
          normalize_key(sentence.english_audio_url) != nil ->
            {Map.put(keys, sentence.id, normalize_key(sentence.english_audio_url)), reserved}

          not synthesizable?(sentence) ->
            {keys, reserved}

          true ->
            owner_ids = Map.get(owners, planned, MapSet.new())

            key =
              if MapSet.size(owner_ids) <= 1 and not db_key_taken?(planned, sentence.id) do
                planned
              else
                collision_free_key(planned, sentence.id, reserved)
              end

            {Map.put(keys, sentence.id, key), MapSet.put(reserved, key)}
        end
      end)

    keys
  end

  defp add_key_owner(owners, key, sentence_id) do
    Map.update(owners, key, MapSet.new([sentence_id]), &MapSet.put(&1, sentence_id))
  end

  defp planned_clip_key(story, record, chapter_idx, sentence_idx, sentence, opts) do
    case normalize_key(sentence.audio_url) do
      url when is_binary(url) ->
        if String.ends_with?(url, ".mp3") do
          String.replace_suffix(url, ".mp3", "-en.mp3")
        else
          fallback_english_key(story, record, chapter_idx, sentence_idx, opts)
        end

      _ ->
        fallback_english_key(story, record, chapter_idx, sentence_idx, opts)
    end
  end

  defp collision_free_key(primary, sentence_id, reserved) do
    base = String.replace_suffix(primary, ".mp3", "")

    Enum.find_value(Stream.iterate(0, &(&1 + 1)), fn attempt ->
      suffix =
        case attempt do
          0 -> "s#{sentence_id}"
          n -> "s#{sentence_id}-#{n}"
        end

      candidate = "#{base}-#{suffix}.mp3"

      if MapSet.member?(reserved, candidate) or db_key_taken?(candidate, sentence_id) do
        nil
      else
        candidate
      end
    end)
  end

  defp db_key_taken?(key, sentence_id) do
    Repo.exists?(
      from sentence in Sentence,
        where: sentence.english_audio_url == ^key and sentence.id != ^sentence_id
    )
  end

  defp normalize_key(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_key(_value), do: nil

  defp synthesizable?(sentence) do
    english_text = sentence.en_text || ""
    is_binary(english_text) and String.trim(english_text) != ""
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

  defp process_sentence(story, sentence, acc, opts, dry_run, keys) do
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
        planned_key = Map.fetch!(keys, sentence.id)

        synthesize_and_store(acc, story, sentence, String.trim(english_text), planned_key, opts)
    end
  end

  defp synthesize_and_store(acc, story, sentence, english_text, planned_key, opts) do
    key = safe_upload_key(planned_key, sentence)

    speech_opts =
      opts
      |> Keyword.take([:adapter, :script, :python, :backend, :timeout, :check_env])
      |> Keyword.put(:english_voice, voice(opts))
      |> Keyword.put(:voice, voice(opts))

    with {:ok, result} <- Speech.synthesize(english_text, speech_opts),
         {:ok, _key} <- Storage.put(key, result.audio, "audio/mpeg") do
      case publish_english_audio(sentence, key) do
        :published ->
          %{acc | backfilled: acc.backfilled + 1}

        :already_published ->
          cleanup_unreferenced_key(key)
          %{acc | skipped: acc.skipped + 1}

        {:error, reason} ->
          cleanup_unreferenced_key(key)

          %{
            acc
            | failed: [
                %{story_id: story.id, sentence_id: sentence.id, reason: reason} | acc.failed
              ]
          }
      end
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

  defp safe_upload_key(key, sentence) do
    if db_key_taken?(key, sentence.id) do
      collision_free_key(key, sentence.id, MapSet.new([key]))
    else
      key
    end
  end

  defp publish_english_audio(sentence, key) do
    {count, _} =
      Repo.update_all(
        from(s in Sentence,
          where:
            s.id == ^sentence.id and
              (is_nil(s.english_audio_url) or s.english_audio_url == "")
        ),
        set: [english_audio_url: key]
      )

    case count do
      1 ->
        :published

      0 ->
        case Repo.get(Sentence, sentence.id) do
          %{english_audio_url: url} when is_binary(url) ->
            if String.trim(url) == "", do: {:error, :update_failed}, else: :already_published

          _ ->
            {:error, :update_failed}
        end
    end
  end

  defp cleanup_unreferenced_key(key) do
    referenced? =
      Repo.exists?(from sentence in Sentence, where: sentence.english_audio_url == ^key)

    unless referenced? do
      _ = Storage.delete(key)
    end

    :ok
  rescue
    _ -> :ok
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
