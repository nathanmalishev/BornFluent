defmodule LanguageApp.Admin do
  @moduledoc """
  Read-mostly queries and controls for the admin portal.

  Aggregates account, learning-progress, content, and Oban job data so admin
  LiveViews can render overview and per-user views without scattering complex
  queries across templates. Mutations are limited to Oban job actions
  (retry/cancel); no user content is modified here.
  """

  import Ecto.Query

  alias LanguageApp.Accounts.User
  alias LanguageApp.Accounts.UserToken
  alias LanguageApp.Library
  alias LanguageApp.Library.{Story, UserStoryProgress}
  alias LanguageApp.Repo
  alias LanguageApp.Settings
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.UserWordProgress

  @oban_states ~w(available executing scheduled retryable completed discarded cancelled suspended)

  @type overview_stat :: %{
          label: String.t(),
          value: integer(),
          icon: String.t(),
          hint: String.t()
        }

  @doc "Returns the allowed Oban job state filter values."
  def oban_states, do: @oban_states

  @doc """
  Returns headline counts for the admin dashboard: users, published stories,
  active sessions, live vocabulary rows, and Oban job states.
  """
  def overview_stats do
    now = DateTime.utc_now()
    seven_days_ago = DateTime.add(now, -7 * 86_400, :second)
    session_cutoff = DateTime.add(now, -UserToken.session_validity_in_days() * 86_400, :second)

    job_counts = oban_state_counts()
    jobs_total = job_counts |> Map.values() |> Enum.sum()

    jobs_needing_attention =
      Map.get(job_counts, "discarded", 0) + Map.get(job_counts, "retryable", 0)

    %{
      total_users: Repo.aggregate(User, :count, :id),
      new_users_7d:
        Repo.one(
          from u in User,
            where: u.inserted_at >= ^seven_days_ago,
            select: count(u.id)
        ),
      stories_total: Repo.aggregate(Story, :count, :id),
      stories_published:
        Repo.one(from s in Story, where: s.status == "published", select: count(s.id)),
      active_sessions:
        Repo.one(
          from t in UserToken,
            where: t.context == "session" and t.inserted_at > ^session_cutoff,
            select: count(t.id)
        ),
      story_progress_rows: Repo.aggregate(UserStoryProgress, :count, :id),
      word_progress_rows: Repo.aggregate(UserWordProgress, :count, :id),
      jobs_total: jobs_total,
      jobs_needing_attention: jobs_needing_attention,
      job_counts: job_counts
    }
  end

  @doc """
  Lists users newest-first with per-user activity counts for the admin table.

  Returns maps with `:id`, `:user`, `:last_login_at`, `:stories_started`,
  `:stories_completed`, `:words_saved`, and `:words_known`.
  """
  def list_users_with_stats do
    users = Repo.all(from u in User, order_by: [desc: u.inserted_at, desc: u.id])

    story_stats =
      Repo.all(
        from p in UserStoryProgress,
          group_by: p.user_id,
          select: {p.user_id, count(p.id), count(p.completed_at)}
      )
      |> Map.new(fn {user_id, started, completed} -> {user_id, {started, completed}} end)

    word_stats =
      Repo.all(
        from p in UserWordProgress,
          where: p.status != "new",
          group_by: p.user_id,
          select: {p.user_id, count(p.id)}
      )
      |> Map.new()

    known_stats =
      Repo.all(
        from p in UserWordProgress,
          where: p.status == "known",
          group_by: p.user_id,
          select: {p.user_id, count(p.id)}
      )
      |> Map.new()

    last_tokens = last_session_times()

    Enum.map(users, fn user ->
      {stories_started, stories_completed} = Map.get(story_stats, user.id, {0, 0})

      %{
        id: user.id,
        user: user,
        last_login_at: user.last_login_at || Map.get(last_tokens, user.id),
        stories_started: stories_started,
        stories_completed: stories_completed,
        words_saved: Map.get(word_stats, user.id, 0),
        words_known: Map.get(known_stats, user.id, 0)
      }
    end)
  end

  @doc """
  Loads the full admin detail view for a user id.

  Returns `nil` when the user does not exist. Includes account metadata,
  session info, reading progress (with stories preloaded), vocabulary rows
  (with dictionary entries preloaded), settings, and aggregate counts.
  """
  def get_user_detail(id) when is_integer(id) do
    case Repo.get(User, id) do
      nil ->
        nil

      user ->
        story_progress = Library.list_user_story_progress(id)
        words = Vocabulary.list_saved_words(id, status: :all)
        settings = Settings.get_user_settings(id)
        session_times = session_times_for(id)
        last_login_at = user.last_login_at || List.first(session_times)

        cutoff =
          DateTime.add(
            DateTime.utc_now(),
            -UserToken.session_validity_in_days() * 86_400,
            :second
          )

        %{
          user: user,
          last_login_at: last_login_at,
          active_sessions: Enum.count(session_times, &(DateTime.compare(&1, cutoff) == :gt)),
          story_progress: story_progress,
          words: words,
          settings: settings,
          stats: %{
            stories_started: length(story_progress),
            stories_completed: Enum.count(story_progress, &(not is_nil(&1.completed_at))),
            stories_in_progress: Enum.count(story_progress, &is_nil(&1.completed_at)),
            words_saved: Enum.count(words, &(&1.status != "new")),
            words_known: Enum.count(words, &(&1.status == "known")),
            words_learning: Enum.count(words, &(&1.status == "learning")),
            words_needs_practice: Enum.count(words, &(&1.status == "needs_practice")),
            words_due: Vocabulary.count_due_words(id)
          }
        }
    end
  end

  def get_user_detail(_), do: nil

  @doc "Returns Oban job counts keyed by state name."
  def oban_state_counts do
    counts =
      Repo.all(from j in Oban.Job, group_by: j.state, select: {j.state, count(j.id)})
      |> Map.new()

    Map.new(@oban_states, fn state -> {state, Map.get(counts, state, 0)} end)
  end

  @doc "Returns the distinct Oban queue names present in the jobs table."
  def oban_queues do
    Repo.all(from j in Oban.Job, distinct: true, select: j.queue, order_by: j.queue)
  end

  @doc """
  Lists Oban jobs newest-first.

  Options: `:state` (one of `oban_states/0`), `:queue` (queue name string), and
  `:limit` (default 100). Invalid filter values are ignored.
  """
  def list_oban_jobs(opts \\ []) do
    limit = opts[:limit] || 100

    query = from j in Oban.Job, order_by: [desc: j.id], limit: ^limit

    query =
      case opts[:state] do
        state when state in @oban_states -> where(query, [j], j.state == ^state)
        _ -> query
      end

    query =
      case opts[:queue] do
        queue when is_binary(queue) and queue != "" -> where(query, [j], j.queue == ^queue)
        _ -> query
      end

    Repo.all(query)
  end

  @doc "Retries an Oban job by id."
  def retry_oban_job(id) when is_integer(id), do: Oban.retry_job(id)

  @doc "Cancels an Oban job by id."
  def cancel_oban_job(id) when is_integer(id), do: Oban.cancel_job(id)

  defp last_session_times do
    Repo.all(
      from t in UserToken,
        where: t.context == "session",
        group_by: t.user_id,
        select: {t.user_id, max(t.inserted_at)}
    )
    |> Map.new()
  end

  defp session_times_for(user_id) do
    Repo.all(
      from t in UserToken,
        where: t.user_id == ^user_id and t.context == "session",
        order_by: [desc: t.inserted_at],
        select: t.inserted_at
    )
  end
end
