defmodule LanguageApp.Library.ListeningMisses do
  @moduledoc """
  Persistent listening-game review queue.

  `record_result/4` tracks sentences the learner did not get right (score below
  the passing threshold) and clears them once the learner passes them in a
  later game. `list_focus_sentence_ids/3` returns the unresolved misses for a
  level and language, oldest first, so the next game can ask them before adding
  fresh sentences. `missed_counts/2` reports queued review counts per level for
  the setup screen, optionally filtered by `:language`.

  Miss updates use an atomic upsert increment so overlapping failed grades
  preserve every increment. Passes and persistence failures are also shared
  ordering state with sync via durable tombstones and the per-user sync
  revision.
  """

  import Ecto.Query

  alias LanguageApp.Library.{
    Chapter,
    Sentence,
    Story,
    UserListeningMiss,
    UserListeningMissTombstone
  }

  alias LanguageApp.MobileAPI.SyncRevision
  alias LanguageApp.Repo

  @default_passing_score 80
  @levels 1..9

  @doc """
  Records a graded listening answer.

  Scores below `:passing_score` (default 80) create or update a miss; passing
  scores clear any existing miss for that sentence and record a clear
  tombstone. Both paths bump the durable sync revision in the same transaction.
  """
  @spec record_result(integer(), integer(), integer(), keyword()) ::
          {:ok, UserListeningMiss.t() | :cleared}
          | {:error, Ecto.Changeset.t() | term()}
  def record_result(user_id, sentence_id, score, opts \\ [])
      when is_integer(user_id) and is_integer(sentence_id) and is_integer(score) do
    passing_score = Keyword.get(opts, :passing_score, @default_passing_score)
    now = Keyword.get(opts, :now, DateTime.utc_now()) |> DateTime.truncate(:second)

    cond do
      score < 0 or score > 100 ->
        {:error, invalid_score_changeset(score, now)}

      score >= passing_score ->
        case transaction(fn ->
               _ = SyncRevision.current(user_id)
               clear_miss(user_id, sentence_id, now)
               put_tombstone(user_id, sentence_id, now)
               SyncRevision.bump(user_id)
               :cleared
             end) do
          {:ok, :cleared} -> {:ok, :cleared}
          {:error, reason} -> {:error, reason}
        end

      true ->
        case transaction(fn ->
               _ = SyncRevision.current(user_id)

               case record_miss(user_id, sentence_id, score, now) do
                 {:ok, miss} ->
                   delete_tombstone(user_id, sentence_id)
                   SyncRevision.bump(user_id)
                   miss

                 {:error, changeset} ->
                   Repo.rollback(changeset)
               end
             end) do
          {:ok, miss} -> {:ok, miss}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp transaction(fun) do
    Repo.transaction(fun)
  rescue
    _error in [
      Ecto.ConstraintError,
      Ecto.Query.CastError,
      Ecto.InvalidChangesetError,
      DBConnection.ConnectionError,
      Exqlite.Error
    ] ->
      {:error, :persistence_failed}
  end

  @doc """
  Returns up to `limit` unresolved missed sentence ids for `user_id` at
  `hsk_level`, oldest miss first.

  Options:

    * `:language` - language code filter (e.g. `"zh"`, `"ru"`, `"es"`, `"fr"`);
      omit or pass `:all` for no language filter
    * `:seed_only` - when true, only include official seed-story sentences
      (used by the mobile API so generated-story misses cannot consume the
      per-level limit before mobile-compatible misses are selected)
  """
  @spec list_focus_sentence_ids(integer(), 1..9, pos_integer(), keyword()) :: [integer()]
  def list_focus_sentence_ids(user_id, hsk_level, limit \\ 10, opts \\ [])

  def list_focus_sentence_ids(user_id, hsk_level, limit, opts)
      when is_integer(user_id) and hsk_level in @levels and is_integer(limit) and limit > 0 and
             is_list(opts) do
    query =
      from m in UserListeningMiss,
        join: s in Sentence,
        on: s.id == m.sentence_id,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: story in Story,
        on: story.id == c.story_id,
        where: m.user_id == ^user_id,
        where: story.status == "published" and story.source != "custom",
        where: coalesce(s.hsk_level, story.hsk_level) == ^hsk_level,
        where: not is_nil(s.zh_text) and s.zh_text != "",
        where: not is_nil(s.en_text) and s.en_text != "",
        order_by: [asc: m.last_missed_at, asc: m.id],
        limit: ^limit,
        select: m.sentence_id

    query =
      if Keyword.get(opts, :seed_only, false) do
        where(query, [m, s, c, story], story.source == "seed")
      else
        query
      end

    query = filter_language(query, Keyword.get(opts, :language))

    query
    |> Repo.all()
    |> Enum.uniq()
  end

  def list_focus_sentence_ids(_user_id, _hsk_level, _limit, _opts), do: []

  @doc """
  Returns unresolved miss counts keyed by the language's levels (HSK 1..9 for
  Chinese, CEFR 1..6 for Spanish/Russian/French) for `user_id`.
  """
  @spec missed_counts(integer(), keyword()) :: %{required(integer()) => non_neg_integer()}
  def missed_counts(user_id, opts \\ [])

  def missed_counts(user_id, opts) when is_integer(user_id) do
    query =
      from m in UserListeningMiss,
        join: s in Sentence,
        on: s.id == m.sentence_id,
        join: c in Chapter,
        on: c.id == s.chapter_id,
        join: story in Story,
        on: story.id == c.story_id,
        where: m.user_id == ^user_id,
        where: story.status == "published" and story.source != "custom",
        where: not is_nil(s.zh_text) and s.zh_text != "",
        where: not is_nil(s.en_text) and s.en_text != "",
        group_by: coalesce(s.hsk_level, story.hsk_level),
        select: {coalesce(s.hsk_level, story.hsk_level), count(m.id)}

    query = filter_language(query, Keyword.get(opts, :language))

    counts = query |> Repo.all() |> Map.new()
    levels = levels_for_language(Keyword.get(opts, :language))
    Map.new(levels, fn level -> {level, Map.get(counts, level, 0)} end)
  end

  def missed_counts(_user_id, opts) do
    levels = levels_for_language(Keyword.get(opts, :language))
    Map.new(levels, fn level -> {level, 0} end)
  end

  defp filter_language(query, language) when language in [nil, :all], do: query

  defp filter_language(query, language) do
    normalized = normalize_language(language)

    if normalized == :all do
      query
    else
      where(query, [m, s, c, story], story.language_code == ^normalized)
    end
  end

  defp normalize_language(language) when is_atom(language) and language != :all,
    do: normalize_language(Atom.to_string(language))

  defp normalize_language(language) when is_binary(language) do
    LanguageApp.Languages.normalize(language) || :all
  end

  defp normalize_language(_language), do: :all

  defp levels_for_language(language) when is_atom(language) and not is_nil(language),
    do: levels_for_language(Atom.to_string(language))

  defp levels_for_language(language) when is_binary(language) do
    case LanguageApp.Languages.get(language) do
      nil -> @levels
      module -> module.level_range()
    end
  end

  defp levels_for_language(_language), do: @levels

  @doc "Records/updates a per-sentence listening clear tombstone."
  @spec put_tombstone(integer(), integer(), DateTime.t()) :: :ok
  def put_tombstone(user_id, sentence_id, %DateTime{} = cleared_at)
      when is_integer(user_id) and is_integer(sentence_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.insert_all(
      UserListeningMissTombstone,
      [
        %{
          user_id: user_id,
          sentence_id: sentence_id,
          cleared_at: cleared_at,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: [set: [cleared_at: cleared_at, updated_at: now]],
      conflict_target: [:user_id, :sentence_id]
    )

    :ok
  end

  @doc "Deletes a per-sentence listening clear tombstone."
  @spec delete_tombstone(integer(), integer()) :: :ok
  def delete_tombstone(user_id, sentence_id)
      when is_integer(user_id) and is_integer(sentence_id) do
    Repo.delete_all(
      from t in UserListeningMissTombstone,
        where: t.user_id == ^user_id and t.sentence_id == ^sentence_id
    )

    :ok
  end

  @doc "Returns the per-sentence tombstone clear time for `(user_id, sentence_id)`, or nil."
  @spec tombstone_cleared_at(integer(), integer()) :: DateTime.t() | nil
  def tombstone_cleared_at(user_id, sentence_id)
      when is_integer(user_id) and is_integer(sentence_id) do
    Repo.one(
      from t in UserListeningMissTombstone,
        where: t.user_id == ^user_id and t.sentence_id == ^sentence_id,
        select: t.cleared_at
    )
  end

  defp record_miss(user_id, sentence_id, score, now) do
    if score >= 0 and score <= 100 do
      conflict_query =
        from m in UserListeningMiss,
          where: m.user_id == ^user_id and m.sentence_id == ^sentence_id,
          update: [
            inc: [miss_count: 1],
            set: [last_score: ^score, last_missed_at: ^now, updated_at: ^now]
          ]

      Repo.insert_all(
        UserListeningMiss,
        [
          %{
            user_id: user_id,
            sentence_id: sentence_id,
            miss_count: 1,
            last_score: score,
            last_missed_at: now,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: conflict_query,
        conflict_target: [:user_id, :sentence_id]
      )

      case Repo.get_by(UserListeningMiss, user_id: user_id, sentence_id: sentence_id) do
        %UserListeningMiss{} = miss ->
          {:ok, miss}

        nil ->
          {:error, invalid_score_changeset(score, now)}
      end
    else
      {:error, invalid_score_changeset(score, now)}
    end
  end

  defp clear_miss(user_id, sentence_id, _now) do
    Repo.delete_all(
      from m in UserListeningMiss,
        where: m.user_id == ^user_id and m.sentence_id == ^sentence_id
    )

    {:ok, :cleared}
  end

  defp invalid_score_changeset(score, now) do
    %UserListeningMiss{}
    |> UserListeningMiss.changeset(%{
      miss_count: 1,
      last_score: score,
      last_missed_at: now
    })
    |> Map.put(:action, :validate)
  end
end
