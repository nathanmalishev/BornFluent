defmodule LanguageApp.MobileAPI.SyncRevision do
  @moduledoc """
  Durable monotonically increasing per-user sync revision.

  The revision row is lazily initialized from existing row timestamps (millisecond
  high-water mark) and is never derived back from surviving rows, so deleting
  rows or clearing listening misses cannot make `GET /sync` return a lower
  revision. Mutations bump the revision atomically inside their transaction.
  """

  use Ecto.Schema
  import Ecto.Query

  alias LanguageApp.Library.{UserListeningMiss, UserStoryProgress}
  alias LanguageApp.MobileAPI.ListeningClearWatermark
  alias LanguageApp.Repo
  alias LanguageApp.Settings.UserSettings
  alias LanguageApp.Vocabulary.{Tag, UserWordProgress, WordTag}

  @type t :: %__MODULE__{}

  schema "user_sync_revisions" do
    belongs_to :user, LanguageApp.Accounts.User
    field :revision, :integer, default: 0
    field :listening_cleared_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @doc """
  Returns the current durable revision for `user_id`.

  Lazily creates the revision row and raises the stored high-water mark to the
  current maximum row timestamp (ms) if newer, so direct timestamp updates are
  still reflected while deletions never lower the stored value.
  """
  @spec current(integer()) :: non_neg_integer()
  def current(user_id) when is_integer(user_id) do
    timestamp_revision = timestamp_revision(user_id)
    ensure_row(user_id)
    raise_to_floor(user_id, timestamp_revision)
    fetch_revision(user_id)
  end

  @doc """
  Returns a consistent read-only revision snapshot without writing a row.

  Used by `GET /sync` inside a transaction so the returned revision and state
  are read from the same database snapshot and cannot grant a stale snapshot
  deletion authority over a concurrent grade.
  """
  @spec snapshot(integer()) :: non_neg_integer()
  def snapshot(user_id) when is_integer(user_id) do
    stored =
      Repo.one(
        from r in __MODULE__,
          where: r.user_id == ^user_id,
          select: r.revision
      ) || 0

    max(stored, timestamp_revision(user_id))
  end

  @doc """
  Atomically increments the durable revision for `user_id` inside the caller's
  transaction and returns the new revision.
  """
  @spec bump(integer()) :: non_neg_integer()
  def bump(user_id) when is_integer(user_id) do
    timestamp_revision = timestamp_revision(user_id)
    ensure_row(user_id)
    raise_to_floor(user_id, timestamp_revision)

    now = now()

    Repo.update_all(
      from(r in __MODULE__, where: r.user_id == ^user_id),
      inc: [revision: 1],
      set: [updated_at: now]
    )

    fetch_revision(user_id)
  end

  @doc "Returns the listening clear watermark for `user_id` and language, or nil."
  @spec listening_cleared_at(integer(), String.t()) :: DateTime.t() | nil
  def listening_cleared_at(user_id, language \\ "zh")
      when is_integer(user_id) and is_binary(language) do
    watermark =
      Repo.one(
        from w in ListeningClearWatermark,
          where: w.user_id == ^user_id and w.language_code == ^language,
          select: w.cleared_at
      )

    if is_nil(watermark) and language == "zh" do
      Repo.one(
        from r in __MODULE__,
          where: r.user_id == ^user_id,
          select: r.listening_cleared_at
      )
    else
      watermark
    end
  end

  @doc "Sets the listening clear watermark for `user_id` and language."
  @spec put_listening_cleared_at(integer(), String.t(), DateTime.t()) :: :ok
  def put_listening_cleared_at(user_id, language, %DateTime{} = cleared_at)
      when is_integer(user_id) and is_binary(language) do
    now = now()

    Repo.insert_all(
      ListeningClearWatermark,
      [
        %{
          user_id: user_id,
          language_code: language,
          cleared_at: cleared_at,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: [set: [cleared_at: cleared_at, updated_at: now]],
      conflict_target: [:user_id, :language_code]
    )

    :ok
  end

  defp ensure_row(user_id) do
    now = now()

    Repo.insert_all(
      __MODULE__,
      [
        %{
          user_id: user_id,
          revision: 0,
          inserted_at: now,
          updated_at: now
        }
      ],
      on_conflict: :nothing,
      conflict_target: [:user_id]
    )

    :ok
  end

  defp raise_to_floor(_user_id, timestamp_revision) when timestamp_revision <= 0, do: :ok

  defp raise_to_floor(user_id, timestamp_revision) do
    now = now()

    Repo.update_all(
      from(r in __MODULE__,
        where: r.user_id == ^user_id and r.revision < ^timestamp_revision
      ),
      set: [revision: timestamp_revision, updated_at: now]
    )

    :ok
  end

  defp fetch_revision(user_id) do
    Repo.one(
      from r in __MODULE__,
        where: r.user_id == ^user_id,
        select: r.revision
    ) || 0
  end

  defp timestamp_revision(user_id) do
    [
      scalar_timestamp(
        from s in UserSettings,
          where: s.user_id == ^user_id,
          select: max(s.updated_at)
      ),
      scalar_timestamp(
        from p in UserWordProgress,
          where: p.user_id == ^user_id,
          select: max(p.updated_at)
      ),
      scalar_timestamp(
        from t in Tag,
          where: t.user_id == ^user_id,
          select: max(t.updated_at)
      ),
      scalar_timestamp(
        from wt in WordTag,
          join: p in UserWordProgress,
          on: p.id == wt.user_word_progress_id,
          where: p.user_id == ^user_id,
          select: max(wt.updated_at)
      ),
      scalar_timestamp(
        from p in UserStoryProgress,
          where: p.user_id == ^user_id,
          select: max(p.updated_at)
      ),
      scalar_timestamp(
        from m in UserListeningMiss,
          where: m.user_id == ^user_id,
          select: max(m.updated_at)
      )
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&DateTime.to_unix(&1, :millisecond))
    |> Enum.max(fn -> 0 end)
  end

  defp scalar_timestamp(query), do: Repo.one(query)

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:second)
end
