defmodule LanguageAppWeb.MobileJSON do
  @moduledoc """
  Serializers and error helpers for the `/api/v1` mobile JSON API.

  Casing is intentionally mixed to match the mobile client contract:
  user/settings/story/request objects are camelCase, community/sync wrappers
  follow the shapes documented in `docs/MOBILE_API.md`.
  """

  import Ecto.Query
  import Plug.Conn, only: [put_resp_header: 3, put_status: 2, halt: 1]
  import Phoenix.Controller, only: [json: 2]

  alias LanguageApp.Library
  alias LanguageApp.Library.{Chapter, Sentence, Story, UserListeningMiss, UserStoryProgress}
  alias LanguageApp.MobileAPI.SyncRevision
  alias LanguageApp.Practice
  alias LanguageApp.Practice.Attempt
  alias LanguageApp.Repo
  alias LanguageApp.Settings
  alias LanguageApp.Settings.UserSettings
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.{DictionaryEntry, Tag, UserWordProgress}
  alias LanguageApp.CustomStories.Vote
  alias LanguageApp.MobileAPI.ContentIds

  @type conn :: Plug.Conn.t()

  ## Error envelope helpers

  @doc """
  Builds the standard mobile error envelope and halts the connection.

  Options/headers may be passes as a list of `{header, value}` tuples.
  """
  @spec error(conn(), integer() | atom(), String.t(), String.t(), map() | nil, list()) ::
          conn()
  def error(conn, status, code, message, fields \\ nil, headers \\ []) do
    error = %{code: code, message: message}
    error = if is_nil(fields), do: error, else: Map.put(error, :fields, fields)

    conn
    |> put_extra_headers(headers)
    |> put_status(status)
    |> json(%{error: error})
    |> halt()
  end

  @doc """
  Returns a 422 validation error envelope from a changeset or an error map.

  `%{count}`/`%{min}` style interpolation in changeset messages is resolved.
  """
  @spec validation_error(conn(), Ecto.Changeset.t() | map(), String.t()) :: conn()
  def validation_error(conn, changeset_or_fields, message \\ "Validation failed.")

  def validation_error(conn, %Ecto.Changeset{} = changeset, message) do
    error(conn, 422, "validation_error", message, changeset_fields(changeset))
  end

  def validation_error(conn, fields, message) when is_map(fields) do
    error(conn, 422, "validation_error", message, normalize_fields(fields))
  end

  @doc "Turns an Ecto changeset into a string-keyed `%{field => [message]}` map."
  @spec changeset_fields(Ecto.Changeset.t()) :: %{String.t() => [String.t()]}
  def changeset_fields(%Ecto.Changeset{} = changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Regex.replace(~r/%{(\w+)}/, msg, fn _, key ->
        value = Enum.find_value(opts, fn {k, v} -> if to_string(k) == key, do: v end)
        to_string(value || key)
      end)
    end)
    |> normalize_fields()
  end

  @doc "Returns a 404 error envelope."
  @spec not_found(conn(), String.t()) :: conn()
  def not_found(conn, message \\ "Not found.") do
    error(conn, 404, "not_found", message)
  end

  @doc "Returns a 401 error envelope."
  @spec unauthorized(conn(), String.t(), String.t()) :: conn()
  def unauthorized(conn, code \\ "unauthorized", message \\ "Please sign in to continue.") do
    error(conn, 401, code, message)
  end

  @doc "Returns a 429 error envelope with a `Retry-After` header (ceil seconds)."
  @spec rate_limited(conn(), non_neg_integer(), String.t()) :: conn()
  def rate_limited(
        conn,
        retry_after_ms,
        message \\ "Too many attempts. Please try again later."
      ) do
    seconds = max(div(retry_after_ms + 999, 1000), 1)

    error(conn, 429, "rate_limited", message, nil, [{"retry-after", Integer.to_string(seconds)}])
  end

  ## Serializers

  @doc "Serializes a user in the mobile camelCase shape."
  def user(user) do
    %{
      id: user.id,
      username: user.username,
      credits: user.credits,
      termsAcceptedAt: iso8601(user.terms_accepted_at),
      createdAt: iso8601(user.inserted_at)
    }
  end

  @doc "Serializes user settings with the 13 camelCase mobile keys."
  def settings(%UserSettings{} = settings) do
    %{
      pinyinMode: settings.pinyin_mode,
      showEnglish: settings.show_english,
      toneColors: settings.tone_colors,
      theme: settings.theme,
      fontSize: settings.font_size,
      playbackSpeed: settings.playback_speed,
      autoScroll: settings.auto_scroll,
      continuousReading: settings.continuous_reading,
      flashcardMode: settings.flashcard_mode,
      shadowReading: settings.shadow_reading,
      shadowPauseSeconds: settings.shadow_pause_seconds,
      repeatSentence: settings.repeat_sentence,
      repeatPauseSeconds: settings.repeat_pause_seconds
    }
  end

  @doc "Serializes a dictionary entry with its mobile ID and available audio key."
  def dictionary_entry(%DictionaryEntry{} = entry) do
    mobile_id = ContentIds.db_entry_to_mobile_dict_id(entry)

    audio_key =
      if ContentIds.custom_dict_mobile_id?(mobile_id) do
        normalize_audio_key(entry.audio_url)
      else
        ContentIds.word_audio_key(entry.simplified, entry.pinyin)
      end

    %{
      id: mobile_id,
      simplified: entry.simplified,
      traditional: entry.traditional,
      pinyin: entry.pinyin,
      definitions: normalize_definitions(entry.definitions),
      hskLevel: entry.hsk_level,
      pos: entry.pos,
      frequencyRank: entry.frequency_rank,
      audioKey: audio_key
    }
  end

  def dictionary_entry(entry) when is_map(entry) do
    id = Map.get(entry, :id)
    simplified = Map.get(entry, :simplified)
    pinyin = Map.get(entry, :pinyin) || ""

    audio_key =
      if Map.has_key?(entry, :audio_url) do
        normalize_audio_key(Map.get(entry, :audio_url))
      else
        ContentIds.word_audio_key(simplified, pinyin)
      end

    %{
      id: id,
      simplified: simplified,
      traditional: Map.get(entry, :traditional),
      pinyin: pinyin,
      definitions: normalize_definitions(Map.get(entry, :definitions)),
      hskLevel: Map.get(entry, :hsk_level),
      pos: Map.get(entry, :pos),
      frequencyRank: Map.get(entry, :frequency_rank),
      audioKey: audio_key
    }
  end

  defp normalize_audio_key(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_audio_key(_value), do: nil

  @doc """
  Serializes a story with its complete chapter/sentence/token tree, mobile IDs,
  raw storage audio keys and an absolute `coverUrl` derived from the request.
  """
  def story(%Story{} = story, conn_or_opts \\ []) do
    opts = normalize_opts(conn_or_opts)
    base = opts[:base_url] || base_url(conn_or_opts)
    cover_key = story.cover_image_url

    %{
      id: ContentIds.story_mobile_id(story),
      slug: opts[:slug] || ContentIds.seed_slug(story) || slug_from_cover(cover_key),
      titleZh: story.title_zh,
      titleEn: story.title_en,
      description: story.description,
      hskLevel: story.hsk_level,
      source: story.source,
      status: story.status,
      publishedAt: iso8601(story.published_at),
      cast: story.cast,
      coverKey: cover_key,
      coverUrl: media_url(base, cover_key),
      chapters: story.chapters |> list_value() |> Enum.map(&chapter/1)
    }
  end

  defp chapter(%{sentences: sentences} = chapter) do
    %{
      id: ContentIds.chapter_mobile_id(chapter),
      position: chapter.position,
      titleZh: chapter.title_zh,
      titleEn: chapter.title_en,
      audioKey: chapter.audio_url,
      audioDurationMs: chapter.audio_duration_ms,
      sentences: sentences |> list_value() |> Enum.map(&sentence/1)
    }
  end

  defp sentence(%{tokens: tokens} = sentence) do
    %{
      id: ContentIds.sentence_mobile_id(sentence),
      position: sentence.position,
      zhText: sentence.zh_text,
      pinyin: sentence.pinyin,
      enText: sentence.en_text,
      speaker: sentence.speaker,
      audioKey: sentence.audio_url,
      englishAudioKey: sentence.english_audio_url,
      audioStartMs: sentence.audio_start_ms,
      audioEndMs: sentence.audio_end_ms,
      tokens: tokens |> list_value() |> Enum.map(&token/1)
    }
  end

  defp token(token) do
    %{
      position: token.position,
      surface: token.surface,
      pinyin: token.pinyin,
      hskLevel: token.hsk_level,
      charStart: token.char_start,
      charEnd: token.char_end,
      startMs: token.start_ms,
      endMs: token.end_ms,
      dictionaryEntryId: token_dictionary_entry_id(token)
    }
  end

  defp token_dictionary_entry_id(%{dictionary_entry: %DictionaryEntry{} = entry}) do
    ContentIds.db_entry_to_mobile_dict_id(entry)
  end

  defp token_dictionary_entry_id(%{dictionary_entry_id: id}) when is_integer(id) do
    ContentIds.db_entry_to_mobile_dict_id(id)
  end

  defp token_dictionary_entry_id(_token), do: nil

  @doc """
  Serializes a community entry (snake_case wrapper with a complete camelCase
  Story).
  """
  def community_entry(entry, conn_or_opts \\ []) do
    story = Map.fetch!(entry, :story)
    opts = normalize_opts(conn_or_opts)
    base = opts[:base_url] || base_url(conn_or_opts)

    upvoted =
      case Map.fetch(entry, :upvoted?) do
        {:ok, value} -> value == true
        :error -> Map.get(entry, :upvoted) == true
      end

    created_at = community_created_at(entry, story)

    %{
      story: story(story, Keyword.put(opts, :base_url, base)),
      author_username: Map.get(entry, :author_username) || author_username(story),
      word_list: entry |> Map.get(:word_list) |> list_value(),
      upvotes_count: Map.get(entry, :upvotes_count) || 0,
      upvoted: upvoted,
      created_at: iso8601(created_at)
    }
  end

  defp community_created_at(entry, story) do
    case Map.fetch(entry, :created_at) do
      {:ok, created_at} -> created_at
      :error -> story.published_at
    end
  end

  defp author_username(%Story{author: %{username: username}}), do: username
  defp author_username(_story), do: nil

  @doc "Serializes a custom story request in the mobile camelCase shape."
  def custom_request(request) do
    %{
      id: request.id,
      title: request.title,
      kind: request.kind,
      format: request.format,
      prompt: request.prompt,
      hskLevel: request.hsk_level,
      maxStoryTokens: request.max_story_tokens,
      creditsCharged: request.credits_charged,
      vocabPreference: request.vocab_preference,
      voice: request.voice,
      wordList: list_value(request.word_list),
      tagIds: list_value(Map.get(request, :tag_ids)),
      status: request.status,
      error: request.error,
      storyId: custom_story_id(request.story_id),
      createdAt: iso8601(request.inserted_at),
      updatedAt: iso8601(request.updated_at)
    }
  end

  defp custom_story_id(nil), do: nil

  defp custom_story_id(story_id) when is_integer(story_id),
    do: ContentIds.custom_story_id(story_id)

  @doc "Serializes a vocabulary tag."
  def tag(%Tag{} = tag) do
    %{
      id: tag.id,
      name: tag.name,
      createdAt: iso8601(tag.inserted_at),
      updatedAt: iso8601(tag.updated_at)
    }
  end

  @doc "Legacy alias for `tag/1` (mobile contract `categories`)."
  def category(%Tag{} = tag), do: tag(tag)

  @doc "Serializes a word progress row (mobile dictionary/sentence IDs)."
  def word_progress(%UserWordProgress{} = progress) do
    tag_ids = progress_tag_ids(progress)

    %{
      dictionaryEntryId: progress_dictionary_mobile_id(progress),
      status: progress.status,
      dueAt: iso8601(progress.due_at),
      intervalDays: progress.interval_days,
      easeFactor: progress.ease_factor,
      reps: progress.reps,
      lapses: progress.lapses,
      knownStreak: progress.known_streak,
      lastReviewedAt: iso8601(progress.last_reviewed_at),
      categoryId: List.first(tag_ids),
      tagIds: tag_ids,
      referenceSentenceId: optional_sentence_mobile_id(progress.reference_sentence_id),
      updatedAt: iso8601(progress.client_updated_at || progress.updated_at)
    }
  end

  defp progress_tag_ids(%UserWordProgress{tags: tags}) when is_list(tags) do
    tags |> Enum.map(& &1.id) |> Enum.sort()
  end

  defp progress_tag_ids(_progress), do: []

  defp progress_dictionary_mobile_id(%UserWordProgress{
         dictionary_entry: %DictionaryEntry{} = entry
       }) do
    ContentIds.db_entry_to_mobile_dict_id(entry)
  end

  defp progress_dictionary_mobile_id(%UserWordProgress{dictionary_entry_id: id}) do
    ContentIds.db_entry_to_mobile_dict_id(id)
  end

  @doc "Serializes a story progress row (mobile story/chapter/sentence IDs)."
  def story_progress(%UserStoryProgress{} = progress) do
    %{
      storyId: ContentIds.db_story_mobile_id(progress.story_id),
      chapterId: optional_chapter_mobile_id(progress.chapter_id),
      sentenceId: optional_sentence_mobile_id(progress.sentence_id),
      percentComplete: progress.percent_complete,
      completedAt: iso8601(progress.completed_at),
      lastReadAt: iso8601(progress.last_read_at),
      updatedAt: iso8601(progress.client_updated_at || progress.updated_at)
    }
  end

  @doc "Serializes a listening miss row with a mobile sentence ID."
  def listening_miss(%UserListeningMiss{} = miss) do
    %{
      sentenceId: ContentIds.db_sentence_mobile_id(miss.sentence_id),
      missCount: miss.miss_count,
      lastScore: miss.last_score,
      lastMissedAt: iso8601(miss.last_missed_at)
    }
  end

  @doc """
  Builds the complete sync state for a user (same shape for `GET /sync` and the
  `serverState` returned by `POST /sync`).
  """
  def sync_state(user_id, opts \\ []) when is_integer(user_id) and is_list(opts) do
    settings = Settings.get_user_settings(user_id)

    language = ContentIds.current_language()

    word_progress =
      user_id
      |> Vocabulary.get_user_progress()
      |> Enum.filter(fn progress ->
        entry = progress.dictionary_entry
        is_nil(entry) or entry.language_code == language
      end)
      |> Enum.map(&word_progress/1)
      |> Enum.reject(&is_nil(&1.dictionaryEntryId))

    tags =
      user_id
      |> Vocabulary.list_tags()
      |> Enum.map(&tag/1)

    story_progress =
      user_id
      |> Library.list_user_story_progress()
      |> Enum.filter(fn progress ->
        case progress do
          %{story: %{language_code: story_language}} -> story_language == language
          _ -> true
        end
      end)
      |> Enum.map(&story_progress/1)

    listening_misses =
      Repo.all(
        from m in UserListeningMiss,
          join: s in Sentence,
          on: s.id == m.sentence_id,
          join: c in Chapter,
          on: c.id == s.chapter_id,
          join: st in Story,
          on: st.id == c.story_id,
          where: m.user_id == ^user_id and st.language_code == ^language,
          order_by: [asc_nulls_last: m.last_missed_at, asc: m.sentence_id]
      )
      |> Enum.map(&listening_miss/1)

    %{
      revision: Keyword.get(opts, :revision) || SyncRevision.snapshot(user_id),
      settings: settings(settings),
      wordProgress: word_progress,
      tags: tags,
      categories: tags,
      storyProgress: story_progress,
      listeningMisses: listening_misses,
      votes: sync_votes(user_id)
    }
  end

  defp sync_votes(user_id) do
    Repo.all(
      from v in Vote,
        join: s in Story,
        on: s.id == v.story_id,
        where: v.user_id == ^user_id and s.status == "published" and s.source == "custom",
        order_by: [asc: v.id],
        select: s.id
    )
    |> Enum.map(&ContentIds.custom_story_id/1)
  end

  @doc """
  Returns the durable monotonically increasing per-user sync revision.
  """
  def revision(user_id) when is_integer(user_id), do: SyncRevision.current(user_id)

  @doc """
  Translates a practice attempt/result payload's DB content IDs to mobile IDs.

  Sentence attempts get `sentence_id` translated; word attempts get
  `dictionary_entry_id` set to the mobile dictionary ID.
  """
  def practice_result(result, opts \\ [])

  def practice_result(%Attempt{} = attempt, opts) when is_list(opts) do
    attempt
    |> Practice.result_for_attempt(opts)
    |> practice_result(attempt)
  end

  def practice_result(result, %Attempt{} = attempt) when is_map(result) do
    kind = map_field(result, :kind) || attempt.kind
    result = translate_result_sentence_id(result, kind, attempt, attempt.sentence_id)
    translate_result_dictionary_id(result, kind, attempt.dictionary_entry_id)
  end

  def practice_result(result, opts) when is_map(result) and is_list(opts) do
    attempt = Keyword.get(opts, :attempt)
    kind = map_field(result, :kind) || (attempt && attempt.kind)

    result =
      translate_result_sentence_id(
        result,
        kind,
        attempt,
        map_field(result, :sentence_id) || (attempt && attempt.sentence_id)
      )

    db_dict_id =
      if attempt, do: attempt.dictionary_entry_id, else: map_field(result, :dictionary_entry_id)

    translate_result_dictionary_id(result, kind, db_dict_id)
  end

  defp translate_result_sentence_id(result, "sentence", _attempt, sentence_id)
       when is_integer(sentence_id) do
    Map.put(result, :sentence_id, ContentIds.db_sentence_mobile_id(sentence_id))
  end

  defp translate_result_sentence_id(result, _kind, _attempt, _sentence_id), do: result

  defp translate_result_dictionary_id(result, "word", db_dictionary_entry_id) do
    mobile_id =
      if is_integer(db_dictionary_entry_id) do
        ContentIds.db_entry_to_mobile_dict_id(db_dictionary_entry_id)
      end

    Map.put(result, :dictionary_entry_id, mobile_id)
  end

  defp translate_result_dictionary_id(result, _kind, _db_dictionary_entry_id), do: result

  ## Base URL

  @doc """
  Returns the absolute public base URL for media links.

  `MOBILE_PUBLIC_BASE_URL` overrides everything. Otherwise the URL is derived
  from the request (scheme/host/non-default port), falling back to
  `Endpoint.url()`.
  """
  @spec base_url(Plug.Conn.t() | keyword() | nil | binary()) :: String.t()
  def base_url(%Plug.Conn{} = conn) do
    public_base_url() || conn_base_url(conn) || endpoint_url()
  end

  def base_url(opts) when is_list(opts) do
    Keyword.get(opts, :base_url) || public_base_url() || endpoint_url()
  end

  def base_url(url) when is_binary(url), do: String.trim_trailing(url, "/")
  def base_url(_), do: public_base_url() || endpoint_url()

  defp public_base_url do
    case System.get_env("MOBILE_PUBLIC_BASE_URL") do
      url when is_binary(url) ->
        case String.trim(url) do
          "" -> nil
          trimmed -> String.trim_trailing(trimmed, "/")
        end

      _ ->
        nil
    end
  end

  defp conn_base_url(%Plug.Conn{} = conn) do
    scheme = to_string(conn.scheme || :http)
    host = conn.host
    port = conn.port

    if is_binary(host) and host != "" do
      default_port = if scheme == "https", do: 443, else: 80

      host_part =
        if is_integer(port) and port > 0 and port != default_port do
          "#{host}:#{port}"
        else
          host
        end

      "#{scheme}://#{host_part}"
    end
  end

  defp endpoint_url do
    LanguageAppWeb.Endpoint.url() |> String.trim_trailing("/")
  end

  @doc "Builds an absolute media URL without escaping storage-key slashes."
  def media_url(_base, nil), do: nil

  def media_url(_base, ""), do: nil

  def media_url(base, key) do
    String.trim_trailing(base || base_url(nil), "/") <> "/api/v1/media/" <> key
  end

  @doc "Formats a DateTime/NaiveDateTime as ISO8601 UTC, or nil."
  def iso8601(nil), do: nil

  def iso8601(%DateTime{} = dt) do
    dt
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.to_iso8601()
  end

  def iso8601(%NaiveDateTime{} = dt), do: NaiveDateTime.to_iso8601(dt) <> "Z"
  def iso8601(value) when is_binary(value), do: value

  ## Internal

  defp normalize_opts(%Plug.Conn{} = conn), do: [base_url: base_url(conn)]
  defp normalize_opts(opts) when is_list(opts), do: opts
  defp normalize_opts(base) when is_binary(base), do: [base_url: base]
  defp normalize_opts(_), do: []

  defp slug_from_cover(nil), do: nil
  defp slug_from_cover(""), do: nil

  defp slug_from_cover(cover_key) when is_binary(cover_key) do
    cover_key |> Path.basename() |> Path.rootname()
  end

  defp optional_sentence_mobile_id(nil), do: nil

  defp optional_sentence_mobile_id(id) when is_integer(id),
    do: ContentIds.db_sentence_mobile_id(id)

  defp optional_chapter_mobile_id(nil), do: nil
  defp optional_chapter_mobile_id(id) when is_integer(id), do: ContentIds.db_chapter_mobile_id(id)

  defp list_value(list) when is_list(list), do: list
  defp list_value(_), do: []

  defp normalize_definitions(list) when is_list(list), do: list
  defp normalize_definitions(value) when is_binary(value), do: [value]
  defp normalize_definitions(_), do: []

  defp normalize_fields(fields) do
    Map.new(fields, fn {field, messages} ->
      {to_string(field), List.wrap(messages) |> Enum.map(&to_string/1)}
    end)
  end

  defp map_field(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, to_string(key))
    end
  end

  defp put_extra_headers(conn, headers) when is_list(headers) do
    Enum.reduce(headers, conn, fn {name, value}, conn ->
      put_resp_header(conn, to_string(name), to_string(value))
    end)
  end

  defp put_extra_headers(conn, _headers), do: conn
end
