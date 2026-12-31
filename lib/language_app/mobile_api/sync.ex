defmodule LanguageApp.MobileAPI.Sync do
  @moduledoc """
  Transactional implementation of `POST /api/v1/sync`.

  The mobile app sends a full local-first snapshot. Word/story progress and
  tags (also accepted under the legacy `categories` key) are upserted with
  last-write-wins semantics (rows absent from the payload are preserved);
  listening misses are a snapshot that is only destructively applied (deleting
  absent rows / clearing) when `baseRevision` matches the current durable
  revision. Omitted/null listening misses are a no-op. Invalid/unknown rows are
  skipped rather than failing the whole sync.
  """

  import Ecto.Query

  alias LanguageApp.Content.WordLookup
  alias LanguageApp.Library

  alias LanguageApp.Library.{
    Chapter,
    Sentence,
    Story,
    ListeningMisses,
    UserListeningMiss,
    UserStoryProgress
  }

  alias LanguageApp.MobileAPI.{ContentIds, SyncRevision}
  alias LanguageApp.Repo
  alias LanguageApp.Settings.UserSettings
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.{UserWordProgress, WordTag}
  alias LanguageAppWeb.MobileJSON

  @doc """
  Applies a sync payload for `user_id`.

  Returns `{:ok, %{revision, applied, serverState}}` or
  `{:error, {:invalid_payload, fields}}`.
  """
  @spec apply(integer(), map()) :: {:ok, map()} | {:error, {:invalid_payload, map()}}
  def apply(user_id, payload) when is_integer(user_id) and is_map(payload) do
    case validate_payload(payload) do
      {:error, errors} ->
        {:error, {:invalid_payload, errors}}

      {:ok, data} ->
        result =
          Repo.transaction(fn ->
            current_revision = SyncRevision.current(user_id)

            destructive_authorized? =
              is_integer(data.base_revision) and data.base_revision > 0 and
                data.base_revision == current_revision

            settings_applied =
              apply_settings(user_id, if(data.settings_present?, do: data.settings, else: nil))

            {tags_applied, tag_map} =
              upsert_tags(user_id, data.tags)

            words_applied = upsert_word_progress(user_id, data.word_progress, tag_map)
            stories_applied = upsert_story_progress(user_id, data.story_progress)

            {misses_applied, listening_changed?} =
              if data.listening_misses_present? do
                replace_listening_misses(
                  user_id,
                  data.listening_misses,
                  destructive_authorized?
                )
              else
                {0, false}
              end

            applied =
              settings_applied + tags_applied + words_applied + stories_applied +
                misses_applied

            if applied > 0 or listening_changed? do
              SyncRevision.bump(user_id)
            end

            revision = MobileJSON.revision(user_id)

            %{
              revision: revision,
              applied: applied,
              serverState: MobileJSON.sync_state(user_id, revision: revision)
            }
          end)

        case result do
          {:ok, state} ->
            _ = WordLookup.enqueue_for_user(user_id)
            {:ok, state}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  def apply(_user_id, _payload) do
    {:error, {:invalid_payload, %{"body" => ["must be a JSON object"]}}}
  end

  ## Payload validation

  defp validate_payload(payload) do
    cond do
      Map.has_key?(payload, "_json") and not is_map(Map.get(payload, "_json")) ->
        {:error, %{"body" => ["must be a JSON object"]}}

      true ->
        checks = [
          {"settings", :map},
          {"wordProgress", :list},
          {"tags", :list},
          {"categories", :list},
          {"storyProgress", :list},
          {"listeningMisses", :list}
        ]

        errors =
          Enum.reduce(checks, %{}, fn {key, type}, errors ->
            case Map.fetch(payload, key) do
              :error ->
                errors

              {:ok, nil} ->
                errors

              {:ok, value} ->
                if type?(value, type) do
                  errors
                else
                  Map.put(errors, key, [type_message(type)])
                end
            end
          end)

        if errors == %{} do
          listening_misses_value = Map.get(payload, "listeningMisses")

          {:ok,
           %{
             settings: Map.get(payload, "settings"),
             settings_present?: is_map(Map.get(payload, "settings")),
             word_progress: Map.get(payload, "wordProgress") || [],
             tags: Map.get(payload, "tags") || Map.get(payload, "categories") || [],
             story_progress: Map.get(payload, "storyProgress") || [],
             listening_misses: listening_misses_value || [],
             listening_misses_present?:
               Map.has_key?(payload, "listeningMisses") and not is_nil(listening_misses_value),
             base_revision: parse_base_revision(Map.get(payload, "baseRevision"))
           }}
        else
          {:error, errors}
        end
    end
  end

  defp parse_base_revision(value) when is_integer(value) and value >= 0, do: value
  defp parse_base_revision(_value), do: nil

  defp type?(value, :map), do: is_map(value)
  defp type?(value, :list), do: is_list(value)
  defp type_message(:map), do: "must be an object"
  defp type_message(:list), do: "must be a list"

  ## Settings

  defp apply_settings(_user_id, nil), do: 0

  defp apply_settings(user_id, settings_map) when is_map(settings_map) do
    attrs = valid_settings_attrs(settings_map)
    existing = Repo.get_by(UserSettings, user_id: user_id) || %UserSettings{user_id: user_id}

    case existing |> UserSettings.changeset(attrs) |> Repo.insert_or_update() do
      {:ok, _row} -> 1
      {:error, _changeset} -> 0
    end
  end

  defp valid_settings_attrs(settings_map) do
    [
      {"pinyinMode", :pinyin_mode, :enum, {UserSettings, :pinyin_modes}},
      {"showEnglish", :show_english, :boolean, nil},
      {"toneColors", :tone_colors, :boolean, nil},
      {"theme", :theme, :enum, {UserSettings, :themes}},
      {"fontSize", :font_size, :enum, {UserSettings, :font_sizes}},
      {"playbackSpeed", :playback_speed, :number, {0.25, 3.0, :exclusive_min}},
      {"autoScroll", :auto_scroll, :boolean, nil},
      {"continuousReading", :continuous_reading, :boolean, nil},
      {"flashcardMode", :flashcard_mode, :enum, {UserSettings, :flashcard_modes}},
      {"shadowReading", :shadow_reading, :boolean, nil},
      {"shadowPauseSeconds", :shadow_pause_seconds, :number, {1.0, 30.0, :inclusive_min}},
      {"repeatSentence", :repeat_sentence, :boolean, nil},
      {"repeatPauseSeconds", :repeat_pause_seconds, :number, {1.0, 30.0, :inclusive_min}}
    ]
    |> Enum.reduce(%{}, fn {camel, snake, kind, spec}, acc ->
      case fetch_setting(settings_map, camel, snake) do
        {:ok, value} ->
          case validate_setting(kind, spec, value) do
            {:ok, valid} -> Map.put(acc, snake, valid)
            :error -> acc
          end

        :missing ->
          acc
      end
    end)
  end

  defp fetch_setting(map, camel, snake) do
    cond do
      Map.has_key?(map, camel) -> {:ok, Map.get(map, camel)}
      Map.has_key?(map, snake) -> {:ok, Map.get(map, snake)}
      to_string(snake) |> then(&Map.has_key?(map, &1)) -> {:ok, Map.get(map, to_string(snake))}
      true -> :missing
    end
  end

  defp validate_setting(:boolean, _spec, value) when is_boolean(value), do: {:ok, value}
  defp validate_setting(:boolean, _spec, _value), do: :error

  defp validate_setting(:enum, {module, fun}, value) when is_binary(value) do
    if value in apply(module, fun, []), do: {:ok, value}, else: :error
  end

  defp validate_setting(:enum, _spec, _value), do: :error

  defp validate_setting(:number, {min, max, kind}, value) when is_number(value) do
    min_ok = if kind == :exclusive_min, do: value > min, else: value >= min

    if min_ok and value <= max do
      {:ok, value * 1.0}
    else
      :error
    end
  end

  defp validate_setting(:number, _spec, _value), do: :error

  ## Tags

  defp upsert_tags(_user_id, []), do: {0, %{}}

  defp upsert_tags(user_id, tags) do
    {applied, client_map} =
      Enum.reduce(tags, {0, %{}}, fn raw, {count, map} ->
        with true <- is_map(raw),
             name when is_binary(name) <- Map.get(raw, "name"),
             trimmed = String.trim(name),
             true <- trimmed != "" and String.length(trimmed) <= 40 do
          case apply_sync_tag(user_id, trimmed, raw, map) do
            {:applied, map} -> {count + 1, map}
            {:skipped, map} -> {count, map}
            :skip -> {count, map}
          end
        else
          _ -> {count, map}
        end
      end)

    {applied, client_map}
  end

  defp apply_sync_tag(user_id, name, raw, map) do
    case Vocabulary.resolve_tag_tombstone(user_id, name, tag_snapshot_time(raw)) do
      %{replacement_tag_id: replacement_id} ->
        {:skipped, put_client_tag(map, raw, replacement_id)}

      nil ->
        create_sync_tag(user_id, name, raw, map)
    end
  end

  defp create_sync_tag(user_id, name, raw, map) do
    case Vocabulary.get_or_create_tag(user_id, name) do
      {:ok, tag} -> {:applied, put_client_tag(map, raw, tag.id)}
      _ -> :skip
    end
  end

  defp put_client_tag(map, raw, tag_id) do
    case Map.get(raw, "id") do
      id when is_integer(id) -> Map.put(map, id, tag_id)
      _ -> map
    end
  end

  defp tag_snapshot_time(raw) do
    [Map.get(raw, "updatedAt"), Map.get(raw, "createdAt")]
    |> Enum.find_value(fn value ->
      case parse_category_datetime(value) do
        {:ok, %DateTime{} = dt} -> dt
        _ -> nil
      end
    end)
  end

  defp parse_category_datetime(%DateTime{} = dt), do: {:ok, dt}

  defp parse_category_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(String.trim(value)) do
      {:ok, %DateTime{} = dt, _offset} -> {:ok, dt}
      _ -> :error
    end
  end

  defp parse_category_datetime(_), do: :error

  ## Word progress

  defp upsert_word_progress(user_id, rows, tag_map) when is_list(rows) do
    Enum.reduce(rows, 0, fn row, applied ->
      case safe_apply(fn -> apply_word_progress(user_id, row, tag_map) end) do
        :ok -> applied + 1
        :skip -> applied
      end
    end)
  end

  defp apply_word_progress(user_id, row, tag_map) when is_map(row) do
    with {:ok, db_entry} <- translate_dictionary_entry(Map.get(row, "dictionaryEntryId")),
         existing <-
           Repo.get_by(UserWordProgress, user_id: user_id, dictionary_entry_id: db_entry.id),
         current_tag_ids = existing_progress_tag_ids(existing),
         {:ok, client_updated_at} <- client_updated_at(row),
         false <- stale_against_existing?(existing, client_updated_at),
         {:ok, attrs, tags_value} <-
           word_attrs(row, tag_map, client_updated_at, user_id, current_tag_ids) do
      base =
        existing ||
          %UserWordProgress{user_id: user_id, dictionary_entry_id: db_entry.id}

      changeset = UserWordProgress.changeset(base, attrs)

      if changeset.valid? do
        case Repo.insert_or_update(changeset) do
          {:ok, _progress} ->
            apply_synced_word_tags(user_id, db_entry.id, tags_value)

          {:error, _changeset} ->
            :skip
        end
      else
        :skip
      end
    else
      _ -> :skip
    end
  end

  defp apply_word_progress(_user_id, _row, _tag_map), do: :skip

  defp apply_synced_word_tags(_user_id, _entry_id, :absent), do: :ok

  defp apply_synced_word_tags(user_id, entry_id, {:set, tag_ids}) do
    case Vocabulary.set_word_tags(user_id, entry_id, tag_ids,
           touch_progress: false,
           bump_revision: false
         ) do
      {:ok, _progress} -> :ok
      {:error, _reason} -> :skip
    end
  end

  defp translate_dictionary_entry(id) when is_integer(id),
    do: ContentIds.mobile_dict_to_db_entry(id)

  defp translate_dictionary_entry(_id), do: :error

  defp existing_progress_tag_ids(nil), do: []

  defp existing_progress_tag_ids(%UserWordProgress{id: id}) when is_integer(id) do
    Repo.all(
      from wt in WordTag,
        where: wt.user_word_progress_id == ^id,
        select: wt.tag_id
    )
  end

  defp word_attrs(row, tag_map, client_updated_at, user_id, current_tag_ids) do
    with {:ok, attrs} <- word_castable_attrs(row),
         {:ok, updated_attrs} <- word_reference_attrs(row, attrs),
         {:ok, tags_value} <- word_tag_value(row, tag_map, user_id, current_tag_ids) do
      updated_attrs = put_client_updated_at(updated_attrs, client_updated_at)
      {:ok, updated_attrs, tags_value}
    end
  end

  defp word_castable_attrs(row) do
    Enum.reduce_while(
      [
        {"status", :status, :raw},
        {"dueAt", :due_at, :datetime},
        {"intervalDays", :interval_days, :raw},
        {"easeFactor", :ease_factor, :raw},
        {"reps", :reps, :raw},
        {"lapses", :lapses, :raw},
        {"knownStreak", :known_streak, :raw},
        {"lastReviewedAt", :last_reviewed_at, :datetime}
      ],
      {:ok, %{}},
      fn {key, field, kind}, {:ok, attrs} ->
        case Map.fetch(row, key) do
          :error ->
            {:cont, {:ok, attrs}}

          {:ok, value} ->
            case cast_word_value(kind, value) do
              {:ok, cast} -> {:cont, {:ok, Map.put(attrs, field, cast)}}
              :error -> {:halt, :error}
            end
        end
      end
    )
  end

  defp cast_word_value(:raw, value), do: {:ok, value}
  defp cast_word_value(:datetime, nil), do: {:ok, nil}

  defp cast_word_value(:datetime, value) when is_binary(value) do
    case parse_datetime(value) do
      {:ok, dt} -> {:ok, dt}
      :error -> :error
    end
  end

  defp cast_word_value(:datetime, _value), do: :error

  defp word_reference_attrs(row, attrs) do
    case Map.fetch(row, "referenceSentenceId") do
      :error ->
        {:ok, attrs}

      {:ok, nil} ->
        {:ok, Map.put(attrs, :reference_sentence_id, nil)}

      {:ok, mobile_id} when is_integer(mobile_id) ->
        case ContentIds.mobile_sentence_to_db_sentence(mobile_id) do
          {:ok, sentence} -> {:ok, Map.put(attrs, :reference_sentence_id, sentence.id)}
          :error -> :error
        end

      {:ok, _invalid} ->
        :error
    end
  end

  defp word_tag_value(row, tag_map, user_id, current_tag_ids) do
    case Map.fetch(row, "tagIds") do
      {:ok, nil} ->
        {:ok, :absent}

      {:ok, ids} when is_list(ids) ->
        mapped =
          ids
          |> Enum.map(fn
            id when is_integer(id) -> resolve_client_tag_id(tag_map, user_id, id)
            _ -> nil
          end)
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()

        {:ok, {:set, mapped}}

      {:ok, _invalid} ->
        :error

      :error ->
        legacy_category_value(row, tag_map, user_id, current_tag_ids)
    end
  end

  defp legacy_category_value(row, tag_map, user_id, current_tag_ids) do
    case Map.fetch(row, "categoryId") do
      :error ->
        {:ok, :absent}

      {:ok, nil} ->
        {:ok, {:set, []}}

      {:ok, client_id} when is_integer(client_id) ->
        case resolve_client_tag_id(tag_map, user_id, client_id) do
          nil ->
            # A deleted/unknown legacy category reference must not clear
            # surviving tags.
            {:ok, :absent}

          server_id ->
            sorted_current = Enum.sort(current_tag_ids)

            cond do
              server_id in sorted_current ->
                # Echoing any already-attached tag (including the primary
                # lowest-id tag) must not drop other tags. This also makes
                # retrying a legacy category change idempotent.
                {:ok, :absent}

              sorted_current == [] ->
                {:ok, {:set, [server_id]}}

              true ->
                # A deliberate legacy category change replaces the primary
                # (lowest-id) tag once while keeping the word's other tags.
                remaining = List.delete(sorted_current, List.first(sorted_current))
                {:ok, {:set, Enum.uniq([server_id | remaining])}}
            end
        end

      {:ok, _invalid} ->
        :error
    end
  end

  defp resolve_client_tag_id(tag_map, user_id, client_id) do
    case Map.fetch(tag_map, client_id) do
      {:ok, mapped} ->
        mapped

      :error ->
        case Vocabulary.get_tag(user_id, client_id) do
          %{id: id} -> id
          nil -> nil
        end
    end
  end

  ## Story progress

  defp upsert_story_progress(user_id, rows) when is_list(rows) do
    Enum.reduce(rows, 0, fn row, applied ->
      case safe_apply(fn -> apply_story_progress(user_id, row) end) do
        :ok -> applied + 1
        :skip -> applied
      end
    end)
  end

  defp apply_story_progress(user_id, row) when is_map(row) do
    with {:ok, story} <- ContentIds.mobile_story_to_db_story(Map.get(row, "storyId")),
         existing <- Repo.get_by(UserStoryProgress, user_id: user_id, story_id: story.id),
         {:ok, client_updated_at} <- client_updated_at(row),
         false <- stale_against_existing?(existing, client_updated_at),
         {:ok, attrs} <- story_attrs(row, story, existing, client_updated_at) do
      case Library.update_user_story_progress(user_id, story.id, attrs) do
        {:ok, _progress} -> :ok
        {:error, _changeset} -> :skip
      end
    else
      _ -> :skip
    end
  end

  defp apply_story_progress(_user_id, _row), do: :skip

  defp story_attrs(row, story, existing, client_updated_at) do
    with {:ok, attrs} <- story_ref_attrs(row, story, %{}),
         {:ok, attrs} <- story_value_attrs(row, attrs),
         {:ok, attrs} <- story_datetime_attrs(row, attrs, existing) do
      {:ok, put_client_updated_at(attrs, client_updated_at)}
    end
  end

  defp story_ref_attrs(row, story, attrs) do
    chapter_attrs =
      case Map.fetch(row, "chapterId") do
        :error ->
          {:ok, attrs}

        {:ok, value} ->
          {:ok, Map.put(attrs, :chapter_id, translate_chapter_for_story(value, story))}
      end

    with {:ok, attrs} <- chapter_attrs do
      case Map.fetch(row, "sentenceId") do
        :error ->
          {:ok, attrs}

        {:ok, value} ->
          {:ok, Map.put(attrs, :sentence_id, translate_sentence_for_story(value, story))}
      end
    end
  end

  defp translate_chapter_for_story(nil, _story), do: nil

  defp translate_chapter_for_story(id, story) when is_integer(id) do
    case ContentIds.mobile_chapter_to_db_chapter(id) do
      {:ok, %Chapter{story_id: story_id} = chapter} when story_id == story.id -> chapter.id
      _ -> nil
    end
  end

  defp translate_chapter_for_story(_id, _story), do: nil

  defp translate_sentence_for_story(nil, _story), do: nil

  defp translate_sentence_for_story(id, story) when is_integer(id) do
    case ContentIds.mobile_sentence_to_db_sentence(id) do
      {:ok, %Sentence{chapter_id: chapter_id} = sentence} ->
        case Repo.get(Chapter, chapter_id) do
          %Chapter{story_id: story_id} when story_id == story.id -> sentence.id
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp translate_sentence_for_story(_id, _story), do: nil

  defp story_value_attrs(row, attrs) do
    with {:ok, attrs} <- story_percent_attrs(row, attrs) do
      case Map.fetch(row, "completedAt") do
        :error ->
          {:ok, attrs}

        {:ok, nil} ->
          {:ok, Map.put(attrs, :completed_at, nil)}

        {:ok, value} when is_binary(value) ->
          case parse_datetime(value) do
            {:ok, dt} -> {:ok, Map.put(attrs, :completed_at, dt)}
            :error -> :error
          end

        {:ok, _invalid} ->
          :error
      end
    end
  end

  defp story_percent_attrs(row, attrs) do
    case Map.fetch(row, "percentComplete") do
      :error ->
        {:ok, attrs}

      {:ok, value} when is_number(value) and value >= 0 and value <= 100 ->
        {:ok, Map.put(attrs, :percent_complete, value * 1.0)}

      {:ok, _invalid} ->
        :error
    end
  end

  defp story_datetime_attrs(row, attrs, existing) do
    case Map.fetch(row, "lastReadAt") do
      :error ->
        if existing do
          {:ok, Map.put(attrs, :last_read_at, existing.last_read_at)}
        else
          {:ok, attrs}
        end

      {:ok, nil} ->
        {:ok, Map.put(attrs, :last_read_at, nil)}

      {:ok, value} when is_binary(value) ->
        case parse_datetime(value) do
          {:ok, dt} -> {:ok, Map.put(attrs, :last_read_at, dt)}
          :error -> :error
        end

      {:ok, _invalid} ->
        :error
    end
  end

  ## Listening misses (revision-gated snapshot with durable ordering)

  defp replace_listening_misses(user_id, rows, destructive_authorized?)
       when is_list(rows) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    language = ContentIds.current_language()
    global_clear = SyncRevision.listening_cleared_at(user_id, language)

    {applied, keep} =
      Enum.reduce(rows, {0, MapSet.new()}, fn row, {count, keep} ->
        case resolve_listening_sentence(row) do
          {:ok, sentence_id} ->
            keep = MapSet.put(keep, sentence_id)

            case safe_apply(fn ->
                   apply_listening_miss(user_id, sentence_id, row, global_clear)
                 end) do
              :ok -> {count + 1, keep}
              :skip -> {count, keep}
            end

          :skip ->
            {count, keep}
        end
      end)

    destructive_changed? =
      if destructive_authorized? and (rows == [] or MapSet.size(keep) > 0) do
        apply_destructive_listening_snapshot(user_id, language, rows, keep, now)
      else
        false
      end

    {applied, destructive_changed? or applied > 0}
  end

  defp resolve_listening_sentence(row) when is_map(row) do
    with mobile_id when is_integer(mobile_id) <- Map.get(row, "sentenceId"),
         {:ok, %Sentence{id: sentence_id}} <- ContentIds.db_sentence_id(mobile_id) do
      {:ok, sentence_id}
    else
      _ -> :skip
    end
  end

  defp resolve_listening_sentence(_row), do: :skip

  defp apply_listening_miss(user_id, sentence_id, row, global_clear) do
    with {:ok, attrs} <- listening_miss_attrs(row),
         existing <- Repo.get_by(UserListeningMiss, user_id: user_id, sentence_id: sentence_id),
         incoming_time <- Map.get(attrs, :last_missed_at),
         cutoff <- listening_clear_cutoff(user_id, sentence_id, global_clear),
         false <- cleared_by_cutoff?(incoming_time, cutoff),
         false <- miss_lww_stale?(existing, incoming_time) do
      base = existing || %UserListeningMiss{user_id: user_id, sentence_id: sentence_id}
      changeset = UserListeningMiss.changeset(base, attrs)

      if changeset.valid? do
        case Repo.insert_or_update(changeset) do
          {:ok, _miss} ->
            ListeningMisses.delete_tombstone(user_id, sentence_id)
            :ok

          {:error, _changeset} ->
            :skip
        end
      else
        :skip
      end
    else
      _ -> :skip
    end
  end

  defp listening_clear_cutoff(user_id, sentence_id, global_clear) do
    latest_cutoff(global_clear, ListeningMisses.tombstone_cleared_at(user_id, sentence_id))
  end

  defp latest_cutoff(nil, tombstone), do: tombstone
  defp latest_cutoff(global_clear, nil), do: global_clear

  defp latest_cutoff(%DateTime{} = global_clear, %DateTime{} = tombstone) do
    if DateTime.compare(tombstone, global_clear) == :gt, do: tombstone, else: global_clear
  end

  defp cleared_by_cutoff?(_incoming, nil), do: false
  defp cleared_by_cutoff?(nil, %DateTime{}), do: true

  defp cleared_by_cutoff?(%DateTime{} = incoming, %DateTime{} = cutoff) do
    DateTime.compare(incoming, cutoff) == :lt
  end

  defp miss_lww_stale?(%{last_missed_at: %DateTime{} = existing}, %DateTime{} = incoming) do
    DateTime.compare(incoming, existing) == :lt
  end

  defp miss_lww_stale?(_existing, _incoming), do: false

  defp apply_destructive_listening_snapshot(user_id, language, rows, keep, now) do
    existing_ids =
      Repo.all(
        from m in UserListeningMiss,
          join: s in Sentence,
          on: s.id == m.sentence_id,
          join: c in Chapter,
          on: c.id == s.chapter_id,
          join: st in Story,
          on: st.id == c.story_id,
          where: m.user_id == ^user_id and st.language_code == ^language,
          select: m.sentence_id
      )

    stale_ids = Enum.reject(existing_ids, &MapSet.member?(keep, &1))

    Enum.each(stale_ids, fn sentence_id ->
      ListeningMisses.put_tombstone(user_id, sentence_id, now)

      Repo.delete_all(
        from m in UserListeningMiss,
          where: m.user_id == ^user_id and m.sentence_id == ^sentence_id
      )
    end)

    if rows == [] do
      SyncRevision.put_listening_cleared_at(user_id, language, now)
    end

    stale_ids != [] or rows == []
  end

  defp listening_miss_attrs(row) do
    with {:ok, attrs} <- listening_miss_count(row, %{}),
         {:ok, attrs} <- listening_miss_score(row, attrs),
         {:ok, attrs} <- listening_miss_time(row, attrs) do
      {:ok, attrs}
    end
  end

  defp listening_miss_count(row, attrs) do
    case Map.fetch(row, "missCount") do
      :error ->
        {:ok, Map.put(attrs, :miss_count, 1)}

      {:ok, value} when is_integer(value) and value >= 1 ->
        {:ok, Map.put(attrs, :miss_count, value)}

      {:ok, _invalid} ->
        :error
    end
  end

  defp listening_miss_score(row, attrs) do
    case Map.fetch(row, "lastScore") do
      :error ->
        {:ok, attrs}

      {:ok, nil} ->
        {:ok, Map.put(attrs, :last_score, nil)}

      {:ok, value} when is_integer(value) and value >= 0 and value <= 100 ->
        {:ok, Map.put(attrs, :last_score, value)}

      {:ok, _invalid} ->
        :error
    end
  end

  defp listening_miss_time(row, attrs) do
    case Map.fetch(row, "lastMissedAt") do
      {:ok, value} when is_binary(value) ->
        case parse_datetime(value) do
          {:ok, %DateTime{} = dt} -> {:ok, Map.put(attrs, :last_missed_at, dt)}
          _ -> :error
        end

      _missing_or_invalid ->
        :error
    end
  end

  ## Shared helpers

  defp safe_apply(fun) do
    fun.()
  rescue
    _error in [
      Ecto.ConstraintError,
      Ecto.InvalidChangesetError,
      Ecto.Query.CastError,
      ArgumentError,
      DBConnection.ConnectionError
    ] ->
      :skip
  end

  defp client_updated_at(row) do
    case Map.fetch(row, "updatedAt") do
      :error -> {:ok, nil}
      {:ok, nil} -> {:ok, nil}
      {:ok, value} when is_binary(value) -> parse_datetime(value)
      {:ok, _invalid} -> :error
    end
  end

  defp stale_against_existing?(nil, _incoming), do: false
  defp stale_against_existing?(_existing, nil), do: false

  defp stale_against_existing?(%{client_updated_at: client, updated_at: server}, incoming) do
    case client || server do
      %DateTime{} = existing -> DateTime.compare(incoming, existing) == :lt
      _ -> false
    end
  end

  defp put_client_updated_at(attrs, nil), do: attrs
  defp put_client_updated_at(attrs, %DateTime{} = ts), do: Map.put(attrs, :client_updated_at, ts)

  defp parse_datetime(nil), do: {:ok, nil}
  defp parse_datetime(%DateTime{} = dt), do: {:ok, DateTime.truncate(dt, :second)}

  defp parse_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} -> {:ok, DateTime.truncate(dt, :second)}
      _ -> :error
    end
  end

  defp parse_datetime(_), do: {:error, :invalid}
end
