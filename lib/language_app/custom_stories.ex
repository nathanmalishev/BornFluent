defmodule LanguageApp.CustomStories do
  @moduledoc """
  Custom stories created by learners from their own word lists.

  A learner submits a story kind (`prompt`, `word_list`, or `known_words`), a
  format (`story` or `dialogue`), plus details and generation settings
  (`hsk_level`, `max_story_tokens`, `vocab_preference`, `voice`).
  The request is persisted as a `LanguageApp.CustomStories.Request`
  (`status: "queued"`), and the credit reservation, request insert, and
  `LanguageApp.Content.Workers.GenerateStoryWorker` job insert on the Oban
  `:content` queue happen atomically in one transaction. A failed enqueue
  leaves no request and does not charge the user.

  Credits cost 1 credit per Chinese word token. At request time the selected
  maximum story length is reserved; once a draft is persisted the charge is
  settled to the story's actual token count and any unused credits are
  refunded. Permanently failed requests release their remaining reservation.

  The worker runs the normal draft -> audio -> verification pipeline with
  `source: "custom"` and `author_id` set. When verification and audio both pass
  the story is auto-published, appears in the community browser
  (`list_community_stories/1`), and the request transitions to `"published"`.
  Permanent generation/verification failures mark the request `"failed"` with
  notes in `error`.

  ## Settings

    * `hsk_level` - target HSK level 1..9. Submitted words must be at or below
      this level (otherwise the form returns a clear error).
    * `max_story_tokens` - maximum story length in Chinese word tokens
      (30..500, default 90). The validator enforces the 30-token minimum and
      the selected maximum. Credits are charged at 1 credit per word token.
    * `vocab_preference` - `"level"` (default) or `"my_words"`.
      `"my_words"` includes the user's saved words (known, learning, and needs
      practice) as preferred vocabulary in the generation prompt
      (`preferred_words/3`).
    * `voice` - Azure voice id from `LanguageApp.Content.Speech.voices/0`,
      applied to every sentence. Missing/invalid values fall back to the
      default voice via `Speech.resolve_voice/1`.

  ## Examples

      {:ok, request} =
        CustomStories.create_request(user.id, %{
          "kind" => "word_list",
          "format" => "story",
          "word_list" => "你好，学习，朋友",
          "hsk_level" => 2,
          "vocab_preference" => "my_words",
          "voice" => "zh-CN-XiaoxiaoNeural"
        })

      # The generation job is already enqueued in the same transaction.
      request.status
  """

  import Ecto.Query

  alias LanguageApp.Accounts.User
  alias LanguageApp.Content.{Speech, StoryLength}
  alias LanguageApp.Languages
  alias LanguageApp.Content.Workers.GenerateStoryWorker
  alias LanguageApp.CustomStories.{Request, Vote, WordPool}
  alias LanguageApp.Library.{Chapter, Story}
  alias LanguageApp.Moderation
  alias LanguageApp.Repo
  alias LanguageApp.Terms
  alias LanguageApp.Vocabulary.{DictionaryEntry, Tag, UserWordProgress, WordTag}

  @default_vocab_preference "level"
  @max_preferred_words 60
  @max_error_length 2000
  @max_target_words 120
  @max_tag_ids 50
  @max_tag_id 9_223_372_036_854_775_807
  @max_target_prompt_chars 2_000

  @doc "Delegates to `LanguageApp.Content.Speech.resolve_voice/1`."
  defdelegate resolve_voice(voice), to: Speech

  @doc """
  Number of credits reserved for a custom story. Credits are charged at one
  credit per Chinese word token, so this is the story's maximum token count
  (or a request's `max_story_tokens`). With no argument it returns the default
  story token length.
  """
  @spec story_credit_cost() :: pos_integer()
  def story_credit_cost, do: StoryLength.default_tokens()

  @spec story_credit_cost(Request.t() | integer()) :: pos_integer()
  def story_credit_cost(%Request{max_story_tokens: max_tokens})
      when is_integer(max_tokens) and max_tokens > 0,
      do: max_tokens

  def story_credit_cost(tokens) when is_integer(tokens) and tokens > 0, do: tokens
  def story_credit_cost(_), do: StoryLength.default_tokens()

  @type community_story :: %{
          story: Story.t(),
          author_username: String.t() | nil,
          word_list: [String.t()],
          upvotes_count: non_neg_integer(),
          upvoted?: boolean()
        }

  ## Requests

  @doc """
  Returns a user-facing changeset for a custom-story request form.
  """
  @spec change_request(Request.t(), map()) :: Ecto.Changeset.t()
  def change_request(request \\ %Request{}, attrs \\ %{}) do
    attrs = normalize_attrs(attrs)
    Request.changeset(request, attrs)
  end

  @doc """
  Creates a queued custom-story request for `user_id`, reserving
  `story_credit_cost/1` credits (1 credit per word of the selected maximum
  story length) atomically in the same transaction. The reservation is settled
  to the generated story's actual token count when its draft is saved.

  Normalizes the submitted word list (splitting on whitespace/punctuation and
  de-duplicating), discards words that are not in the HSK dictionary (or fully
  tokenizable into HSK words) instead of rejecting the request, and validates
  the voice/vocabulary preference. Word count is unlimited and words above the
  chosen HSK level are accepted as part of the word pool (see
  `hsk_level_hint/2` for a non-blocking level suggestion). Unrecognized words
  can be previewed with `word_list_breakdown/1` / `unrecognized_words/1`.

  Returns `{:ok, %Request{}}`, `{:error, changeset}` for validation/credit
  failures, or `{:error, {:enqueue_failed, reason}}` when the generation job
  could not be enqueued (in which case the transaction rolls back the debit and
  request). Insufficient credits add an error on `:credits`; validation failures
  never deduct credits.

  Options: `:enqueue_fun` (default enqueues `GenerateStoryWorker` via Oban);
  mainly used by tests to simulate enqueue failures.
  """
  @spec create_request(integer(), map(), keyword()) ::
          {:ok, Request.t()}
          | {:error, Ecto.Changeset.t()}
          | {:error, {:enqueue_failed, term()}}
  def create_request(user_id, attrs, opts \\ [])
      when is_integer(user_id) and is_map(attrs) do
    attrs = normalize_attrs(attrs)
    language = attrs["language_code"] || "zh"
    default_voice = LanguageApp.Languages.speech(language)[:default_word_voice]

    attrs =
      attrs
      |> Map.put_new("language_code", language)
      |> Map.put_new("kind", "word_list")
      |> Map.put_new("format", "story")
      |> Map.put_new("max_story_tokens", StoryLength.default_tokens())
      |> Map.put_new("vocab_preference", @default_vocab_preference)
      |> Map.put_new("word_list", [])
      |> put_default_voice(default_voice)

    changeset =
      %Request{user_id: user_id}
      |> Request.changeset(attrs)
      |> ensure_user_exists(user_id)
      |> resolve_tag_ids(user_id)
      |> discard_unrecognized_words()
      |> ensure_terms_accepted(user_id)
      |> ensure_known_words_available(user_id)
      |> ensure_word_list_available(user_id)

    if changeset.valid? do
      insert_with_credit_deduction(changeset, user_id, opts)
    else
      {:error, changeset}
    end
  end

  @doc "Gets a request by id, or nil."
  @spec get_request(integer() | term()) :: Request.t() | nil
  def get_request(id) when is_integer(id), do: Repo.get(Request, id)
  def get_request(_), do: nil

  @doc "Gets the request linked to a generated story, or nil."
  @spec get_request_by_story_id(integer() | term()) :: Request.t() | nil
  def get_request_by_story_id(story_id) when is_integer(story_id) do
    Repo.one(
      from r in Request,
        where: r.story_id == ^story_id,
        order_by: [desc: r.updated_at, desc: r.id],
        limit: 1
    )
  end

  def get_request_by_story_id(_), do: nil

  @doc """
  Lists a user's custom-story requests (newest first) with the linked story
  preloaded when present.
  """
  @spec list_user_requests(integer(), keyword()) :: [Request.t()]
  def list_user_requests(user_id, opts \\ []) when is_integer(user_id) do
    limit = Keyword.get(opts, :limit, 10)
    language = Keyword.get(opts, :language)

    query =
      from r in Request,
        where: r.user_id == ^user_id,
        order_by: [desc: r.inserted_at, desc: r.id],
        limit: ^limit,
        preload: [:story]

    query =
      if language in [nil, :all], do: query, else: where(query, [r], r.language_code == ^language)

    Repo.all(query)
  end

  @doc "Marks a request as actively processing and clears prior error notes."
  @spec mark_processing(Request.t()) :: {:ok, Request.t()} | {:error, Ecto.Changeset.t()}
  def mark_processing(%Request{} = request) do
    update_status(request, "processing", %{error: nil})
  end

  @doc """
  Links the request to its latest generated draft while staying processing.

  Options: `:broadcast` (default `true`). Set to `false` when the update runs
  inside a transaction and the caller will broadcast after commit.
  """
  @spec attach_story(Request.t(), integer(), keyword()) ::
          {:ok, Request.t()} | {:error, Ecto.Changeset.t()}
  def attach_story(%Request{} = request, story_id, opts \\ [])
      when is_integer(story_id) do
    update_status(request, "processing", %{story_id: story_id, error: nil}, opts)
  end

  @doc "Broadcasts a request update to subscribers (e.g. after a transaction commits)."
  @spec broadcast_request_update(Request.t()) :: :ok
  def broadcast_request_update(%Request{} = request) do
    broadcast_request(request)
  end

  @doc """
  Marks a request failed with bounded error notes, refunding any remaining
  recorded credit charge atomically in the same transaction. Broadcasts the
  failed request update only after the transaction commits.
  """
  @spec mark_failed(Request.t() | Story.t(), term()) ::
          {:ok, Request.t()} | {:error, Ecto.Changeset.t()} | :ok
  def mark_failed(%Request{} = request, notes) do
    result =
      Repo.transaction(fn ->
        current = Repo.get(Request, request.id) || request
        refund = effective_credits_charged(current)

        if refund > 0 do
          {updated, _} =
            Repo.update_all(
              from(u in User, where: u.id == ^current.user_id),
              inc: [credits: refund]
            )

          if updated == 0 do
            Repo.rollback(:user_not_found)
          end
        end

        changeset =
          Request.internal_changeset(current, %{
            status: "failed",
            error: truncate(notes),
            credits_charged: 0
          })

        case Repo.update(changeset) do
          {:ok, failed} -> failed
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end)

    case result do
      {:ok, failed} ->
        broadcast_request(failed)
        {:ok, failed}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def mark_failed(%Story{} = story, notes) do
    mark_failed_for_story(story, notes)
  end

  @doc "Marks the request linked to a story as published (idempotent)."
  @spec mark_published_for_story(Story.t()) :: :ok
  def mark_published_for_story(%Story{} = story) do
    case get_request_by_story_id(story.id) do
      nil ->
        :ok

      %Request{status: "published"} ->
        :ok

      %Request{} = request ->
        _ = update_status(request, "published", %{story_id: story.id, error: nil})
        :ok
    end
  end

  @doc "Marks the request linked to a story as failed with notes."
  @spec mark_failed_for_story(Story.t(), term()) :: :ok
  def mark_failed_for_story(%Story{} = story, notes) do
    case get_request_by_story_id(story.id) do
      nil ->
        :ok

      %Request{} = request ->
        _ = mark_failed(request, notes)
        :ok
    end
  end

  ## Word-list / preference helpers

  @doc """
  Parses raw word-list input (string separated by whitespace/commas/newlines,
  or a list) into a de-duplicated list of Han-word strings.
  """
  @spec parse_word_list(term(), keyword()) :: [String.t()]
  def parse_word_list(input, opts \\ []), do: WordPool.parse(input, opts)

  @doc """
  Parses raw word-list input and splits it into recognized and unrecognized
  words, preserving order.

  Recognized words are in the HSK dictionary (or tokenize completely into HSK
  dictionary words); unrecognized words are discarded from custom-story
  requests and shown to the learner as an "Unrecognized words" list.

  Returns `%{recognized: [String.t()], unrecognized: [String.t()]}`.
  """
  @spec word_list_breakdown(term(), keyword()) :: %{
          recognized: [String.t()],
          unrecognized: [String.t()]
        }
  def word_list_breakdown(input, opts \\ []) do
    {recognized, unrecognized} =
      input
      |> parse_word_list(opts)
      |> WordPool.partition_recognized(opts)

    %{recognized: recognized, unrecognized: unrecognized}
  end

  @doc """
  Returns the parsed words from raw word-list input that are not recognized in
  the HSK dictionary (or tokenizable entirely into HSK words).
  """
  @spec unrecognized_words(term(), keyword()) :: [String.t()]
  def unrecognized_words(input, opts \\ []), do: word_list_breakdown(input, opts).unrecognized

  @doc """
  Returns a non-blocking suggestion when a submitted word list contains words
  above the selected HSK level.

  Returns `nil` when no words are above the selected level, otherwise:

      %{
        selected_level: 1,
        suggested_level: 5,
        above_words: ["\u90bb\u5c45"],
        above_count: 1
      }
  """
  @spec hsk_level_hint(term(), term(), keyword()) :: map() | nil
  def hsk_level_hint(word_list, selected_level, opts \\ []) do
    words = parse_word_list(word_list, opts)
    selected_level = parse_hsk_level(selected_level, Keyword.get(opts, :language, "zh"))

    if words == [] or is_nil(selected_level) do
      nil
    else
      levels = WordPool.levels_by_word(words, opts)

      above_words =
        Enum.filter(words, fn word ->
          word_level = Map.get(levels, word)
          is_integer(word_level) and word_level > selected_level
        end)

      max_level =
        levels
        |> Map.values()
        |> Enum.filter(&is_integer/1)
        |> Enum.max(fn -> nil end)

      if is_integer(max_level) and max_level > selected_level do
        %{
          selected_level: selected_level,
          suggested_level: max_level,
          above_words: above_words,
          above_count: length(above_words)
        }
      end
    end
  end

  @doc """
  Returns words from the user's word list for `kind: "known_words"` custom
  stories.

  Without `:tag_ids`, returns all saved words (any status except `"new"`) at or
  below `level`, ordered by frequency then form. With `:tag_ids`, returns every
  dictionary word attached to those owned categories (regardless of HSK/CEFR
  level), with at-or-below-level words first, then higher-level words, then
  unlevelled entries. The tag filter lets learners generate a story from a
  selected category such as "animals" or "clothes".

  Options: `:language` (default `"zh"`), `:tag_ids` (list of user-owned tag
  ids). Unknown/foreign tag ids are ignored; tag ids are validated by
  `create_request/3`, and `known_words/3` only reads rows owned by `user_id`.
  """
  @spec known_words(integer(), 1..9, keyword()) :: [String.t()]
  def known_words(user_id, level, opts \\ [])
      when is_integer(user_id) and level in 1..9 do
    language = Keyword.get(opts, :language, "zh")
    tag_ids = opts |> Keyword.get(:tag_ids, []) |> normalize_tag_ids()

    if tag_ids == [] do
      Repo.all(
        from p in UserWordProgress,
          join: d in DictionaryEntry,
          on: d.id == p.dictionary_entry_id,
          where:
            p.user_id == ^user_id and p.status != "new" and not is_nil(d.hsk_level) and
              d.hsk_level <= ^level and d.language_code == ^language,
          distinct: true,
          order_by: [asc_nulls_last: d.frequency_rank, asc: d.simplified],
          select: d.simplified
      )
    else
      tagged_words(user_id, tag_ids, language: language, level: level)
    end
  end

  @doc """
  Returns every dictionary word in the user's selected vocabulary categories
  (tags), ordered by level then frequency then form. Only tags owned by
  `user_id` are considered.
  """
  @spec tagged_words(integer(), [integer()], keyword()) :: [String.t()]
  def tagged_words(user_id, tag_ids, opts \\ [])
      when is_integer(user_id) and is_list(tag_ids) do
    language = Keyword.get(opts, :language, "zh")
    tag_ids = normalize_tag_ids(tag_ids)

    if tag_ids == [] do
      []
    else
      owned_ids =
        Repo.all(
          from t in Tag,
            where: t.user_id == ^user_id and t.id in ^tag_ids,
            select: t.id
        )

      if owned_ids == [] do
        []
      else
        target_level = Keyword.get(opts, :level)

        rows =
          Repo.all(
            from p in UserWordProgress,
              join: d in DictionaryEntry,
              on: d.id == p.dictionary_entry_id,
              join: wt in WordTag,
              on: wt.user_word_progress_id == p.id,
              where:
                p.user_id == ^user_id and p.status != "new" and d.language_code == ^language and
                  wt.tag_id in ^owned_ids,
              select: {d.simplified, d.hsk_level, d.frequency_rank}
          )

        rows
        |> Enum.sort_by(fn {simplified, hsk_level, frequency_rank} ->
          level_rank =
            cond do
              is_integer(target_level) and is_integer(hsk_level) and hsk_level <= target_level ->
                0

              is_integer(target_level) and is_integer(hsk_level) ->
                1

              is_integer(target_level) ->
                2

              true ->
                0
            end

          {level_rank, frequency_rank || 1_000_000_000, hsk_level || 99, simplified}
        end)
        |> Enum.uniq_by(fn {simplified, _level, _freq} -> simplified end)
        |> Enum.map(fn {simplified, _level, _freq} -> simplified end)
      end
    end
  end

  @doc """
  Lists the user's vocabulary categories (tags) with the number of dictionary
  words each contains in the selected language, for category pickers.
  """
  @spec tag_options(integer(), keyword()) :: [
          %{id: integer(), name: String.t(), count: non_neg_integer()}
        ]
  def tag_options(user_id, opts \\ []) when is_integer(user_id) do
    language = Keyword.get(opts, :language, "zh")

    Repo.all(
      from t in Tag,
        left_join: wt in WordTag,
        on: wt.tag_id == t.id,
        left_join: p in UserWordProgress,
        on:
          p.id == wt.user_word_progress_id and p.user_id == ^user_id and
            p.status != "new",
        left_join: d in DictionaryEntry,
        on: d.id == p.dictionary_entry_id and d.language_code == ^language,
        where: t.user_id == ^user_id,
        group_by: [t.id, t.name],
        order_by: [asc: t.name, asc: t.id],
        select: %{
          id: t.id,
          name: t.name,
          count: count(d.id, :distinct)
        }
    )
  end

  @doc """
  Caps a custom story's target word list to a number that can realistically fit
  within `max_story_tokens` while preserving the given priority order.
  """
  @spec feasible_target_words([String.t()], integer() | nil) :: [String.t()]
  def feasible_target_words(words, max_story_tokens) when is_list(words) do
    max_tokens =
      if is_integer(max_story_tokens),
        do: max_story_tokens,
        else: StoryLength.default_tokens()

    cap = max(10, min(@max_target_words, div(max_tokens, 2)))

    words
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(&String.slice(&1, 0, 40))
    |> Enum.uniq()
    |> Enum.take(cap)
    |> Enum.reduce_while({[], 0}, fn word, {acc, chars} ->
      next_chars = chars + String.length(word)

      if next_chars <= @max_target_prompt_chars do
        {:cont, {[word | acc], next_chars}}
      else
        {:cont, {acc, chars}}
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  def feasible_target_words(_words, _max_story_tokens), do: []

  @doc """
  Returns up to 60 preferred words from the user's saved vocabulary for the
  chosen `vocab_preference` and HSK `level`.

    * `"my_words"` - words from the user's word list with status `"known"`,
      `"learning"`, or `"needs_practice"`
    * `"level"` / anything else - `[]`

  Legacy `"known"`/`"learning"` values from older requests are treated like
  `"my_words"`.
  """
  @spec preferred_words(integer(), term(), 1..9, keyword()) :: [String.t()]
  def preferred_words(user_id, preference, level, opts \\ [])
      when is_integer(user_id) and level in 1..9 do
    language = Keyword.get(opts, :language, "zh")

    statuses =
      case preference do
        value when value in ["my_words", "known", "learning"] ->
          ["known", "learning", "needs_practice"]

        _ ->
          nil
      end

    case statuses do
      nil ->
        []

      statuses ->
        Repo.all(
          from p in UserWordProgress,
            join: d in DictionaryEntry,
            on: d.id == p.dictionary_entry_id,
            where:
              p.user_id == ^user_id and p.status in ^statuses and not is_nil(d.hsk_level) and
                d.hsk_level <= ^level and d.language_code == ^language,
            distinct: true,
            order_by: [desc: p.updated_at, desc: p.id],
            limit: ^@max_preferred_words,
            select: d.simplified
        )
    end
  end

  ## Community browser

  @doc """
  Lists published community stories (user-generated, `source: "custom"`),
  newest published first, optionally filtered by discrete HSK level.

  Each entry is `%{story: %Story{}, author_username: String.t() | nil,
  word_list: [String.t()], upvotes_count: integer,
  upvoted?: boolean}` with `story.chapters` preloaded in position order.

  Options:

    * `:viewer_id` - user id used to set `upvoted?` for each story and to
      exclude stories by authors that viewer has blocked
  """
  @spec list_community_stories(integer() | String.t() | nil, keyword()) :: [community_story()]
  def list_community_stories(level \\ nil, opts \\ []) do
    chapters_query = from c in Chapter, order_by: c.position
    language = Keyword.get(opts, :language, "zh")
    viewer_id = Keyword.get(opts, :viewer_id)

    Story
    |> where([s], s.status == "published" and s.source == "custom")
    |> filter_language(language)
    |> filter_hsk_level(level)
    |> exclude_blocked_authors(viewer_id)
    |> order_by([s], desc_nulls_last: s.published_at, desc: s.id)
    |> preload([:author, chapters: ^chapters_query])
    |> Repo.all()
    |> decorate_community_stories(viewer_id)
  end

  @doc """
  Lists published community stories liked (upvoted) by `user_id`, most
  recently liked first, optionally filtered by discrete HSK level.

  Entries use the same shape as `list_community_stories/2` with `upvoted?`
  always true. Stories whose author is blocked by `user_id` are excluded.
  """
  @spec list_liked_community_stories(integer(), integer() | String.t() | nil, keyword()) ::
          [community_story()]
  def list_liked_community_stories(user_id, level \\ nil, opts \\ [])
      when is_integer(user_id) do
    chapters_query = from c in Chapter, order_by: c.position
    language = Keyword.get(opts, :language, "zh")

    Story
    |> join(:inner, [s], v in Vote, on: v.story_id == s.id and v.user_id == ^user_id)
    |> where([s], s.status == "published" and s.source == "custom")
    |> filter_language(language)
    |> filter_hsk_level(level)
    |> exclude_blocked_authors(user_id)
    |> order_by([s, v], desc: v.inserted_at, desc: s.id)
    |> preload([:author, chapters: ^chapters_query])
    |> Repo.all()
    |> decorate_community_stories(user_id)
  end

  defp decorate_community_stories([], _viewer_id), do: []

  defp decorate_community_stories(stories, viewer_id) do
    story_ids = Enum.map(stories, & &1.id)
    word_lists_by_story = word_lists_by_story_id(story_ids)
    counts_by_story = upvote_counts_by_story_id(story_ids)
    upvoted_story_ids = upvoted_story_ids(story_ids, viewer_id)

    Enum.map(stories, fn story ->
      %{
        story: story,
        author_username: story.author && story.author.username,
        word_list: Map.get(word_lists_by_story, story.id, []),
        upvotes_count: Map.get(counts_by_story, story.id, 0),
        upvoted?: MapSet.member?(upvoted_story_ids, story.id)
      }
    end)
  end

  @doc """
  Returns sorted distinct HSK levels present among published community stories.

  Options: `:language` and optional `:viewer_id` (excludes blocked authors).
  """
  @spec list_community_hsk_levels(keyword()) :: [integer()]
  def list_community_hsk_levels(opts \\ []) do
    language = Keyword.get(opts, :language, "zh")
    viewer_id = Keyword.get(opts, :viewer_id)

    Story
    |> where([s], s.status == "published" and s.source == "custom")
    |> filter_language(language)
    |> exclude_blocked_authors(viewer_id)
    |> distinct(true)
    |> select([s], s.hsk_level)
    |> order_by([s], s.hsk_level)
    |> Repo.all()
  end

  @doc """
  Returns `{hsk_level, count}` pairs for published community stories, counting
  only stories visible to the optional `:viewer_id` (blocked authors excluded).
  """
  @spec community_level_counts(keyword()) :: [{integer(), non_neg_integer()}]
  def community_level_counts(opts \\ []) do
    language = Keyword.get(opts, :language, "zh")
    viewer_id = Keyword.get(opts, :viewer_id)

    Story
    |> where([s], s.status == "published" and s.source == "custom")
    |> filter_language(language)
    |> exclude_blocked_authors(viewer_id)
    |> group_by([s], s.hsk_level)
    |> select([s], {s.hsk_level, count(s.id)})
    |> Repo.all()
  end

  defp exclude_blocked_authors(query, viewer_id) when is_integer(viewer_id) do
    blocked = Moderation.blocked_usernames(viewer_id)

    if MapSet.size(blocked) == 0 do
      query
    else
      names = MapSet.to_list(blocked)

      blocked_author_ids =
        from u in User,
          where: u.username in ^names,
          select: u.id

      where(
        query,
        [s],
        is_nil(s.author_id) or s.author_id not in subquery(blocked_author_ids)
      )
    end
  end

  defp exclude_blocked_authors(query, _viewer_id), do: query

  ## Story upvotes

  @doc "Returns the number of upvotes for a story."
  @spec upvotes_count(integer()) :: non_neg_integer()
  def upvotes_count(story_id) when is_integer(story_id) do
    Repo.one(
      from v in Vote,
        where: v.story_id == ^story_id,
        select: count(v.id)
    )
  end

  @doc "True when `user_id` has upvoted `story_id`."
  @spec upvoted?(integer(), integer() | nil) :: boolean()
  def upvoted?(story_id, user_id) when is_integer(story_id) and is_integer(user_id) do
    Repo.exists?(
      from v in Vote,
        where: v.story_id == ^story_id and v.user_id == ^user_id
    )
  end

  def upvoted?(_story_id, _user_id), do: false

  @doc """
  Adds an upvote for `user_id` on a published custom story, or removes it if it
  already exists.

  Returns `{:ok, %{upvoted?: boolean(), upvotes_count: integer()}}` or
  `{:error, reason}` when the story is missing/not votable or the user does not
  exist.
  """
  @spec toggle_upvote(integer(), integer()) ::
          {:ok, %{upvoted?: boolean(), upvotes_count: non_neg_integer()}} | {:error, term()}
  def toggle_upvote(story_id, user_id) when is_integer(story_id) and is_integer(user_id) do
    with {:ok, _story} <- fetch_votable_story(story_id),
         {:ok, _user} <- fetch_existing_user(user_id) do
      result =
        Repo.transaction(fn ->
          case Repo.get_by(Vote, story_id: story_id, user_id: user_id) do
            nil ->
              case %Vote{}
                   |> Vote.changeset(%{story_id: story_id, user_id: user_id})
                   |> Repo.insert() do
                {:ok, _vote} -> true
                {:error, changeset} -> Repo.rollback({:vote_create_failed, changeset})
              end

            %Vote{} = vote ->
              case Repo.delete(vote) do
                {:ok, _vote} -> false
                {:error, changeset} -> Repo.rollback({:vote_delete_failed, changeset})
              end
          end
        end)

      case result do
        {:ok, upvoted?} ->
          broadcast_community()
          {:ok, %{upvoted?: upvoted?, upvotes_count: upvotes_count(story_id)}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def toggle_upvote(_story_id, _user_id), do: {:error, :invalid_input}

  @doc """
  Settles a request's reserved credits to the generated story's actual token
  count (1 credit per Chinese word token), refunding or charging the
  difference atomically.

  Increasing the recorded charge (e.g. a longer regeneration) requires the
  user to have enough available credits; otherwise the settlement returns
  `{:error, :insufficient_credits}` rather than creating a negative balance.
  Legacy queued/processing requests that paid the old one-credit price are
  treated as having a one-credit charge preserved.
  """
  @spec settle_credit_charge(Request.t(), non_neg_integer()) ::
          {:ok, Request.t()} | {:error, :insufficient_credits}
  def settle_credit_charge(%Request{} = request, actual_tokens)
      when is_integer(actual_tokens) and actual_tokens >= 0 do
    current = Repo.get(Request, request.id) || request
    already_charged = effective_credits_charged(current)
    delta = already_charged - actual_tokens

    cond do
      delta > 0 ->
        Repo.update_all(
          from(u in User, where: u.id == ^current.user_id),
          inc: [credits: delta]
        )

        update_recorded_charge(current, actual_tokens)
        {:ok, %{current | credits_charged: actual_tokens}}

      delta < 0 ->
        extra = -delta

        {updated, _} =
          Repo.update_all(
            from(u in User,
              where: u.id == ^current.user_id and u.credits >= ^extra
            ),
            inc: [credits: -extra]
          )

        if updated == 0 do
          {:error, :insufficient_credits}
        else
          update_recorded_charge(current, actual_tokens)
          {:ok, %{current | credits_charged: actual_tokens}}
        end

      true ->
        update_recorded_charge(current, actual_tokens)
        {:ok, %{current | credits_charged: actual_tokens}}
    end
  end

  defp update_recorded_charge(current, actual_tokens) do
    Repo.update_all(
      from(r in Request, where: r.id == ^current.id),
      set: [credits_charged: actual_tokens]
    )
  end

  defp effective_credits_charged(%Request{credits_charged: charged, status: status})
       when charged in [nil, 0] and status in ["queued", "processing"],
       do: 1

  defp effective_credits_charged(%Request{credits_charged: charged}), do: charged || 0

  @doc "Subscribe a process to updates for a user's custom requests."
  @spec subscribe_user(integer()) :: :ok
  def subscribe_user(user_id) when is_integer(user_id) do
    Phoenix.PubSub.subscribe(LanguageApp.PubSub, "custom_requests:user:#{user_id}")
  end

  @doc "Subscribe a process to community story publish updates."
  @spec subscribe_community() :: :ok
  def subscribe_community do
    Phoenix.PubSub.subscribe(LanguageApp.PubSub, "community_stories")
  end

  ## Internal

  defp insert_with_credit_deduction(changeset, user_id, opts) do
    enqueue_fun = Keyword.get(opts, :enqueue_fun, &enqueue_generation_job/1)
    cost = Ecto.Changeset.get_field(changeset, :max_story_tokens)

    result =
      Repo.transaction(fn ->
        {updated, _} =
          Repo.update_all(
            from(u in User,
              where: u.id == ^user_id and u.credits >= ^cost
            ),
            inc: [credits: -cost]
          )

        if updated == 0 do
          Repo.rollback(
            Ecto.Changeset.add_error(
              changeset,
              :credits,
              "not enough credits — a story of up to #{cost} words costs #{cost} credits (1 credit per word); lower the maximum story length or add credits"
            )
          )
        end

        changeset = Ecto.Changeset.put_change(changeset, :credits_charged, cost)

        case Repo.insert(changeset) do
          {:ok, request} ->
            case enqueue_fun.(request) do
              :ok -> request
              {:ok, _job} -> request
              {:error, reason} -> Repo.rollback({:enqueue_failed, reason})
            end

          {:error, changeset} ->
            Repo.rollback(changeset)
        end
      end)

    case result do
      {:ok, request} -> {:ok, request}
      {:error, reason} -> {:error, reason}
    end
  end

  defp enqueue_generation_job(%Request{} = request) do
    result =
      %{"request_id" => request.id}
      |> GenerateStoryWorker.new()
      |> Oban.insert()

    case result do
      {:ok, _job} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp update_status(%Request{} = request, status, attrs, opts \\ []) do
    attrs = Map.put(attrs, :status, status)

    case request |> Request.internal_changeset(attrs) |> Repo.update() do
      {:ok, updated} ->
        if Keyword.get(opts, :broadcast, true), do: broadcast_request(updated)
        if status == "published", do: broadcast_community()
        {:ok, updated}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  defp broadcast_request(%Request{} = request) do
    Phoenix.PubSub.broadcast(
      LanguageApp.PubSub,
      "custom_requests:user:#{request.user_id}",
      {:custom_request_updated, request}
    )
  end

  defp broadcast_community do
    Phoenix.PubSub.broadcast(
      LanguageApp.PubSub,
      "community_stories",
      {:community_stories_updated}
    )
  end

  defp fetch_votable_story(story_id) do
    case Repo.get(Story, story_id) do
      %Story{status: "published", source: "custom"} = story -> {:ok, story}
      _ -> {:error, :not_found}
    end
  end

  defp fetch_existing_user(user_id) do
    case Repo.get(User, user_id) do
      %User{} = user -> {:ok, user}
      _ -> {:error, :user_not_found}
    end
  end

  defp upvote_counts_by_story_id([]), do: %{}

  defp upvote_counts_by_story_id(story_ids) do
    Repo.all(
      from v in Vote,
        where: v.story_id in ^story_ids,
        group_by: v.story_id,
        select: {v.story_id, count(v.id)}
    )
    |> Map.new()
  end

  defp upvoted_story_ids(_story_ids, nil), do: MapSet.new()

  defp upvoted_story_ids(story_ids, user_id) when is_integer(user_id) do
    Repo.all(
      from v in Vote,
        where: v.story_id in ^story_ids and v.user_id == ^user_id,
        select: v.story_id
    )
    |> MapSet.new()
  end

  defp parse_hsk_level(level, language), do: Languages.parse_level(language, level)

  defp word_lists_by_story_id([]), do: %{}

  defp word_lists_by_story_id(story_ids) do
    Repo.all(
      from r in Request,
        where: r.story_id in ^story_ids,
        order_by: [desc: r.updated_at, desc: r.id]
    )
    |> Enum.uniq_by(& &1.story_id)
    |> Map.new(fn request -> {request.story_id, request.word_list || []} end)
  end

  defp resolve_tag_ids(%Ecto.Changeset{valid?: false} = changeset, _user_id), do: changeset

  defp resolve_tag_ids(changeset, user_id) do
    requested = Ecto.Changeset.get_field(changeset, :tag_ids) || []
    requested = normalize_tag_ids(requested)

    if requested == [] do
      Ecto.Changeset.put_change(changeset, :tag_ids, [])
    else
      owned =
        Repo.all(
          from t in Tag,
            where: t.user_id == ^user_id and t.id in ^requested,
            select: t.id
        )

      valid = Enum.filter(requested, &(&1 in owned))

      if valid == [] do
        Ecto.Changeset.add_error(
          changeset,
          :tag_ids,
          "the selected categories are no longer available"
        )
      else
        Ecto.Changeset.put_change(changeset, :tag_ids, valid)
      end
    end
  end

  defp discard_unrecognized_words(%Ecto.Changeset{valid?: false} = changeset), do: changeset

  defp discard_unrecognized_words(changeset) do
    if Ecto.Changeset.get_field(changeset, :kind) == "word_list" do
      language = Ecto.Changeset.get_field(changeset, :language_code) || "zh"

      {recognized, _unrecognized} =
        changeset
        |> Ecto.Changeset.get_field(:word_list)
        |> parse_word_list(language: language)
        |> WordPool.partition_recognized(language: language)

      Ecto.Changeset.put_change(changeset, :word_list, recognized)
    else
      changeset
    end
  end

  defp normalize_attrs(attrs) when is_map(attrs) do
    normalized =
      [
        "language_code",
        "kind",
        "format",
        "prompt",
        "title",
        "hsk_level",
        "max_story_tokens",
        "vocab_preference",
        "voice",
        "word_list",
        "tag_ids"
      ]
      |> Enum.reduce(%{}, fn key, acc ->
        case fetch_attr(attrs, key) do
          {:ok, value} ->
            Map.put(acc, key, normalize_attr(key, value))

          :error ->
            case key do
              "tag_ids" ->
                case fetch_tag_ids_attr(attrs) do
                  {:ok, value} -> Map.put(acc, key, normalize_attr(key, value))
                  :error -> acc
                end

              _ ->
                acc
            end
        end
      end)

    case Map.fetch(normalized, "word_list") do
      {:ok, value} ->
        language = normalized["language_code"] || "zh"
        Map.put(normalized, "word_list", parse_word_list(value, language: language))

      :error ->
        normalized
    end
  end

  defp normalize_attrs(_), do: %{}

  defp normalize_attr("language_code", value) do
    case trim_blank(value) do
      nil -> "zh"
      trimmed -> LanguageApp.Languages.code_or_default(trimmed)
    end
  end

  defp normalize_attr("title", value), do: trim_blank(value)

  defp normalize_attr("prompt", value), do: trim_blank(value)

  defp normalize_attr("kind", value), do: trim_blank(value) || "word_list"

  defp normalize_attr("format", value), do: trim_blank(value) || "story"

  defp normalize_attr("word_list", value), do: value

  defp normalize_attr("tag_ids", value), do: normalize_tag_ids_attr(value)

  defp normalize_attr("vocab_preference", value) do
    case trim_blank(value) do
      nil -> @default_vocab_preference
      trimmed -> trimmed
    end
  end

  defp normalize_attr("voice", value), do: trim_blank(value)

  defp normalize_attr("hsk_level", value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, _} -> int
      :error -> nil
    end
  end

  defp normalize_attr("max_story_tokens", value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, _} -> int
      :error -> nil
    end
  end

  defp normalize_attr(_key, value), do: value

  defp put_default_voice(attrs, default_voice) do
    case attrs["voice"] do
      value when is_binary(value) ->
        case String.trim(value) do
          "" -> Map.put(attrs, "voice", default_voice)
          _ -> attrs
        end

      _ ->
        Map.put(attrs, "voice", default_voice)
    end
  end

  defp fetch_attr(attrs, key) do
    cond do
      Map.has_key?(attrs, key) -> {:ok, Map.get(attrs, key)}
      Map.has_key?(attrs, attr_atom(key)) -> {:ok, Map.get(attrs, attr_atom(key))}
      true -> :error
    end
  end

  defp attr_atom("language_code"), do: :language_code
  defp attr_atom("kind"), do: :kind
  defp attr_atom("format"), do: :format
  defp attr_atom("prompt"), do: :prompt
  defp attr_atom("title"), do: :title
  defp attr_atom("hsk_level"), do: :hsk_level
  defp attr_atom("max_story_tokens"), do: :max_story_tokens
  defp attr_atom("vocab_preference"), do: :vocab_preference
  defp attr_atom("voice"), do: :voice
  defp attr_atom("word_list"), do: :word_list
  defp attr_atom("tag_ids"), do: :tag_ids

  defp fetch_tag_ids_attr(attrs) do
    cond do
      Map.has_key?(attrs, "tag_ids") -> {:ok, Map.get(attrs, "tag_ids")}
      Map.has_key?(attrs, "tagIds") -> {:ok, Map.get(attrs, "tagIds")}
      Map.has_key?(attrs, :tag_ids) -> {:ok, Map.get(attrs, :tag_ids)}
      Map.has_key?(attrs, :tagIds) -> {:ok, Map.get(attrs, :tagIds)}
      true -> :error
    end
  end

  defp normalize_tag_ids_attr(nil), do: []

  defp normalize_tag_ids_attr(value) when is_list(value) do
    parsed = Enum.map(value, &parse_tag_id/1)

    if length(value) <= @max_tag_ids and Enum.all?(parsed, &is_integer/1) do
      parsed |> Enum.uniq() |> Enum.take(@max_tag_ids)
    else
      :invalid
    end
  end

  defp normalize_tag_ids_attr(value) when is_binary(value) do
    tokens = String.split(value, [",", " "], trim: true)
    parsed = Enum.map(tokens, &parse_tag_id/1)

    if length(tokens) <= @max_tag_ids and Enum.all?(parsed, &is_integer/1) do
      parsed |> Enum.uniq() |> Enum.take(@max_tag_ids)
    else
      :invalid
    end
  end

  defp normalize_tag_ids_attr(_value), do: :invalid

  defp normalize_tag_ids(value) when is_list(value) do
    value
    |> Enum.map(&parse_tag_id/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.take(@max_tag_ids)
  end

  defp normalize_tag_ids(value) when is_binary(value) do
    value
    |> String.split([",", " "], trim: true)
    |> normalize_tag_ids()
  end

  defp normalize_tag_ids(_), do: []

  defp parse_tag_id(id) when is_integer(id) and id > 0 and id <= @max_tag_id, do: id

  defp parse_tag_id(id) when is_binary(id) do
    case Integer.parse(String.trim(id)) do
      {int, ""} when int > 0 and int <= @max_tag_id -> int
      _ -> nil
    end
  end

  defp parse_tag_id(_), do: nil

  defp trim_blank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp trim_blank(_), do: nil

  defp truncate(value) when is_binary(value) do
    if String.length(value) > @max_error_length do
      String.slice(value, 0, @max_error_length)
    else
      value
    end
  end

  defp truncate(value), do: value |> inspect(limit: 50) |> truncate()

  defp ensure_user_exists(%Ecto.Changeset{valid?: false} = changeset, _user_id), do: changeset

  defp ensure_user_exists(changeset, user_id) do
    if Repo.get(User, user_id) do
      changeset
    else
      Ecto.Changeset.add_error(changeset, :user_id, "does not exist")
    end
  end

  defp ensure_terms_accepted(%Ecto.Changeset{valid?: false} = changeset, _user_id), do: changeset

  defp ensure_terms_accepted(changeset, user_id) do
    if Terms.user_accepted?(Repo.get(User, user_id)) do
      changeset
    else
      Ecto.Changeset.add_error(
        changeset,
        :terms_accepted,
        "must accept the Terms of Service before generating a custom story"
      )
    end
  end

  defp ensure_word_list_available(%Ecto.Changeset{valid?: false} = changeset, _user_id),
    do: changeset

  defp ensure_word_list_available(changeset, user_id) do
    kind = Ecto.Changeset.get_field(changeset, :kind)
    words = Ecto.Changeset.get_field(changeset, :word_list) || []
    tag_ids = Ecto.Changeset.get_field(changeset, :tag_ids) || []
    language = Ecto.Changeset.get_field(changeset, :language_code) || "zh"

    if kind == "word_list" and words == [] and tag_ids != [] do
      if tagged_words(user_id, tag_ids, language: language) != [] do
        changeset
      else
        Ecto.Changeset.add_error(
          changeset,
          :word_list,
          "the selected categories have no words in your word list — add some words or choose different categories"
        )
      end
    else
      changeset
    end
  end

  defp ensure_known_words_available(%Ecto.Changeset{valid?: false} = changeset, _user_id),
    do: changeset

  defp ensure_known_words_available(changeset, user_id) do
    if Ecto.Changeset.get_field(changeset, :kind) == "known_words" do
      level = Ecto.Changeset.get_field(changeset, :hsk_level)
      language = Ecto.Changeset.get_field(changeset, :language_code) || "zh"
      tag_ids = Ecto.Changeset.get_field(changeset, :tag_ids) || []
      label = LanguageApp.Languages.level_label(language, level)

      words =
        if is_integer(level) do
          known_words(user_id, level, language: language, tag_ids: tag_ids)
        else
          []
        end

      cond do
        words != [] ->
          changeset

        tag_ids != [] ->
          Ecto.Changeset.add_error(
            changeset,
            :kind,
            "the selected categories have no words in your word list — choose different categories or add words first"
          )

        true ->
          Ecto.Changeset.add_error(
            changeset,
            :kind,
            "you need at least one word in your word list at or below #{label} — save some words first"
          )
      end
    else
      changeset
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
end
