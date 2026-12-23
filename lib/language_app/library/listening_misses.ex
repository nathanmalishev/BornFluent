defmodule LanguageApp.Library.ListeningMisses do
  @moduledoc """
  Persistent listening-game review queue.

  `record_result/4` tracks sentences the learner did not get right (score below
  the passing threshold) and clears them once the learner passes them in a
  later game. `list_focus_sentence_ids/3` returns the unresolved misses for an
  HSK level, oldest first, so the next game can ask them before adding fresh
  sentences. `missed_counts/1` reports queued review counts per HSK level for
  the setup screen.
  """

  import Ecto.Query

  alias LanguageApp.Library.{Chapter, Sentence, Story, UserListeningMiss}
  alias LanguageApp.Repo

  @default_passing_score 80
  @levels 1..9

  @doc """
  Records a graded listening answer.

  Scores below `:passing_score` (default 80) create or update a miss; passing
  scores clear any existing miss for that sentence.
  """
  @spec record_result(integer(), integer(), integer(), keyword()) ::
          {:ok, UserListeningMiss.t() | :cleared} | {:error, Ecto.Changeset.t()}
  def record_result(user_id, sentence_id, score, opts \\ [])
      when is_integer(user_id) and is_integer(sentence_id) and is_integer(score) do
    passing_score = Keyword.get(opts, :passing_score, @default_passing_score)

    if score >= passing_score do
      clear_miss(user_id, sentence_id)
    else
      record_miss(user_id, sentence_id, score)
    end
  end

  @doc """
  Returns up to `limit` unresolved missed sentence ids for `user_id` at
  `hsk_level`, oldest miss first.
  """
  @spec list_focus_sentence_ids(integer(), 1..9, pos_integer()) :: [integer()]
  def list_focus_sentence_ids(user_id, hsk_level, limit \\ 10)

  def list_focus_sentence_ids(user_id, hsk_level, limit)
      when is_integer(user_id) and hsk_level in @levels and is_integer(limit) and limit > 0 do
    Repo.all(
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
    )
    |> Enum.uniq()
  end

  def list_focus_sentence_ids(_user_id, _hsk_level, _limit), do: []

  @doc """
  Returns unresolved miss counts keyed by HSK level 1..9 for `user_id`.
  """
  @spec missed_counts(integer()) :: %{(1..9) => non_neg_integer()}
  def missed_counts(user_id) when is_integer(user_id) do
    counts =
      Repo.all(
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
      )
      |> Map.new()

    Map.new(@levels, fn level -> {level, Map.get(counts, level, 0)} end)
  end

  def missed_counts(_user_id), do: Map.new(@levels, &{&1, 0})

  defp record_miss(user_id, sentence_id, score) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    case Repo.get_by(UserListeningMiss, user_id: user_id, sentence_id: sentence_id) do
      nil ->
        %UserListeningMiss{user_id: user_id, sentence_id: sentence_id}
        |> UserListeningMiss.changeset(%{
          miss_count: 1,
          last_score: score,
          last_missed_at: now
        })
        |> Repo.insert()

      miss ->
        miss
        |> UserListeningMiss.changeset(%{
          miss_count: miss.miss_count + 1,
          last_score: score,
          last_missed_at: now
        })
        |> Repo.update()
    end
  end

  defp clear_miss(user_id, sentence_id) do
    Repo.delete_all(
      from m in UserListeningMiss,
        where: m.user_id == ^user_id and m.sentence_id == ^sentence_id
    )

    {:ok, :cleared}
  end
end
