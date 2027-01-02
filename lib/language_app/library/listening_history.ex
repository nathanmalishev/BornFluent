defmodule LanguageApp.Library.ListeningHistory do
  @moduledoc """
  Persistent per-user listening-game sentence recency.

  `record_seen/3` updates the last time a learner encountered a sentence.
  `last_seen_by_sentence_id/3` returns a `%{sentence_id => DateTime}` map for
  the learner (optionally restricted to one level and language) so
  `ListeningRounds` can prefer unseen sentences and then the least recently
  seen ones.
  """

  import Ecto.Query

  alias LanguageApp.Languages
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
  narrowed to sentences in `hsk_level` and/or `opts[:language]`.

  Also accepts `last_seen_by_sentence_id(user_id, level, "es")` and
  `last_seen_by_sentence_id(user_id, language: "es")` (and `"fr"`, `"ru"`)
  for convenience.
  """
  @spec last_seen_by_sentence_id(integer(), 1..9 | nil, keyword() | String.t()) :: %{
          integer() => DateTime.t()
        }
  def last_seen_by_sentence_id(user_id), do: last_seen_by_sentence_id(user_id, nil, [])

  def last_seen_by_sentence_id(user_id, level) when is_integer(user_id) and is_list(level),
    do: last_seen_by_sentence_id(user_id, nil, level)

  def last_seen_by_sentence_id(user_id, language)
      when is_integer(user_id) and (is_binary(language) or is_atom(language)),
      do: last_seen_by_sentence_id(user_id, nil, language: language)

  def last_seen_by_sentence_id(user_id, level) when is_integer(user_id),
    do: last_seen_by_sentence_id(user_id, level, [])

  def last_seen_by_sentence_id(_user_id, _level), do: %{}

  def last_seen_by_sentence_id(user_id, level, language)
      when is_integer(user_id) and (is_binary(language) or is_atom(language)) do
    last_seen_by_sentence_id(user_id, level, language: language)
  end

  def last_seen_by_sentence_id(user_id, level, opts)
      when is_integer(user_id) and is_list(opts) do
    language = normalize_language(Keyword.get(opts, :language))

    from(h in UserListeningHistory, where: h.user_id == ^user_id)
    |> filter_sentence_scope(level, language)
    |> select([h], {h.sentence_id, h.last_listened_at})
    |> Repo.all()
    |> Map.new()
  end

  def last_seen_by_sentence_id(_user_id, _level, _opts), do: %{}

  defp filter_sentence_scope(query, level, language) do
    level? = is_integer(level) and level in 1..9
    language? = is_binary(language)

    if level? or language? do
      query =
        query
        |> join(:inner, [h], s in Sentence, on: s.id == h.sentence_id)
        |> join(:inner, [h, s], c in Chapter, on: c.id == s.chapter_id)
        |> join(:inner, [h, s, c], story in Story, on: story.id == c.story_id)

      query =
        if level? do
          where(query, [h, s, c, story], coalesce(s.hsk_level, story.hsk_level) == ^level)
        else
          query
        end

      if language? do
        where(query, [h, s, c, story], story.language_code == ^language)
      else
        query
      end
    else
      query
    end
  end

  defp normalize_language(language) when is_atom(language) and not is_nil(language),
    do: normalize_language(Atom.to_string(language))

  defp normalize_language(language) when is_binary(language) do
    case Languages.normalize(language) do
      nil -> nil
      code -> code
    end
  end

  defp normalize_language(_language), do: nil
end
