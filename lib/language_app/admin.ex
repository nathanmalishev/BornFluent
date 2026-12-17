defmodule LanguageApp.Admin do
  @moduledoc """
  Read-mostly queries and controls for the admin portal.

  Aggregates account, learning-progress, content, and Oban job data so admin
  LiveViews can render overview and per-user views without scattering complex
  queries across templates. The module is read-only; job inspection and actions
  live in the embedded Oban Web dashboard.
  """

  import Ecto.Query

  alias LanguageApp.Accounts.User
  alias LanguageApp.Accounts.UserToken
  alias LanguageApp.Library.{Story, UserStoryProgress}
  alias LanguageApp.Repo
  alias LanguageApp.Settings
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.UserWordProgress

  @oban_states ~w(available executing scheduled retryable completed discarded cancelled suspended)
  @default_page_size 10

  @type page :: %{
          entries: list(),
          page: pos_integer(),
          per_page: pos_integer(),
          total_count: non_neg_integer(),
          total_pages: pos_integer()
        }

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

  @doc "Returns the default page size for admin tables."
  def page_size, do: @default_page_size

  @doc """
  Lists users newest-first with per-user activity counts for the admin table.

  Returns a paginated result with `:entries`, `:page`, `:per_page`,
  `:total_count`, and `:total_pages`. Each entry is a map with `:id`, `:user`,
  `:last_login_at`, `:stories_started`, `:stories_completed`, `:words_saved`,
  and `:words_known`.

  Options: `:page` (default 1) and `:per_page` (default 10).
  """
  @spec list_users_with_stats(keyword()) :: page()
  def list_users_with_stats(opts \\ []) do
    total_count = Repo.aggregate(User, :count, :id)
    %{page: page, per_page: per_page, offset: offset} = pagination(total_count, opts)

    users =
      Repo.all(
        from u in User,
          order_by: [desc: u.inserted_at, desc: u.id],
          limit: ^per_page,
          offset: ^offset
      )

    user_ids = Enum.map(users, & &1.id)
    story_stats = story_stats_for(user_ids)
    word_stats = word_stats_for(user_ids)
    known_stats = known_stats_for(user_ids)
    last_tokens = last_session_times(user_ids)

    entries =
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

    %{
      entries: entries,
      page: page,
      per_page: per_page,
      total_count: total_count,
      total_pages: total_pages(total_count, per_page)
    }
  end

  @doc """
  Loads the admin detail view for a user id.

  Returns `nil` when the user does not exist. Includes account metadata,
  session info, paginated reading progress (with stories preloaded), paginated
  vocabulary rows (with dictionary entries preloaded), settings, and aggregate
  counts. The `:story_page` and `:word_page` options select table pages.
  """
  @spec get_user_detail(integer(), keyword()) :: map() | nil
  def get_user_detail(id, opts \\ [])

  def get_user_detail(id, opts) when is_integer(id) do
    case Repo.get(User, id) do
      nil ->
        nil

      user ->
        story_progress_query = from p in UserStoryProgress, where: p.user_id == ^id
        words_query = from p in UserWordProgress, where: p.user_id == ^id

        story_total = Repo.aggregate(story_progress_query, :count, :id)
        stories_completed = count_story_completed(story_progress_query)

        word_total = Repo.aggregate(words_query, :count, :id)
        word_status_counts = word_status_counts(words_query)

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
          story_progress:
            paginate_story_progress(
              story_progress_query,
              story_total,
              Keyword.get(opts, :story_page),
              Keyword.get(opts, :per_page)
            ),
          words:
            paginate_words(
              words_query,
              word_total,
              Keyword.get(opts, :word_page),
              Keyword.get(opts, :per_page)
            ),
          settings: settings,
          stats: %{
            stories_started: story_total,
            stories_completed: stories_completed,
            stories_in_progress: story_total - stories_completed,
            words_saved: word_total - Map.get(word_status_counts, "new", 0),
            words_known: Map.get(word_status_counts, "known", 0),
            words_learning: Map.get(word_status_counts, "learning", 0),
            words_needs_practice: Map.get(word_status_counts, "needs_practice", 0),
            words_due: Vocabulary.count_due_words(id)
          }
        }
    end
  end

  def get_user_detail(_id, _opts), do: nil

  @doc "Returns Oban job counts keyed by state name."
  def oban_state_counts do
    counts =
      Repo.all(from j in Oban.Job, group_by: j.state, select: {j.state, count(j.id)})
      |> Map.new()

    Map.new(@oban_states, fn state -> {state, Map.get(counts, state, 0)} end)
  end

  defp story_stats_for([]), do: %{}

  defp story_stats_for(user_ids) do
    Repo.all(
      from p in UserStoryProgress,
        where: p.user_id in ^user_ids,
        group_by: p.user_id,
        select: {p.user_id, count(p.id), count(p.completed_at)}
    )
    |> Map.new(fn {user_id, started, completed} -> {user_id, {started, completed}} end)
  end

  defp word_stats_for([]), do: %{}

  defp word_stats_for(user_ids) do
    Repo.all(
      from p in UserWordProgress,
        where: p.user_id in ^user_ids and p.status != "new",
        group_by: p.user_id,
        select: {p.user_id, count(p.id)}
    )
    |> Map.new()
  end

  defp known_stats_for([]), do: %{}

  defp known_stats_for(user_ids) do
    Repo.all(
      from p in UserWordProgress,
        where: p.user_id in ^user_ids and p.status == "known",
        group_by: p.user_id,
        select: {p.user_id, count(p.id)}
    )
    |> Map.new()
  end

  defp count_story_completed(story_progress_query) do
    Repo.one(
      from p in story_progress_query,
        where: not is_nil(p.completed_at),
        select: count(p.id)
    )
  end

  defp word_status_counts(words_query) do
    Repo.all(
      from p in words_query,
        group_by: p.status,
        select: {p.status, count(p.id)}
    )
    |> Map.new()
  end

  defp paginate_story_progress(query, total_count, page, per_page) do
    %{page: page, per_page: per_page, offset: offset} =
      pagination(total_count, page: page, per_page: per_page)

    entries =
      Repo.all(
        from p in query,
          order_by: [desc: p.last_read_at, desc: p.updated_at, desc: p.id],
          limit: ^per_page,
          offset: ^offset,
          preload: [:story, :chapter, :sentence]
      )

    %{
      entries: entries,
      page: page,
      per_page: per_page,
      total_count: total_count,
      total_pages: total_pages(total_count, per_page)
    }
  end

  defp paginate_words(query, total_count, page, per_page) do
    %{page: page, per_page: per_page, offset: offset} =
      pagination(total_count, page: page, per_page: per_page)

    entries =
      Repo.all(
        from p in query,
          order_by: [desc: p.updated_at, desc: p.id],
          limit: ^per_page,
          offset: ^offset,
          preload: [:dictionary_entry, :category]
      )

    %{
      entries: entries,
      page: page,
      per_page: per_page,
      total_count: total_count,
      total_pages: total_pages(total_count, per_page)
    }
  end

  defp pagination(total_count, opts) do
    per_page = normalize_per_page(opts[:per_page])
    max_page = total_pages(total_count, per_page)
    page = opts[:page] |> normalize_page() |> min(max_page)

    %{
      page: page,
      per_page: per_page,
      offset: (page - 1) * per_page
    }
  end

  defp total_pages(0, _per_page), do: 1
  defp total_pages(total_count, per_page), do: ceil(total_count / per_page)

  defp normalize_page(page) when is_integer(page) and page > 0, do: page

  defp normalize_page(page) when is_binary(page) do
    case Integer.parse(page) do
      {integer, ""} when integer > 0 -> integer
      _ -> 1
    end
  end

  defp normalize_page(_page), do: 1

  defp normalize_per_page(per_page) when is_integer(per_page) and per_page > 0, do: per_page
  defp normalize_per_page(_per_page), do: @default_page_size

  defp last_session_times([]), do: %{}

  defp last_session_times(user_ids) do
    Repo.all(
      from t in UserToken,
        where: t.context == "session" and t.user_id in ^user_ids,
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
