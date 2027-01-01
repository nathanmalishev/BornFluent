defmodule LanguageApp.Moderation do
  @moduledoc """
  UGC moderation context: story reports and per-viewer blocked authors.

  Reports are stored for moderator review and may be submitted multiple times
  for the same story. Blocked authors are stored by normalized username so a
  viewer can block an author before that username signs up and so filtering is
  case-insensitive.
  """

  import Ecto.Query

  alias LanguageApp.Moderation.{UserBlockedAuthor, UserStoryReport}
  alias LanguageApp.Repo

  @doc "Allowed report reasons."
  defdelegate reasons, to: UserStoryReport

  @doc "Maximum length for optional report details."
  defdelegate max_details_length, to: UserStoryReport

  @doc "Maximum accepted username length for block/unblock."
  defdelegate max_username_length, to: UserBlockedAuthor

  ## Reports

  @doc """
  Creates a moderation report for `story_id` submitted by `reporter_id`.

  `attrs` may contain `"reason"` (required, one of `reasons/0`) and optional
  `"details"` (trimmed, max 1000 characters). Returns `{:ok, report}` or
  `{:error, changeset}`.
  """
  @spec report_story(integer(), integer(), map()) ::
          {:ok, UserStoryReport.t()} | {:error, Ecto.Changeset.t()}
  def report_story(reporter_id, story_id, attrs)
      when is_integer(reporter_id) and is_integer(story_id) and is_map(attrs) do
    %UserStoryReport{reporter_id: reporter_id, story_id: story_id}
    |> UserStoryReport.changeset(attrs)
    |> Repo.insert()
  rescue
    # The story or reporter can be deleted between the caller's lookup and the
    # insert. SQLite does not name the violated FK, so normalize the constraint
    # error instead of letting it escape as a 500.
    Ecto.ConstraintError -> {:error, :not_found}
  end

  def report_story(_reporter_id, _story_id, _attrs) do
    %UserStoryReport{}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.add_error(:reason, "is invalid")
    |> then(&{:error, &1})
  end

  @doc "Lists reports for a story, oldest first."
  @spec list_story_reports(integer()) :: [UserStoryReport.t()]
  def list_story_reports(story_id) when is_integer(story_id) do
    Repo.all(
      from r in UserStoryReport,
        where: r.story_id == ^story_id,
        order_by: [asc: r.inserted_at, asc: r.id]
    )
  end

  ## Blocked authors

  @doc """
  Normalizes a username for blocking (trimmed, lowercased).

  Returns `{:ok, username}` when it is non-empty and at most 30 characters,
  otherwise `:error`.
  """
  @spec normalize_username(term()) :: {:ok, String.t()} | :error
  def normalize_username(username) when is_binary(username) do
    if String.valid?(username) do
      normalized = username |> String.trim() |> String.downcase()

      if String.length(normalized) > 0 and
           String.length(normalized) <= UserBlockedAuthor.max_username_length() do
        {:ok, normalized}
      else
        :error
      end
    else
      :error
    end
  end

  def normalize_username(_username), do: :error

  @doc """
  Blocks `username` for `blocker_id` idempotently.

  Returns `{:ok, %UserBlockedAuthor{}}` (existing or new row) or
  `{:error, changeset}` for an invalid username.
  """
  @spec block_author(integer(), String.t()) ::
          {:ok, UserBlockedAuthor.t()} | {:error, Ecto.Changeset.t()}
  def block_author(blocker_id, username)
      when is_integer(blocker_id) and is_binary(username) do
    case normalize_username(username) do
      {:ok, normalized} ->
        case Repo.get_by(UserBlockedAuthor,
               blocker_id: blocker_id,
               blocked_username: normalized
             ) do
          %UserBlockedAuthor{} = existing ->
            {:ok, existing}

          nil ->
            case %UserBlockedAuthor{blocker_id: blocker_id}
                 |> UserBlockedAuthor.changeset(%{blocked_username: username})
                 |> Repo.insert() do
              {:ok, blocked} ->
                {:ok, blocked}

              {:error, changeset} ->
                # A concurrent block may have inserted the same row between the
                # lookup and insert; treat the unique-constraint conflict as an
                # idempotent success.
                case Repo.get_by(UserBlockedAuthor,
                       blocker_id: blocker_id,
                       blocked_username: normalized
                     ) do
                  %UserBlockedAuthor{} = existing -> {:ok, existing}
                  nil -> {:error, changeset}
                end
            end
        end

      :error ->
        %UserBlockedAuthor{blocker_id: blocker_id}
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.add_error(:blocked_username, "is invalid")
        |> then(&{:error, &1})
    end
  end

  def block_author(blocker_id, _username) when is_integer(blocker_id) do
    %UserBlockedAuthor{blocker_id: blocker_id}
    |> UserBlockedAuthor.changeset(%{blocked_username: nil})
    |> Repo.insert()
  end

  @doc """
  Removes a block for `username` for `blocker_id` idempotently.

  Returns `{:ok, normalized_username}`.
  """
  @spec unblock_author(integer(), String.t()) :: {:ok, String.t()} | {:error, Ecto.Changeset.t()}
  def unblock_author(blocker_id, username)
      when is_integer(blocker_id) and is_binary(username) do
    case normalize_username(username) do
      {:ok, normalized} ->
        Repo.delete_all(
          from b in UserBlockedAuthor,
            where: b.blocker_id == ^blocker_id and b.blocked_username == ^normalized
        )

        {:ok, normalized}

      :error ->
        {:error, invalid_username_changeset(blocker_id)}
    end
  end

  def unblock_author(blocker_id, _username) when is_integer(blocker_id) do
    {:error, invalid_username_changeset(blocker_id)}
  end

  @doc "Returns the set of normalized usernames blocked by `blocker_id`."
  @spec blocked_usernames(integer()) :: MapSet.t(String.t())
  def blocked_usernames(blocker_id) when is_integer(blocker_id) do
    Repo.all(
      from b in UserBlockedAuthor,
        where: b.blocker_id == ^blocker_id,
        select: b.blocked_username
    )
    |> MapSet.new()
  end

  def blocked_usernames(_blocker_id), do: MapSet.new()

  @doc "True when `blocker_id` has blocked `username` (case-insensitive)."
  @spec blocked?(integer(), String.t()) :: boolean()
  def blocked?(blocker_id, username) when is_integer(blocker_id) and is_binary(username) do
    normalized = username |> String.trim() |> String.downcase()

    Repo.exists?(
      from b in UserBlockedAuthor,
        where: b.blocker_id == ^blocker_id and b.blocked_username == ^normalized
    )
  end

  def blocked?(_blocker_id, _username), do: false

  defp invalid_username_changeset(blocker_id) do
    %UserBlockedAuthor{blocker_id: blocker_id}
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.add_error(:blocked_username, "is invalid")
  end
end
