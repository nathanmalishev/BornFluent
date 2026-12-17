defmodule LanguageAppWeb.Admin.DashboardLive do
  @moduledoc """
  Admin portal overview (`/#{ADMIN_PREFIX}`).

  Shows headline counts for accounts, stories, active sessions, vocabulary
  progress, and Oban jobs, plus quick links into the user directory, Oban
  jobs page, and dev-only embedded tools (LiveDashboard, mailbox).
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.AdminComponents

  alias LanguageApp.Admin
  alias LanguageAppWeb.AdminRoutes

  @impl true
  def mount(_params, _session, socket) do
    stats = Admin.overview_stats()

    {:ok,
     socket
     |> assign(:page_title, "Admin Overview")
     |> assign(:noindex, true)
     |> assign(:stats, stats)
     |> assign(:dev_tools, dev_tools())}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} admin_nav={:dashboard}>
      <div id="admin-dashboard-page" class="mx-auto max-w-6xl space-y-7">
        <header class="space-y-1">
          <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
            {gettext("Admin")}
          </p>
          <h1 class="text-2xl font-semibold tracking-tight">{gettext("Overview")}</h1>
          <p class="text-sm text-base-content/65">
            {gettext("Accounts, learning activity, and background job health at a glance.")}
          </p>
        </header>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/55">
            {gettext("Accounts")}
          </h2>
          <div class="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
            <.admin_stat
              id="admin-stat-total-users"
              label={gettext("Total users")}
              value={@stats.total_users}
              icon="hero-users"
            />
            <.admin_stat
              id="admin-stat-new-users-7d"
              label={gettext("New users · 7d")}
              value={@stats.new_users_7d}
              icon="hero-user-plus"
              hint={gettext("Registered in the last 7 days")}
            />
            <.admin_stat
              id="admin-stat-active-sessions"
              label={gettext("Active sessions")}
              value={@stats.active_sessions}
              icon="hero-key"
              hint={gettext("Unexpired session tokens")}
            />
            <.admin_stat
              id="admin-stat-word-progress"
              label={gettext("Vocabulary rows")}
              value={@stats.word_progress_rows}
              icon="hero-rectangle-stack"
            />
          </div>
        </section>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/55">
            {gettext("Content & reading")}
          </h2>
          <div class="grid gap-3 sm:grid-cols-3">
            <.admin_stat
              id="admin-stat-stories-published"
              label={gettext("Published stories")}
              value={@stats.stories_published}
              icon="hero-book-open"
              hint={"#{@stats.stories_total} stories total"}
            />
            <.admin_stat
              id="admin-stat-story-progress"
              label={gettext("Reading progress rows")}
              value={@stats.story_progress_rows}
              icon="hero-academic-cap"
            />
            <.admin_stat
              id="admin-stat-jobs-attention"
              label={gettext("Jobs needing attention")}
              value={@stats.jobs_needing_attention}
              icon="hero-exclamation-triangle"
              hint={"#{@stats.jobs_total} jobs total"}
            />
          </div>
        </section>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/55">
            {gettext("Oban jobs by state")}
          </h2>
          <div class="flex flex-wrap gap-2">
            <div
              :for={state <- Admin.oban_states()}
              id={"admin-dashboard-job-state-#{state}"}
              class="flex items-center gap-2 rounded-xl border border-base-300/70 bg-base-200/40 px-3 py-2 text-xs"
            >
              <.admin_badge tone={oban_state_tone(state)}>{state}</.admin_badge>
              <span class="font-semibold tabular-nums">{Map.get(@stats.job_counts, state, 0)}</span>
            </div>
          </div>
        </section>

        <section class="grid gap-3 sm:grid-cols-2">
          <.link
            id="admin-dashboard-users-link"
            navigate={AdminRoutes.path("/users")}
            class="group flex items-center gap-4 rounded-2xl border border-base-300/70 bg-base-200/40 p-4 transition-colors hover:border-primary/35 hover:bg-base-200/70"
          >
            <span class="flex size-11 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary">
              <.icon name="hero-users" class="size-5" />
            </span>
            <span class="min-w-0 flex-1">
              <span class="block text-sm font-semibold">{gettext("Users")}</span>
              <span class="block text-xs text-base-content/55">
                {gettext("Browse accounts, logins, reading and vocabulary activity")}
              </span>
            </span>
            <.icon
              name="hero-chevron-right"
              class="size-4 shrink-0 text-base-content/35 transition-transform group-hover:translate-x-0.5"
            />
          </.link>

          <.link
            id="admin-dashboard-oban-link"
            navigate={AdminRoutes.path("/oban")}
            class="group flex items-center gap-4 rounded-2xl border border-base-300/70 bg-base-200/40 p-4 transition-colors hover:border-primary/35 hover:bg-base-200/70"
          >
            <span class="flex size-11 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary">
              <.icon name="hero-cog-6-tooth" class="size-5" />
            </span>
            <span class="min-w-0 flex-1">
              <span class="block text-sm font-semibold">{gettext("Oban jobs")}</span>
              <span class="block text-xs text-base-content/55">
                {gettext("Inspect queued, failed, and completed background jobs")}
              </span>
            </span>
            <.icon
              name="hero-chevron-right"
              class="size-4 shrink-0 text-base-content/35 transition-transform group-hover:translate-x-0.5"
            />
          </.link>
        </section>

        <section :if={@dev_tools != []} class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/55">
            {gettext("Dev tools")}
          </h2>
          <div class="grid gap-3 sm:grid-cols-2">
            <.link
              :for={tool <- @dev_tools}
              id={"admin-dashboard-tool-#{tool.key}"}
              navigate={tool.href}
              class="group flex items-center gap-4 rounded-2xl border border-base-300/70 bg-base-200/40 p-4 transition-colors hover:border-primary/35 hover:bg-base-200/70"
            >
              <span class="flex size-11 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary">
                <.icon name={tool.icon} class="size-5" />
              </span>
              <span class="min-w-0 flex-1">
                <span class="block text-sm font-semibold">{tool.label}</span>
                <span class="block text-xs text-base-content/55">{tool.description}</span>
              </span>
              <.icon
                name="hero-chevron-right"
                class="size-4 shrink-0 text-base-content/35 transition-transform group-hover:translate-x-0.5"
              />
            </.link>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
