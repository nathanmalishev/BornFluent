defmodule LanguageApp.Library do
  @moduledoc """
  Library context: stories, chapters, sentences, tokens, and per-user reading
  progress.

  ## Reading content

  `get_story_with_content/1` loads a story with all nested content in ordered
  preloads:

      %Story{
        chapters: [
          %Chapter{
            sentences: [
              %Sentence{tokens: [%Token{dictionary_entry: %DictionaryEntry{}}]}
            ]
          }
        ]
      }

  Chapters are ordered by `position`, sentences by `position`, and tokens by
  `position`. This is the single query path intended for the reader so that
  templates never trigger N+1 queries.

  Only `list_published_stories/1` and `list_hsk_levels/0` filter by
  `status == "published"` (and exclude user-generated `source: "custom"`
  stories, which are listed by `LanguageApp.CustomStories` for the community
  browser); `get_story_with_content/1` returns drafts too so content/admin
  tooling can inspect them. Callers displaying to learners should use
  `get_published_story_with_content/1` or check `story.status`.

  ## Reading progress

  Reading progress is unique per `(user_id, story_id)` and can be read with
  `get_user_story_progress/2`, listed with `list_user_story_progress/1`, and
  created/updated with `update_user_story_progress/3`.
  """

  import Ecto.Query

  alias LanguageApp.Accounts.User

  alias LanguageApp.Library.{
    Chapter,
    Sentence,
    Story,
    Token,
    UserStoryProgress
  }

  alias LanguageApp.Repo
  alias LanguageApp.Storage
  alias LanguageApp.Vocabulary.{DictionaryEntry, UserWordProgress}

  @type level :: 1..9

  ## Stories

  @doc """
  Lists published library stories (excluding user-generated custom stories),
  optionally filtered by discrete HSK level.

  Each story has `chapters` preloaded in `position` order (useful for chapter
  counts). Ordered by HSK level ascending, then most recently published first.

  `level` may be an integer 1..9 or its string form; nil means all levels.
  """
  @spec list_published_stories(integer() | String.t() | nil, keyword()) :: [Story.t()]
  def list_published_stories(level \\ nil, opts \\ []) do
    chapters_query = from c in Chapter, order_by: c.position

    Story
    |> where([s], s.status == "published" and s.source != "custom")
    |> filter_language(Keyword.get(opts, :language, "zh"))
    |> filter_hsk_level(level)
    |> order_by([s], asc: s.hsk_level, desc_nulls_last: s.published_at, desc: s.id)
    |> preload(chapters: ^chapters_query)
    |> Repo.all()
  end

  @doc """
  Returns the sorted distinct HSK levels (integers 1..9) present among
  published stories. Empty list when there are no published stories.
  """
  @spec list_hsk_levels(keyword()) :: [integer()]
  def list_hsk_levels(opts \\ []) do
    language = Keyword.get(opts, :language, "zh")

    Repo.all(
      from s in Story,
        where: s.status == "published" and s.source != "custom",
        where: is_nil(^language) or s.language_code == ^language,
        distinct: true,
        select: s.hsk_level,
        order_by: s.hsk_level
    )
  end

  @doc """
  Searches published stories by title, description, or story content across
  English, pinyin, and Chinese characters.

  Token matches are counted per occurrence in each story so results can be
  ranked by how often the searched word appears. Matching is case-insensitive
  and pinyin is tone-insensitive (`"ping guo"` matches `"píng guǒ"`), with
  traditional characters matched through linked dictionary entries. Sentence
  text (`zh_text`, `pinyin`, `en_text`) acts as a fallback when tokens are not
  linked to a matching dictionary entry.

  Returns a map keyed by story id:

      %{
        story_id => %{
          count: non_neg_integer(),
          snippet: String.t() | nil,
          title_match?: boolean()
        }
      }

  Options: `:story_ids` restricts the search to the given story ids. Drafts
  are always excluded. Blank queries return an empty map.
  """
  @spec search_story_matches(String.t() | nil, keyword()) :: %{
          integer() => %{
            count: non_neg_integer(),
            snippet: String.t() | nil,
            title_match?: boolean()
          }
        }
  def search_story_matches(query, opts \\ []) do
    case normalize_search_query(query) do
      {"", ""} ->
        %{}

      {needle, compact} ->
        story_ids = Keyword.get(opts, :story_ids)

        title_matches =
          published_story_search_rows(story_ids)
          |> Enum.filter(fn row ->
            text_matches?([row.title_en, row.title_zh, row.description], needle, compact)
          end)
          |> Map.new(fn row ->
            {row.id, %{count: 0, snippet: nil, title_match?: true}}
          end)

        token_matches = token_match_stats(needle, compact, story_ids)
        sentence_matches = sentence_match_stats(needle, compact, story_ids)

        title_matches
        |> merge_content_stats(token_matches)
        |> merge_sentence_fallbacks(sentence_matches, token_matches)
    end
  end

  @doc """
  Returns published story metadata (id, updated_at, published_at) for the
  sitemap, ordered by id. Avoids preloading chapters or content.
  """
  def list_published_stories_for_sitemap do
    Repo.all(
      from s in Story,
        where: s.status == "published",
        select: %{id: s.id, updated_at: s.updated_at, published_at: s.published_at},
        order_by: [asc: s.id]
    )
  end

  @doc "Gets a story by id, or nil."
  @spec get_story(integer() | term()) :: Story.t() | nil
  def get_story(id) when is_integer(id), do: Repo.get(Story, id)
  def get_story(_), do: nil

  @doc "Gets a story by id, raising if not found."
  @spec get_story!(integer()) :: Story.t()
  def get_story!(id), do: Repo.get!(Story, id)

  @doc """
  Loads a story and its full ordered content tree (chapters -> sentences ->
  tokens -> dictionary entries).

  Returns the story (regardless of status) or nil if no story has that id.
  """
  @spec get_story_with_content(integer() | term()) :: Story.t() | nil
  def get_story_with_content(id) when is_integer(id) do
    tokens_query = from t in Token, order_by: t.position, preload: [:dictionary_entry]
    sentences_query = from s in Sentence, order_by: s.position, preload: [tokens: ^tokens_query]

    chapters_query =
      from c in Chapter, order_by: c.position, preload: [sentences: ^sentences_query]

    Story
    |> where([s], s.id == ^id)
    |> preload(chapters: ^chapters_query)
    |> Repo.one()
  end

  def get_story_with_content(_), do: nil

  @doc """
  Like `get_story_with_content/1` but only returns the story when its status is
  `"published"`; returns nil for drafts/missing stories.
  """
  @spec get_published_story_with_content(integer() | term(), keyword()) :: Story.t() | nil
  def get_published_story_with_content(id, opts \\ []) do
    language = Keyword.get(opts, :language)

    case get_story_with_content(id) do
      %Story{status: "published"} = story ->
        if language in [nil, :all] or story.language_code == language do
          story
        else
          nil
        end

      _ ->
        nil
    end
  end

  @doc """
  Creates a story with content fields only. Returns `{:ok, story}` or
  `{:error, changeset}`.

  Privileged lifecycle fields (`status`, `source`, `verification_status`,
  `verification_notes`, `verified_at`, `published_at`) are ignored here; use
  `system_create_story/1` from trusted content/seed flows, or
  `publish_story/1` / `record_verification/2` to change lifecycle state.
  """
  @spec create_story(map() | keyword()) :: {:ok, Story.t()} | {:error, Ecto.Changeset.t()}
  def create_story(attrs) do
    %Story{}
    |> Story.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Internal: creates a story including privileged lifecycle fields. Only for
  trusted content pipeline, seed, and worker code — never pass user input.
  """
  @spec system_create_story(map() | keyword()) :: {:ok, Story.t()} | {:error, Ecto.Changeset.t()}
  def system_create_story(attrs) do
    %Story{}
    |> Story.system_changeset(attrs)
    |> Repo.insert()
  end

  @doc "Updates a story's content fields. Returns `{:ok, story}` or `{:error, changeset}`."
  @spec update_story(Story.t(), map()) :: {:ok, Story.t()} | {:error, Ecto.Changeset.t()}
  def update_story(%Story{} = story, attrs) do
    story
    |> Story.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Internal: updates a story including privileged lifecycle fields. Only for
  trusted content pipeline, seed, and worker code — never pass user input.
  """
  @spec system_update_story(Story.t(), map()) :: {:ok, Story.t()} | {:error, Ecto.Changeset.t()}
  def system_update_story(%Story{} = story, attrs) do
    story
    |> Story.system_changeset(attrs)
    |> Repo.update()
  end

  @doc "Returns a story changeset for forms."
  @spec change_story(Story.t(), map()) :: Ecto.Changeset.t()
  def change_story(%Story{} = story \\ %Story{}, attrs \\ %{}) do
    Story.changeset(story, attrs)
  end

  @doc """
  Records verification results (status, notes, timestamp) for a story.

  Returns `{:ok, story}` or `{:error, changeset}`.
  """
  @spec record_verification(Story.t(), map()) ::
          {:ok, Story.t()} | {:error, Ecto.Changeset.t()}
  def record_verification(%Story{} = story, attrs) do
    story
    |> Story.verification_changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Publishes a story (accepts a `%Story{}` or story id).

  Sets `status` to `"published"` and sets `published_at` to now if it was not
  already set. Returns `{:ok, story}`, `{:error, changeset}`, or
  `{:error, :not_found}` when given an unknown id.
  """
  @spec publish_story(Story.t() | integer()) ::
          {:ok, Story.t()} | {:error, Ecto.Changeset.t()} | {:error, :not_found}
  def publish_story(%Story{} = story) do
    attrs = %{status: "published", published_at: story.published_at || DateTime.utc_now()}

    story
    |> Story.publish_changeset(attrs)
    |> Repo.update()
  end

  def publish_story(id) when is_integer(id) do
    case Repo.get(Story, id) do
      nil -> {:error, :not_found}
      story -> publish_story(story)
    end
  end

  ## Chapters

  @doc "Creates a chapter for `story_id`. Returns `{:ok, chapter}` or `{:error, changeset}`."
  @spec create_chapter(integer(), map()) :: {:ok, Chapter.t()} | {:error, Ecto.Changeset.t()}
  def create_chapter(story_id, attrs) when is_integer(story_id) and is_map(attrs) do
    %Chapter{story_id: story_id}
    |> Chapter.changeset(attrs)
    |> ensure_exists(:story_id, Story, story_id)
    |> Repo.insert()
  end

  @doc "Updates a chapter."
  @spec update_chapter(Chapter.t(), map()) :: {:ok, Chapter.t()} | {:error, Ecto.Changeset.t()}
  def update_chapter(%Chapter{} = chapter, attrs),
    do: chapter |> Chapter.changeset(attrs) |> Repo.update()

  @doc "Returns a chapter changeset for forms."
  def change_chapter(%Chapter{} = chapter \\ %Chapter{}, attrs \\ %{}),
    do: Chapter.changeset(chapter, attrs)

  @doc "Gets a chapter by id, or nil."
  def get_chapter(id) when is_integer(id), do: Repo.get(Chapter, id)
  def get_chapter(_), do: nil

  ## Sentences

  @doc "Creates a sentence for `chapter_id`. Returns `{:ok, sentence}` or `{:error, changeset}`."
  @spec create_sentence(integer(), map()) :: {:ok, Sentence.t()} | {:error, Ecto.Changeset.t()}
  def create_sentence(chapter_id, attrs) when is_integer(chapter_id) and is_map(attrs) do
    %Sentence{chapter_id: chapter_id}
    |> Sentence.changeset(attrs)
    |> ensure_exists(:chapter_id, Chapter, chapter_id)
    |> Repo.insert()
  end

  @doc "Updates a sentence."
  @spec update_sentence(Sentence.t(), map()) ::
          {:ok, Sentence.t()} | {:error, Ecto.Changeset.t()}
  def update_sentence(%Sentence{} = sentence, attrs) do
    sentence |> Sentence.changeset(attrs) |> Repo.update()
  end

  @doc "Returns a sentence changeset for forms."
  def change_sentence(%Sentence{} = sentence \\ %Sentence{}, attrs \\ %{}),
    do: Sentence.changeset(sentence, attrs)

  @doc "Gets a sentence by id, or nil."
  def get_sentence(id) when is_integer(id), do: Repo.get(Sentence, id)
  def get_sentence(_), do: nil

  @doc """
  Computes a sentence's HSK level from its token levels: the maximum non-nil
  token HSK level, falling back to `fallback_level` when there are none.
  """
  @spec sentence_hsk_level_from_levels([integer() | nil], integer() | nil) :: integer() | nil
  def sentence_hsk_level_from_levels(levels, fallback_level) do
    levels
    |> Enum.filter(&(is_integer(&1) and &1 in 1..9))
    |> Enum.max(fn -> fallback_level end)
  end

  @doc """
  Regrades one sentence's `hsk_level` from its tokens (max token HSK level,
  falling back to the story level). Returns `{:ok, updated_sentence}`.
  """
  @spec regrade_sentence_hsk_level(integer()) :: {:ok, Sentence.t()} | {:error, term()}
  def regrade_sentence_hsk_level(sentence_id) when is_integer(sentence_id) do
    case Repo.get(Sentence, sentence_id) do
      nil ->
        {:error, :not_found}

      %Sentence{} = sentence ->
        max_token_level =
          Repo.one(
            from t in Token,
              where: t.sentence_id == ^sentence_id,
              select: max(t.hsk_level)
          )

        fallback =
          Repo.one(
            from s in Sentence,
              join: c in Chapter,
              on: c.id == s.chapter_id,
              join: st in Story,
              on: st.id == c.story_id,
              where: s.id == ^sentence_id,
              select: st.hsk_level
          )

        level =
          sentence_hsk_level_from_levels([max_token_level], fallback) ||
            sentence.hsk_level

        if sentence.hsk_level == level do
          {:ok, sentence}
        else
          sentence
          |> Ecto.Changeset.change(hsk_level: level)
          |> Repo.update()
        end
    end
  end

  @doc """
  Regrades every sentence's `hsk_level` from its token levels (or story level
  when a sentence has no tokens). Returns `%{updated: count, total: count}`.
  """
  @spec regrade_all_sentence_hsk_levels() :: %{
          updated: non_neg_integer(),
          total: non_neg_integer()
        }
  def regrade_all_sentence_hsk_levels do
    total = Repo.aggregate(Sentence, :count, :id)

    result =
      Repo.query!("""
      UPDATE sentences
      SET hsk_level = COALESCE(
        (
          SELECT MAX(tokens.hsk_level)
          FROM tokens
          WHERE tokens.sentence_id = sentences.id
        ),
        (
          SELECT stories.hsk_level
          FROM chapters
          JOIN stories ON stories.id = chapters.story_id
          WHERE chapters.id = sentences.chapter_id
        )
      )
      WHERE hsk_level IS NOT COALESCE(
        (
          SELECT MAX(tokens.hsk_level)
          FROM tokens
          WHERE tokens.sentence_id = sentences.id
        ),
        (
          SELECT stories.hsk_level
          FROM chapters
          JOIN stories ON stories.id = chapters.story_id
          WHERE chapters.id = sentences.chapter_id
        )
      )
      """)

    updated =
      case result do
        %{num_rows: count} when is_integer(count) -> count
        {count, _} when is_integer(count) -> count
        _ -> 0
      end

    %{updated: updated, total: total}
  end

  ## Tokens

  @doc "Creates a token for `sentence_id`. Returns `{:ok, token}` or `{:error, changeset}`."
  @spec create_token(integer(), map()) :: {:ok, Token.t()} | {:error, Ecto.Changeset.t()}
  def create_token(sentence_id, attrs) when is_integer(sentence_id) and is_map(attrs) do
    %Token{sentence_id: sentence_id}
    |> Token.changeset(attrs)
    |> ensure_exists(:sentence_id, Sentence, sentence_id)
    |> ensure_optional_exists(:dictionary_entry_id, LanguageApp.Vocabulary.DictionaryEntry)
    |> Repo.insert()
    |> tap(&invalidate_catalog_cache_on_success/1)
  end

  @doc "Updates a token."
  @spec update_token(Token.t(), map()) :: {:ok, Token.t()} | {:error, Ecto.Changeset.t()}
  def update_token(%Token{} = token, attrs) do
    token
    |> Token.changeset(attrs)
    |> Repo.update()
    |> tap(&invalidate_catalog_cache_on_success/1)
  end

  defp invalidate_catalog_cache_on_success({:ok, _token}) do
    LanguageApp.MobileAPI.CatalogCache.reset()
    :ok
  end

  defp invalidate_catalog_cache_on_success(_result), do: :ok

  @doc "Returns a token changeset for forms."
  def change_token(%Token{} = token \\ %Token{}, attrs \\ %{}), do: Token.changeset(token, attrs)

  @doc """
  Finds playable audio for a dictionary entry, or nil.

  Prefers the standalone word clip stored on `dictionary_entries.audio_url`
  (returned as `start_ms: 0, end_ms: 0` meaning "play the whole file"). When a
  legacy entry has no dedicated word audio yet, falls back to a token-linked
  sentence clip segment with token timing offsets. Published stories are
  preferred, then the earliest token.

  Returns a map with the storage key and offsets:

      %{audio_key: "seed/audio/words/abc.mp3", start_ms: 0, end_ms: 0}
      %{audio_key: "seed/audio/.../sentence-1.mp3", start_ms: 50, end_ms: 188}

  Resolve `audio_key` with `LanguageApp.Storage.signed_get_url/1`.
  """
  @spec get_word_audio(integer() | term()) ::
          %{audio_key: String.t(), start_ms: integer(), end_ms: integer()} | nil
  def get_word_audio(dictionary_entry_id) when is_integer(dictionary_entry_id) do
    case Repo.one(
           from d in DictionaryEntry,
             where: d.id == ^dictionary_entry_id,
             select: d.audio_url
         ) do
      key when is_binary(key) and key != "" ->
        if word_audio_available?(key) do
          %{audio_key: key, start_ms: 0, end_ms: 0}
        else
          legacy_word_audio(dictionary_entry_id)
        end

      _ ->
        legacy_word_audio(dictionary_entry_id)
    end
  end

  def get_word_audio(_), do: nil

  defp legacy_word_audio(dictionary_entry_id) do
    Repo.one(
      from t in Token,
        join: s in Sentence,
        on: s.id == t.sentence_id,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: st in Story,
        on: st.id == c.story_id,
        where:
          t.dictionary_entry_id == ^dictionary_entry_id and
            not is_nil(s.audio_url) and s.audio_url != "" and
            not is_nil(t.start_ms) and not is_nil(t.end_ms) and t.end_ms > t.start_ms,
        order_by: [
          asc: fragment("CASE WHEN ? = 'published' THEN 0 ELSE 1 END", st.status),
          asc: t.id
        ],
        limit: 1,
        select: %{
          audio_key: s.audio_url,
          start_ms: t.start_ms,
          end_ms: t.end_ms
        }
    )
  end

  defp word_audio_available?(key) do
    Storage.exists?(key)
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  @doc """
  Returns playable audio metadata for a sentence, or nil.

  Prefers the sentence's own clip (`sentences.audio_url`), playing the whole
  clip. Falls back to the parent chapter audio (`chapters.audio_url`) offset by
  `audio_start_ms`/`audio_end_ms` when no sentence clip exists. Returns:

      %{sentence_id: 1, zh_text: "我吃苹果。", audio_key: "seed/audio/.../sentence-1.mp3",
        start_ms: 0, end_ms: nil}

  Resolve `audio_key` with `LanguageApp.Storage.signed_get_url/1`.
  """
  @spec get_sentence_audio(integer() | term()) :: map() | nil
  def get_sentence_audio(sentence_id) when is_integer(sentence_id) do
    Repo.one(
      from s in Sentence,
        left_join: c in Chapter,
        on: c.id == s.chapter_id,
        where: s.id == ^sentence_id,
        select: %{
          id: s.id,
          zh_text: s.zh_text,
          audio_key: s.audio_url,
          chapter_audio_key: c.audio_url,
          start_ms: s.audio_start_ms,
          end_ms: s.audio_end_ms
        }
    )
    |> build_sentence_audio()
  end

  def get_sentence_audio(_), do: nil

  defp build_sentence_audio(nil), do: nil

  defp build_sentence_audio(%{audio_key: key} = row)
       when is_binary(key) and key != "" do
    %{
      sentence_id: row.id,
      zh_text: row.zh_text,
      audio_key: key,
      start_ms: 0,
      end_ms: nil
    }
  end

  defp build_sentence_audio(%{chapter_audio_key: key} = row)
       when is_binary(key) and key != "" do
    %{
      sentence_id: row.id,
      zh_text: row.zh_text,
      audio_key: key,
      start_ms: row.start_ms || 0,
      end_ms: row.end_ms
    }
  end

  defp build_sentence_audio(_row), do: nil

  ## User story progress

  @doc "Gets a user's progress for a story (with chapter/sentence preloaded), or nil."
  @spec get_user_story_progress(integer(), integer()) :: UserStoryProgress.t() | nil
  def get_user_story_progress(user_id, story_id)
      when is_integer(user_id) and is_integer(story_id) do
    Repo.one(
      from p in UserStoryProgress,
        where: p.user_id == ^user_id and p.story_id == ^story_id,
        preload: [:chapter, :sentence]
    )
  end

  @doc """
  Lists all reading-progress rows for a user (newest `last_read_at` first),
  with story/chapter/sentence preloaded.
  """
  @spec list_user_story_progress(integer()) :: [UserStoryProgress.t()]
  def list_user_story_progress(user_id) when is_integer(user_id) do
    Repo.all(
      from p in UserStoryProgress,
        where: p.user_id == ^user_id,
        order_by: [desc: p.last_read_at, desc: p.updated_at, desc: p.id],
        preload: [:story, :chapter, :sentence]
    )
  end

  @doc """
  Returns per-story known-word statistics for `user_id`.

  Counts distinct dictionary words (`tokens.dictionary_entry_id`) in each
  story and how many of those words the user has marked `"known"`. Returns a
  map keyed by story id:

      %{story_id => %{known: 3, total: 4, percent: 75}}

  Unknown/missing tokens without a dictionary entry are excluded from the
  denominator. Stories with no linked words report `0%`.
  """
  @spec story_known_word_stats(integer(), [integer()]) :: %{
          integer() => %{known: non_neg_integer(), total: non_neg_integer(), percent: 0..100}
        }
  def story_known_word_stats(user_id, story_ids)
      when is_integer(user_id) and is_list(story_ids) do
    ids = story_ids |> Enum.filter(&is_integer/1) |> Enum.uniq()

    if ids == [] do
      %{}
    else
      totals =
        Repo.all(
          from t in Token,
            join: s in Sentence,
            on: s.id == t.sentence_id,
            join: c in Chapter,
            on: c.id == s.chapter_id,
            where: c.story_id in ^ids and not is_nil(t.dictionary_entry_id),
            group_by: c.story_id,
            select: {c.story_id, count(fragment("DISTINCT ?", t.dictionary_entry_id))}
        )
        |> Map.new()

      known =
        Repo.all(
          from t in Token,
            join: s in Sentence,
            on: s.id == t.sentence_id,
            join: c in Chapter,
            on: c.id == s.chapter_id,
            join: p in UserWordProgress,
            on:
              p.dictionary_entry_id == t.dictionary_entry_id and
                p.user_id == ^user_id and p.status == "known",
            where: c.story_id in ^ids and not is_nil(t.dictionary_entry_id),
            group_by: c.story_id,
            select: {c.story_id, count(fragment("DISTINCT ?", t.dictionary_entry_id))}
        )
        |> Map.new()

      Map.new(ids, fn story_id ->
        total = Map.get(totals, story_id, 0)
        known_count = min(Map.get(known, story_id, 0), total)
        percent = if total > 0, do: round(known_count * 100 / total), else: 0

        {story_id, %{known: known_count, total: total, percent: percent}}
      end)
    end
  end

  @doc """
  Creates or updates a user's reading progress for a story.

  `user_id` and `story_id` are set programmatically. Castable attributes:
  `chapter_id`, `sentence_id`, `percent_complete` (0..100), `completed_at`, and
  `last_read_at`. When `last_read_at` is not supplied it defaults to now.

  Returns `{:ok, progress}` or `{:error, changeset}`.
  """
  @spec update_user_story_progress(integer(), integer(), map()) ::
          {:ok, UserStoryProgress.t()} | {:error, Ecto.Changeset.t()}
  def update_user_story_progress(user_id, story_id, attrs \\ %{})
      when is_integer(user_id) and is_integer(story_id) and is_map(attrs) do
    progress =
      Repo.get_by(UserStoryProgress, user_id: user_id, story_id: story_id) ||
        %UserStoryProgress{user_id: user_id, story_id: story_id}

    attrs =
      attrs
      |> put_default_last_read_at()
      |> clear_missing_client_timestamp()

    progress
    |> UserStoryProgress.changeset(attrs)
    |> ensure_exists(:user_id, User, user_id)
    |> ensure_exists(:story_id, Story, story_id)
    |> ensure_belongs(:chapter_id, Chapter, :story_id, story_id)
    |> ensure_sentence_belongs_to_story(story_id)
    |> Repo.insert_or_update()
  end

  @doc "Returns a changeset for reading progress."
  @spec change_user_story_progress(UserStoryProgress.t(), map()) :: Ecto.Changeset.t()
  def change_user_story_progress(
        %UserStoryProgress{} = progress \\ %UserStoryProgress{},
        attrs \\ %{}
      ) do
    UserStoryProgress.changeset(progress, attrs)
  end

  # SQLite reports foreign key violations without the constraint name, so
  # `Ecto.Changeset.foreign_key_constraint/3` cannot map them to changeset
  # errors. Context functions therefore validate referenced rows up front and
  # return regular changeset errors.
  defp ensure_exists(changeset, _field, _schema, _id) when not changeset.valid?, do: changeset

  defp ensure_exists(changeset, field, schema, id) do
    if is_nil(id) or is_nil(Repo.get(schema, id)) do
      Ecto.Changeset.add_error(changeset, field, "does not exist")
    else
      changeset
    end
  end

  defp ensure_optional_exists(changeset, _field, _schema) when not changeset.valid?, do: changeset

  defp ensure_optional_exists(changeset, field, schema) do
    case Ecto.Changeset.get_field(changeset, field) do
      nil -> changeset
      id -> ensure_exists(changeset, field, schema, id)
    end
  end

  defp ensure_belongs(changeset, field, schema, parent_field, parent_id) do
    if changeset.valid? do
      case Ecto.Changeset.get_field(changeset, field) do
        nil ->
          changeset

        id ->
          case Repo.get(schema, id) do
            nil ->
              Ecto.Changeset.add_error(changeset, field, "does not exist")

            record ->
              if Map.get(record, parent_field) == parent_id do
                changeset
              else
                Ecto.Changeset.add_error(changeset, field, "does not belong to this story")
              end
          end
      end
    else
      changeset
    end
  end

  defp ensure_sentence_belongs_to_story(changeset, story_id) do
    if changeset.valid? do
      case Ecto.Changeset.get_field(changeset, :sentence_id) do
        nil ->
          changeset

        sentence_id ->
          belongs? =
            Repo.exists?(
              from s in Sentence,
                join: c in assoc(s, :chapter),
                where: s.id == ^sentence_id and c.story_id == ^story_id
            )

          if belongs? do
            changeset
          else
            Ecto.Changeset.add_error(
              changeset,
              :sentence_id,
              "does not belong to this story or does not exist"
            )
          end
      end
    else
      changeset
    end
  end

  defp clear_missing_client_timestamp(attrs) do
    if Map.has_key?(attrs, :client_updated_at) or Map.has_key?(attrs, "client_updated_at") do
      attrs
    else
      Map.put(attrs, :client_updated_at, nil)
    end
  end

  defp put_default_last_read_at(attrs) do
    if Map.has_key?(attrs, :last_read_at) or Map.has_key?(attrs, "last_read_at") do
      attrs
    else
      Map.put(attrs, :last_read_at, DateTime.utc_now())
    end
  end

  defp filter_language(query, language) when language in [nil, :all], do: query
  defp filter_language(query, language), do: where(query, [s], s.language_code == ^language)

  defp filter_hsk_level(query, nil), do: query

  defp filter_hsk_level(query, level) when is_integer(level),
    do: where(query, [s], s.hsk_level == ^level)

  defp filter_hsk_level(query, level) when is_binary(level) do
    case Integer.parse(level) do
      {parsed, ""} -> where(query, [s], s.hsk_level == ^parsed)
      _ -> where(query, false)
    end
  end

  ## Search helpers

  defp normalize_search_query(query) when is_binary(query) do
    needle = normalize_search_text(query)
    {needle, compact_search_text(needle)}
  end

  defp normalize_search_query(_), do: {"", ""}

  defp normalize_search_text(value) do
    value
    |> String.normalize(:nfd)
    |> String.replace(~r/(?!\x{0308})\p{Mn}/u, "")
    |> String.downcase()
    |> String.normalize(:nfc)
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp compact_search_text(value), do: String.replace(value, ~r/\s+/u, "")

  defp text_matches?(fields, needle, compact) do
    needle != "" and
      Enum.any?(fields, fn
        field when is_binary(field) ->
          normalized = normalize_search_text(field)

          String.contains?(normalized, needle) or
            String.contains?(compact_search_text(normalized), compact)

        _ ->
          false
      end)
  end

  defp published_story_search_rows(nil) do
    Repo.all(
      from s in Story,
        where: s.status == "published",
        select: %{
          id: s.id,
          title_en: s.title_en,
          title_zh: s.title_zh,
          description: s.description
        }
    )
  end

  defp published_story_search_rows([]), do: []

  defp published_story_search_rows(story_ids) when is_list(story_ids) do
    Repo.all(
      from s in Story,
        where: s.status == "published" and s.id in ^story_ids,
        select: %{
          id: s.id,
          title_en: s.title_en,
          title_zh: s.title_zh,
          description: s.description
        }
    )
  end

  defp token_match_stats(needle, compact, story_ids) do
    story_ids
    |> published_search_tokens()
    |> Enum.reduce(%{}, fn row, acc ->
      if token_matches?(row, needle, compact) do
        snippet = row.sentence_zh || row.sentence_en || row.sentence_pinyin

        Map.update(
          acc,
          row.story_id,
          %{count: 1, snippet: snippet, sentence_counts: %{row.sentence_id => 1}},
          fn stats ->
            %{
              stats
              | count: stats.count + 1,
                snippet: stats.snippet || snippet,
                sentence_counts: Map.update(stats.sentence_counts, row.sentence_id, 1, &(&1 + 1))
            }
          end
        )
      else
        acc
      end
    end)
  end

  defp published_search_tokens(nil) do
    Repo.all(
      from t in Token,
        join: s in Sentence,
        on: s.id == t.sentence_id,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: st in Story,
        on: st.id == c.story_id,
        left_join: d in DictionaryEntry,
        on: d.id == t.dictionary_entry_id,
        where: st.status == "published",
        order_by: [asc: st.id, asc: s.id, asc: t.position, asc: t.id],
        select: %{
          story_id: st.id,
          sentence_id: s.id,
          surface: t.surface,
          token_pinyin: t.pinyin,
          simplified: d.simplified,
          traditional: d.traditional,
          dict_pinyin: d.pinyin,
          definitions: d.definitions,
          sentence_zh: s.zh_text,
          sentence_pinyin: s.pinyin,
          sentence_en: s.en_text
        }
    )
  end

  defp published_search_tokens([]), do: []

  defp published_search_tokens(story_ids) when is_list(story_ids) do
    Repo.all(
      from t in Token,
        join: s in Sentence,
        on: s.id == t.sentence_id,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: st in Story,
        on: st.id == c.story_id,
        left_join: d in DictionaryEntry,
        on: d.id == t.dictionary_entry_id,
        where: st.status == "published" and st.id in ^story_ids,
        order_by: [asc: st.id, asc: s.id, asc: t.position, asc: t.id],
        select: %{
          story_id: st.id,
          sentence_id: s.id,
          surface: t.surface,
          token_pinyin: t.pinyin,
          simplified: d.simplified,
          traditional: d.traditional,
          dict_pinyin: d.pinyin,
          definitions: d.definitions,
          sentence_zh: s.zh_text,
          sentence_pinyin: s.pinyin,
          sentence_en: s.en_text
        }
    )
  end

  defp token_matches?(row, needle, compact) do
    text_matches?(
      [
        row.surface,
        row.token_pinyin,
        row.simplified,
        row.traditional,
        row.dict_pinyin,
        definitions_text(row.definitions)
      ],
      needle,
      compact
    )
  end

  defp definitions_text(nil), do: ""
  defp definitions_text(value) when is_binary(value), do: value

  defp definitions_text(value) when is_list(value) do
    Enum.map_join(value, " ", &definitions_text/1)
  end

  defp definitions_text(value) when is_map(value) do
    value |> Map.values() |> Enum.map_join(" ", &definitions_text/1)
  end

  defp definitions_text(value), do: to_string(value)

  defp sentence_match_stats(needle, compact, story_ids) do
    story_ids
    |> published_search_sentences()
    |> Enum.reduce(%{}, fn row, acc ->
      count =
        [row.zh_text, row.pinyin, row.en_text]
        |> Enum.map(&count_text_matches(&1, needle, compact))
        |> Enum.max(fn -> 0 end)

      if count > 0 do
        snippet = row.zh_text || row.en_text || row.pinyin

        Map.update(
          acc,
          row.story_id,
          %{count: count, snippet: snippet, sentence_counts: %{row.sentence_id => count}},
          fn stats ->
            %{
              stats
              | count: stats.count + count,
                snippet: stats.snippet || snippet,
                sentence_counts: Map.put(stats.sentence_counts, row.sentence_id, count)
            }
          end
        )
      else
        acc
      end
    end)
  end

  defp published_search_sentences(nil) do
    Repo.all(
      from s in Sentence,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: st in Story,
        on: st.id == c.story_id,
        where: st.status == "published",
        order_by: [asc: st.id, asc: s.id],
        select: %{
          story_id: st.id,
          sentence_id: s.id,
          zh_text: s.zh_text,
          pinyin: s.pinyin,
          en_text: s.en_text
        }
    )
  end

  defp published_search_sentences([]), do: []

  defp published_search_sentences(story_ids) when is_list(story_ids) do
    Repo.all(
      from s in Sentence,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: st in Story,
        on: st.id == c.story_id,
        where: st.status == "published" and st.id in ^story_ids,
        order_by: [asc: st.id, asc: s.id],
        select: %{
          story_id: st.id,
          sentence_id: s.id,
          zh_text: s.zh_text,
          pinyin: s.pinyin,
          en_text: s.en_text
        }
    )
  end

  defp count_text_matches(nil, _needle, _compact), do: 0

  defp count_text_matches(text, needle, compact) when is_binary(text) do
    normalized = normalize_search_text(text)

    max(
      count_needle(normalized, needle),
      count_needle(compact_search_text(normalized), compact)
    )
  end

  defp count_needle(_text, needle) when needle in [nil, ""], do: 0

  defp count_needle(text, needle) do
    text |> String.split(needle) |> length() |> Kernel.-(1)
  end

  defp merge_content_stats(acc, token_matches) do
    Enum.reduce(token_matches, acc, fn {story_id, stats}, acc ->
      existing = Map.get(acc, story_id, %{count: 0, snippet: nil, title_match?: false})

      Map.put(acc, story_id, %{
        existing
        | count: max(existing.count, stats.count),
          snippet: existing.snippet || stats.snippet
      })
    end)
  end

  defp merge_sentence_fallbacks(acc, sentence_matches, token_matches) do
    Enum.reduce(sentence_matches, acc, fn {story_id, stats}, acc ->
      token_sentence_counts =
        case Map.get(token_matches, story_id) do
          %{sentence_counts: counts} -> counts
          _ -> %{}
        end

      fallback_count =
        stats.sentence_counts
        |> Enum.reject(fn {sentence_id, _count} ->
          Map.has_key?(token_sentence_counts, sentence_id)
        end)
        |> Enum.reduce(0, fn {_sentence_id, count}, total -> total + count end)

      existing = Map.get(acc, story_id, %{count: 0, snippet: nil, title_match?: false})

      if fallback_count > 0 do
        Map.put(acc, story_id, %{
          existing
          | count: existing.count + fallback_count,
            snippet: existing.snippet || stats.snippet
        })
      else
        acc
      end
    end)
  end
end
