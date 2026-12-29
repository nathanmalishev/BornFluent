defmodule LanguageAppWeb.AccountLive do
  @moduledoc """
  Account page (`/account`), requires authentication.

  Shows the signed-in user's avatar/username, membership date, learning usage
  stats (saved/known words and story completion counts), quick links, and the
  CSRF-protected logout form. Accounts are username + password only (no email).
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.AccountComponents

  alias LanguageApp.{Library, Vocabulary}

  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    story_progress = Library.list_user_story_progress(user.id)
    words = Vocabulary.list_saved_words(user.id, status: :all)

    stats = %{
      words_saved: length(words),
      words_known: Enum.count(words, &(&1.status == "known")),
      stories_completed: Enum.count(story_progress, &(not is_nil(&1.completed_at))),
      stories_in_progress: Enum.count(story_progress, &is_nil(&1.completed_at))
    }

    {:ok,
     socket
     |> assign(:page_title, "Account")
     |> assign(:noindex, true)
     |> assign(:stats, stats)
     |> assign(:member_since, format_member_since(user.inserted_at))
     |> assign(:initial, initial_for(user.username))}
  end

  defp format_member_since(%DateTime{} = inserted_at) do
    Calendar.strftime(inserted_at, "%B %-d, %Y")
  end

  defp format_member_since(_), do: "—"

  defp initial_for(username) when is_binary(username) do
    username
    |> String.trim()
    |> String.first()
    |> case do
      nil -> "?"
      grapheme -> String.upcase(grapheme)
    end
  end

  defp initial_for(_username), do: "?"

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      active_nav={:account}
    >
      <div id="account-page" class="space-y-6 py-2">
        <header class="space-y-1">
          <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
            {gettext("Profile")}
          </p>
          <h1 class="text-2xl font-semibold tracking-tight">{gettext("Account")}</h1>
          <p class="text-sm text-base-content/70">
            {gettext("Your learning profile and progress at a glance.")}
          </p>
        </header>

        <section class="relative overflow-hidden rounded-3xl border border-primary/20 bg-gradient-to-br from-primary/15 via-base-200/70 to-base-200/40 p-5 shadow-sm">
          <div class="flex items-center gap-4">
            <div
              id="account-avatar"
              aria-hidden="true"
              class="flex size-16 shrink-0 items-center justify-center rounded-full bg-primary/15 font-cjk text-2xl font-semibold text-primary ring-1 ring-primary/25"
            >
              {@initial}
            </div>
            <div class="min-w-0 flex-1">
              <p class="text-xs font-medium uppercase tracking-[0.16em] text-primary">
                {gettext("Signed in as")}
              </p>
              <p id="account-username" class="mt-0.5 truncate text-2xl font-semibold tracking-tight">
                {@current_user.username}
              </p>
              <p id="account-member-since" class="mt-1 text-xs text-base-content/55">
                {gettext("Member since")} {@member_since}
              </p>
            </div>
          </div>
        </section>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/60">
            {gettext("Your progress")}
          </h2>
          <div class="grid grid-cols-2 gap-3">
            <.account_stat
              id="account-words-saved"
              label={gettext("Words saved")}
              value={@stats.words_saved}
              icon="hero-rectangle-stack"
            />
            <.account_stat
              id="account-words-known"
              label={gettext("Words known")}
              value={@stats.words_known}
              icon="hero-check-circle"
            />
            <.account_stat
              id="account-stories-completed"
              label={gettext("Stories completed")}
              value={@stats.stories_completed}
              icon="hero-trophy"
            />
            <.account_stat
              id="account-stories-in-progress"
              label={gettext("In progress")}
              value={@stats.stories_in_progress}
              icon="hero-book-open"
            />
          </div>
        </section>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/60">
            {gettext("Quick links")}
          </h2>
          <div class="grid gap-2 sm:grid-cols-2">
            <.link
              id="account-vocab-link"
              navigate={language_path(@language, ~p"/vocab")}
              class="flex min-h-14 items-center gap-3 rounded-2xl border border-base-300/70 bg-base-200/50 p-4 transition-colors hover:border-primary/35 hover:bg-base-200/80 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <span class="flex size-10 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary">
                <.icon name="hero-rectangle-stack" class="size-5" />
              </span>
              <span class="min-w-0 flex-1">
                <span class="block text-sm font-medium">{gettext("Vocabulary")}</span>
                <span class="block text-xs text-base-content/55">
                  {gettext("Saved words and flashcards")}
                </span>
              </span>
              <.icon name="hero-chevron-right" class="size-4 shrink-0 text-base-content/35" />
            </.link>

            <.link
              id="account-settings-link"
              navigate={language_path(@language, ~p"/settings")}
              class="flex min-h-14 items-center gap-3 rounded-2xl border border-base-300/70 bg-base-200/50 p-4 transition-colors hover:border-primary/35 hover:bg-base-200/80 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
            >
              <span class="flex size-10 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary">
                <.icon name="hero-adjustments-horizontal" class="size-5" />
              </span>
              <span class="min-w-0 flex-1">
                <span class="block text-sm font-medium">{gettext("Settings")}</span>
                <span class="block text-xs text-base-content/55">
                  {gettext("Pinyin, theme, font size, and audio")}
                </span>
              </span>
              <.icon name="hero-chevron-right" class="size-4 shrink-0 text-base-content/35" />
            </.link>
          </div>
        </section>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/60">
            {gettext("Account")}
          </h2>
          <div class="rounded-2xl border border-base-300/70 bg-base-200/50 p-4 shadow-sm">
            <div class="flex items-start justify-between gap-3">
              <div class="min-w-0 space-y-0.5">
                <p class="text-sm font-medium">{gettext("Username & password")}</p>
                <p class="text-xs leading-relaxed text-base-content/55">
                  {gettext("Your account uses a username and password only — no email is required.")}
                </p>
              </div>
              <span class="inline-flex shrink-0 items-center gap-1 rounded-full bg-emerald-500/10 px-2 py-0.5 text-[0.65rem] font-semibold uppercase tracking-wider text-emerald-700 dark:text-emerald-300">
                <.icon name="hero-shield-check" class="size-3.5" />
                {gettext("Private")}
              </span>
            </div>
            <div class="mt-3 flex flex-wrap items-center gap-x-4 gap-y-1 border-t border-base-300/50 pt-3 text-xs text-base-content/55">
              <span class="inline-flex items-center gap-1.5">
                <.icon name="hero-device-phone-mobile" class="size-3.5" />
                {gettext("Signed in on this device")}
              </span>
              <span class="inline-flex items-center gap-1.5">
                <.icon name="hero-key" class="size-3.5" />
                {gettext("Username & password")}
              </span>
            </div>
          </div>

          <.form for={%{}} id="logout-form" action={~p"/users/log-out"} method="delete">
            <button
              type="submit"
              id="logout-button"
              class="flex min-h-12 w-full items-center justify-center gap-2 rounded-2xl border border-error/30 bg-error/5 px-4 py-3 text-sm font-semibold text-error transition-colors hover:bg-error/10 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-error"
            >
              <.icon name="hero-arrow-right-end-on-rectangle" class="size-5" />
              {gettext("Log out")}
            </button>
          </.form>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
