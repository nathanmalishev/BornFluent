defmodule LanguageApp.Library.ListeningHistory do
  @moduledoc """
  Persistent per-user listening-game sentence recency.

  `record_seen/3` updates the last time a learner encountered a sentence.
  `last_seen_by_sentence_id/2` returns a `%{sentence_id => DateTime}` map for
  the learner (optionally restricted to one HSK level) so `ListeningRounds` can
  prefer unseen sentences and then the least recently seen ones.
  """

  import Ecto.Query

  alias LanguageApp.Library.{Chapter, Sentence, Story, UserListeningHistory}
  alias LanguageApp.Repo

  @doc """
  Records that `user_id` just listened to/answered `sentence_id`.

  Passing `:now` (a `DateTime`) is supported for deterministic tests.
  """
  @spec record_seen(integer(), integer(), keyword()) ::
          {:ok, UserListeningHistory.t()} | {:error, Ecto.Changeset.t()}
  def record_seen(user_id, sentence_id, opts \\ [])
      when is_integer(user_id) and is_integer(sentence_id) do
    now =
      opts
      |> Keyword.get(:now, DateTime.utc_now())
      |> DateTime.truncate(:second)

    Repo.insert_all(
      UserListeningHistory,
      [
        %{
          user_id: user_id,
          sentence_id: sentence_id,
          last_listened_at: now,
          attempt_count: 0,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: [set: [last_listened_at: now, updated_at: now]],
      conflict_target: [:user_id, :sentence_id]
    )

    Repo.update_all(
      from(h in UserListeningHistory,
        where: h.user_id == ^user_id and h.sentence_id == ^sentence_id
      ),
      inc: [attempt_count: 1]
    )

    {:ok, Repo.get_by!(UserListeningHistory, user_id: user_id, sentence_id: sentence_id)}
  end

  @doc """
  Returns `%{sentence_id => last_listened_at}` for `user_id`, optionally
  narrowed to sentences in `hsk_level`.
  """
  @spec last_seen_by_sentence_id(integer(), 1..9 | nil) :: %{
          integer() => DateTime.t()
        }
  def last_seen_by_sentence_id(user_id, hsk_level \\ nil)

  def last_seen_by_sentence_id(user_id, hsk_level) when is_integer(user_id) do
    from(h in UserListeningHistory, where: h.user_id == ^user_id)
    |> filter_hsk_level(hsk_level)
    |> select([h], {h.sentence_id, h.last_listened_at})
    |> Repo.all()
    |> Map.new()
  end

  def last_seen_by_sentence_id(_user_id, _hsk_level), do: %{}

  defp filter_hsk_level(query, level) when level in 1..9 do
    query
    |> join(:inner, [h], s in Sentence, on: s.id == h.sentence_id)
    |> join(:inner, [h, s], c in Chapter, on: c.id == s.chapter_id)
    |> join(:inner, [h, s, c], story in Story, on: story.id == c.story_id)
    |> where([h, s, c, story], coalesce(s.hsk_level, story.hsk_level) == ^level)
  end

  defp filter_hsk_level(query, _level), do: query
end
