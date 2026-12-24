defmodule LanguageApp.MobileAPI.Sync do
  @moduledoc """
  Transactional implementation of `POST /api/v1/sync`.

  The mobile app sends a full local-first snapshot. Word/story progress and
  categories are upserted with last-write-wins semantics (rows absent from the
  payload are preserved); listening misses are an authoritative snapshot
  (absent rows are deleted; an empty list clears all). Invalid/unknown rows are
  skipped rather than failing the whole sync.
  """

  import Ecto.Query

  alias LanguageApp.Library
  alias LanguageApp.Library.{Chapter, Sentence, UserListeningMiss, UserStoryProgress}
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Repo
  alias LanguageApp.Settings.UserSettings
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.UserWordProgress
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
            settings_applied =
              apply_settings(user_id, if(data.settings_present?, do: data.settings, else: nil))

            {categories_applied, category_map} =
              upsert_categories(user_id, data.categories)

            words_applied = upsert_word_progress(user_id, data.word_progress, category_map)
            stories_applied = upsert_story_progress(user_id, data.story_progress)

            misses_applied =
              replace_listening_misses(user_id, data.listening_misses)

            applied =
              settings_applied + categories_applied + words_applied + stories_applied +
                misses_applied

            revision = MobileJSON.revision(user_id)

            %{
              revision: revision,
              applied: applied,
              serverState: MobileJSON.sync_state(user_id, revision: revision)
            }
          end)

        case result do
          {:ok, state} -> {:ok, state}
          {:error, reason} -> {:error, reason}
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
          {:ok,
           %{
             settings: Map.get(payload, "settings"),
             settings_present?: is_map(Map.get(payload, "settings")),
             word_progress: Map.get(payload, "wordProgress") || [],
             categories: Map.get(payload, "categories") || [],
             story_progress: Map.get(payload, "storyProgress") || [],
             listening_misses: Map.get(payload, "listeningMisses") || []
           }}
        else
          {:error, errors}
        end
    end
  end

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

  ## Categories

  defp upsert_categories(_user_id, []), do: {0, %{}}

  defp upsert_categories(user_id, categories) do
    {applied, client_map} =
      Enum.reduce(categories, {0, %{}}, fn raw, {count, map} ->
        with true <- is_map(raw),
             name when is_binary(name) <- Map.get(raw, "name"),
             trimmed = String.trim(name),
             true <- trimmed != "" and String.length(trimmed) <= 40,
             {:ok, category} <- Vocabulary.get_or_create_category(user_id, trimmed) do
          map =
            case Map.get(raw, "id") do
              id when is_integer(id) -> Map.put(map, id, category.id)
              _ -> map
            end

          {count + 1, map}
        else
          _ -> {count, map}
        end
      end)

    {applied, client_map}
  end

  ## Word progress

  defp upsert_word_progress(user_id, rows, category_map) when is_list(rows) do
    Enum.reduce(rows, 0, fn row, applied ->
      case apply_word_progress(user_id, row, category_map) do
        :ok -> applied + 1
        :skip -> applied
      end
    end)
  end

  defp apply_word_progress(user_id, row, category_map) when is_map(row) do
    with {:ok, db_entry} <- translate_dictionary_entry(Map.get(row, "dictionaryEntryId")),
         existing <-
           Repo.get_by(UserWordProgress, user_id: user_id, dictionary_entry_id: db_entry.id),
         false <- lww_stale?(existing, row, "updatedAt"),
         {:ok, attrs, category_value} <- word_attrs(row, category_map) do
      base =
        existing ||
          %UserWordProgress{user_id: user_id, dictionary_entry_id: db_entry.id}

      changeset = UserWordProgress.changeset(base, attrs)

      changeset =
        case category_value do
          :absent -> changeset
          value -> Ecto.Changeset.put_change(changeset, :category_id, value)
        end

      if changeset.valid? do
        case Repo.insert_or_update(changeset) do
          {:ok, _progress} -> :ok
          {:error, _changeset} -> :skip
        end
      else
        :skip
      end
    else
      _ -> :skip
    end
  end

  defp apply_word_progress(_user_id, _row, _category_map), do: :skip

  defp translate_dictionary_entry(id) when is_integer(id),
    do: ContentIds.mobile_dict_to_db_entry(id)

  defp translate_dictionary_entry(_id), do: :error

  defp word_attrs(row, category_map) do
    with {:ok, attrs} <- word_castable_attrs(row),
         {:ok, updated_attrs} <- word_reference_attrs(row, attrs),
         {:ok, category_value} <- word_category_value(row, category_map) do
      {:ok, updated_attrs, category_value}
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

  defp word_category_value(row, category_map) do
    case Map.fetch(row, "categoryId") do
      :error ->
        {:ok, :absent}

      {:ok, nil} ->
        {:ok, nil}

      {:ok, client_id} when is_integer(client_id) ->
        {:ok, Map.get(category_map, client_id)}

      {:ok, _invalid} ->
        {:ok, nil}
    end
  end

  ## Story progress

  defp upsert_story_progress(user_id, rows) when is_list(rows) do
    Enum.reduce(rows, 0, fn row, applied ->
      case apply_story_progress(user_id, row) do
        :ok -> applied + 1
        :skip -> applied
      end
    end)
  end

  defp apply_story_progress(user_id, row) when is_map(row) do
    with {:ok, story} <- ContentIds.mobile_story_to_db_story(Map.get(row, "storyId")),
         existing <- Repo.get_by(UserStoryProgress, user_id: user_id, story_id: story.id),
         false <- lww_stale?(existing, row, "updatedAt"),
         {:ok, attrs} <- story_attrs(row, story, existing) do
      case Library.update_user_story_progress(user_id, story.id, attrs) do
        {:ok, _progress} -> :ok
        {:error, _changeset} -> :skip
      end
    else
      _ -> :skip
    end
  end

  defp apply_story_progress(_user_id, _row), do: :skip

  defp story_attrs(row, story, existing) do
    with {:ok, attrs} <- story_ref_attrs(row, story, %{}),
         {:ok, attrs} <- story_value_attrs(row, attrs),
         {:ok, attrs} <- story_datetime_attrs(row, attrs, existing) do
      {:ok, attrs}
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
    attrs =
      case Map.fetch(row, "percentComplete") do
        :error -> attrs
        {:ok, value} -> Map.put(attrs, :percent_complete, value)
      end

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

  ## Listening misses (authoritative snapshot)

  defp replace_listening_misses(user_id, rows) when is_list(rows) do
    {applied, desired} =
      Enum.reduce(rows, {0, MapSet.new()}, fn row, {count, desired} ->
        case apply_listening_miss(user_id, row) do
          {:ok, sentence_id} ->
            {count + 1, MapSet.put(desired, sentence_id)}

          :skip ->
            {count, desired}
        end
      end)

    delete_stale_listening_misses(user_id, desired)
    applied
  end

  defp apply_listening_miss(user_id, row) when is_map(row) do
    with mobile_id when is_integer(mobile_id) <- Map.get(row, "sentenceId"),
         {:ok, %Sentence{id: sentence_id}} <- ContentIds.db_sentence_id(mobile_id),
         {:ok, attrs} <- listening_miss_attrs(row) do
      existing =
        Repo.get_by(UserListeningMiss, user_id: user_id, sentence_id: sentence_id) ||
          %UserListeningMiss{user_id: user_id, sentence_id: sentence_id}

      case existing |> UserListeningMiss.changeset(attrs) |> Repo.insert_or_update() do
        {:ok, _miss} -> {:ok, sentence_id}
        {:error, _changeset} -> :skip
      end
    else
      _ -> :skip
    end
  end

  defp apply_listening_miss(_user_id, _row), do: :skip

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
      :error ->
        {:ok, attrs}

      {:ok, nil} ->
        {:ok, Map.put(attrs, :last_missed_at, nil)}

      {:ok, value} when is_binary(value) ->
        case parse_datetime(value) do
          {:ok, dt} -> {:ok, Map.put(attrs, :last_missed_at, dt)}
          :error -> :error
        end

      {:ok, _invalid} ->
        :error
    end
  end

  defp delete_stale_listening_misses(user_id, desired) do
    query = from(m in UserListeningMiss, where: m.user_id == ^user_id)

    if MapSet.size(desired) == 0 do
      Repo.delete_all(query)
    else
      ids = MapSet.to_list(desired)
      Repo.delete_all(where(query, [m], m.sentence_id not in ^ids))
    end
  end

  ## Shared helpers

  defp lww_stale?(nil, _row, _key), do: false

  defp lww_stale?(%{updated_at: %DateTime{} = existing_updated_at}, row, key) do
    case Map.fetch(row, key) do
      {:ok, value} when is_binary(value) ->
        case parse_datetime(value) do
          {:ok, incoming} -> DateTime.compare(incoming, existing_updated_at) == :lt
          :error -> false
        end

      _ ->
        false
    end
  end

  defp lww_stale?(_existing, _row, _key), do: false

  defp parse_datetime(nil), do: {:ok, nil}
  defp parse_datetime(%DateTime{} = dt), do: {:ok, DateTime.truncate(dt, :second)}

  defp parse_datetime(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _offset} -> {:ok, DateTime.truncate(dt, :second)}
      _ -> :error
    end
  end

  defp parse_datetime(_), do: :error
end
