defmodule LanguageAppWeb.Admin.UserLive do
  @moduledoc """
  Admin user detail (`/#{ADMIN_PREFIX}/users/:id`).

  Shows account metadata (creation, last login, active sessions), learning
  activity (stories started/completed and vocabulary breakdown), reading
  progress rows, saved vocabulary with SRS state, and reader settings.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.AdminComponents

  alias LanguageApp.{Accounts, Admin}
  alias LanguageAppWeb.AdminRoutes

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case parse_id(id) do
      nil ->
        redirect_missing(socket)

      user_id ->
        {:ok,
         socket
         |> assign(:page_title, "User · Admin")
         |> assign(:noindex, true)
         |> assign(:user_id, user_id)
         |> stream_configure(:story_progress, dom_id: &"story-progress-#{&1.id}")
         |> stream_configure(:words, dom_id: &"word-progress-#{&1.id}")}
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    detail =
      Admin.get_user_detail(socket.assigns.user_id,
        story_page: params["story_page"],
        word_page: params["word_page"]
      )

    case detail do
      nil ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("User not found."))
         |> redirect(to: AdminRoutes.path("/users"))}

      detail ->
        {:noreply,
         socket
         |> assign(:page_title, "#{detail.user.username} · Admin")
         |> assign(:detail, detail)
         |> assign(:credits_form, to_form(Accounts.change_user_credits(detail.user), as: :user))
         |> stream(:story_progress, detail.story_progress.entries, reset: true)
         |> stream(:words, detail.words.entries, reset: true)}
    end
  end

  @impl true
  def handle_event("set_credits", %{"user" => %{"credits" => credits}}, socket) do
    detail = socket.assigns.detail

    case Accounts.update_credits(detail.user, %{"credits" => credits}) do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign(:detail, %{detail | user: user})
         |> assign(:credits_form, to_form(Accounts.change_user_credits(user), as: :user))
         |> put_flash(:info, gettext("Credits updated."))}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(:credits_form, to_form(changeset, as: :user))
         |> put_flash(:error, gettext("Enter a valid credit balance of zero or greater."))}
    end
  end

  def handle_event("set_credits", _params, socket), do: {:noreply, socket}

  defp redirect_missing(socket) do
    {:ok,
     socket
     |> put_flash(:error, gettext("User not found."))
     |> redirect(to: AdminRoutes.path("/users"))}
  end

  defp detail_page_path(_detail, story_page, word_page)
       when story_page < 1 or word_page < 1,
       do: nil

  defp detail_page_path(detail, story_page, word_page) do
    AdminRoutes.path("/users/#{detail.user.id}",
      story_page: if(story_page > 1, do: story_page),
      word_page: if(word_page > 1, do: word_page)
    )
  end

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {integer, ""} when integer > 0 -> integer
      _ -> nil
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0, do: id
  defp parse_id(_), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} admin_nav={:user}>
      <div id="admin-user-page" class="mx-auto max-w-6xl space-y-6">
        <header class="flex flex-wrap items-start justify-between gap-3">
          <div class="space-y-1">
            <.link
              id="admin-back-to-users"
              navigate={AdminRoutes.path("/users")}
              class="inline-flex items-center gap-1 text-xs font-medium text-base-content/50 transition-colors hover:text-base-content"
            >
              <.icon name="hero-arrow-left" class="size-3.5" />
              {gettext("All users")}
            </.link>
            <h1 id="admin-user-username" class="text-2xl font-semibold tracking-tight">
              {@detail.user.username}
            </h1>
            <p class="text-xs text-base-content/50">
              {gettext("User")} #{@detail.user.id}
            </p>
          </div>
          <.admin_badge tone={:neutral}>
            <.icon name="hero-user" class="size-3.5" />
            {gettext("Account")}
          </.admin_badge>
        </header>

        <section class="grid gap-3 sm:grid-cols-3">
          <div class="rounded-2xl border border-base-300/70 bg-base-200/40 p-4 shadow-sm">
            <p class="flex items-center gap-1.5 text-[0.65rem] font-medium uppercase tracking-wider text-base-content/50">
              <.icon name="hero-calendar-days" class="size-3.5" />
              {gettext("Account created")}
            </p>
            <p id="admin-user-created-at" class="mt-1.5 text-sm font-semibold">
              {format_datetime(@detail.user.inserted_at)}
            </p>
          </div>
          <div class="rounded-2xl border border-base-300/70 bg-base-200/40 p-4 shadow-sm">
            <p class="flex items-center gap-1.5 text-[0.65rem] font-medium uppercase tracking-wider text-base-content/50">
              <.icon name="hero-arrow-right-end-on-rectangle" class="size-3.5" />
              {gettext("Last login")}
            </p>
            <p id="admin-user-last-login" class="mt-1.5 text-sm font-semibold">
              {format_datetime(@detail.last_login_at)}
            </p>
          </div>
          <div class="rounded-2xl border border-base-300/70 bg-base-200/40 p-4 shadow-sm">
            <p class="flex items-center gap-1.5 text-[0.65rem] font-medium uppercase tracking-wider text-base-content/50">
              <.icon name="hero-key" class="size-3.5" />
              {gettext("Active sessions")}
            </p>
            <p id="admin-user-active-sessions" class="mt-1.5 text-sm font-semibold">
              {@detail.active_sessions}
            </p>
          </div>
        </section>

        <section id="admin-user-credits-section" class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/55">
            {gettext("Credits")}
          </h2>
          <div class="flex flex-wrap items-center justify-between gap-4 rounded-2xl border border-base-300/70 bg-base-200/40 p-4 shadow-sm">
            <div>
              <p class="flex items-center gap-1.5 text-[0.65rem] font-medium uppercase tracking-wider text-base-content/50">
                <.icon name="hero-bolt" class="size-3.5" />
                {gettext("Current balance")}
              </p>
              <p id="admin-user-credits" class="mt-1.5 text-2xl font-semibold tabular-nums">
                {@detail.user.credits}
              </p>
            </div>
            <.form
              for={@credits_form}
              id="admin-user-credits-form"
              phx-submit="set_credits"
              class="flex flex-wrap items-end gap-2"
            >
              <.input
                type="number"
                field={@credits_form[:credits]}
                id="admin-user-credits-input"
                label={gettext("Set credits")}
                min="0"
                step="1"
                class="w-32"
              />
              <button
                type="submit"
                id="admin-user-credits-submit"
                class="inline-flex min-h-10 items-center gap-1.5 rounded-xl bg-primary px-4 py-2 text-sm font-semibold text-primary-content shadow-sm transition-transform hover:brightness-105 active:scale-95"
              >
                <.icon name="hero-check" class="size-4" />
                {gettext("Save")}
              </button>
            </.form>
          </div>
        </section>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/55">
            {gettext("Learning activity")}
          </h2>
          <div class="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
            <.admin_stat
              id="admin-user-stories-started"
              label={gettext("Stories started")}
              value={@detail.stats.stories_started}
              icon="hero-book-open"
            />
            <.admin_stat
              id="admin-user-stories-completed"
              label={gettext("Stories completed")}
              value={@detail.stats.stories_completed}
              icon="hero-trophy"
            />
            <.admin_stat
              id="admin-user-stories-in-progress"
              label={gettext("Stories in progress")}
              value={@detail.stats.stories_in_progress}
              icon="hero-clock"
            />
            <.admin_stat
              id="admin-user-words-due"
              label={gettext("Words due")}
              value={@detail.stats.words_due}
              icon="hero-bolt"
            />
            <.admin_stat
              id="admin-user-words-saved"
              label={gettext("Words saved")}
              value={@detail.stats.words_saved}
              icon="hero-rectangle-stack"
            />
            <.admin_stat
              id="admin-user-words-known"
              label={gettext("Words known")}
              value={@detail.stats.words_known}
              icon="hero-check-circle"
            />
            <.admin_stat
              id="admin-user-words-learning"
              label={gettext("Words learning")}
              value={@detail.stats.words_learning}
              icon="hero-sparkles"
            />
            <.admin_stat
              id="admin-user-words-needs-practice"
              label={gettext("Needs practice")}
              value={@detail.stats.words_needs_practice}
              icon="hero-arrow-path"
            />
          </div>
        </section>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/55">
            {gettext("Reading progress")}
          </h2>
          <div class="overflow-x-auto rounded-2xl border border-base-300/70 bg-base-200/25 shadow-sm">
            <table id="admin-user-story-progress-table" class="table w-full">
              <thead>
                <tr class="text-[0.68rem] uppercase tracking-wider text-base-content/50">
                  <th>{gettext("Story")}</th>
                  <th>{gettext("Level")}</th>
                  <th>{gettext("Progress")}</th>
                  <th>{gettext("Last read")}</th>
                  <th>{gettext("Completed")}</th>
                </tr>
              </thead>
              <tbody id="admin-user-story-progress" phx-update="stream">
                <tr id="admin-user-story-progress-empty" class="hidden only:table-row">
                  <td colspan="5" class="py-6 text-center text-sm text-base-content/50">
                    {gettext("No reading progress yet.")}
                  </td>
                </tr>
                <tr :for={{dom_id, progress} <- @streams.story_progress} id={dom_id}>
                  <td>
                    <p class="font-medium">
                      {progress.story.title_en || progress.story.title_zh ||
                        "Story ##{progress.story_id}"}
                    </p>
                    <p class="text-xs text-base-content/45">{progress.story.title_zh}</p>
                  </td>
                  <td>
                    <.admin_badge tone={:info}>
                      {LanguageApp.Languages.level_label(
                        progress.story.language_code,
                        progress.story.hsk_level
                      )}
                    </.admin_badge>
                  </td>
                  <td class="tabular-nums text-xs text-base-content/70">
                    {format_percent(progress.percent_complete)}
                  </td>
                  <td class="whitespace-nowrap text-xs text-base-content/65">
                    {format_datetime(progress.last_read_at)}
                  </td>
                  <td class="whitespace-nowrap text-xs text-base-content/65">
                    {format_datetime(progress.completed_at)}
                  </td>
                </tr>
              </tbody>
            </table>
            <.admin_pagination
              id="admin-user-story-progress-pagination"
              page={@detail.story_progress.page}
              total_pages={@detail.story_progress.total_pages}
              total_count={@detail.story_progress.total_count}
              prev_href={
                if @detail.story_progress.page > 1 do
                  detail_page_path(
                    @detail,
                    @detail.story_progress.page - 1,
                    @detail.words.page
                  )
                end
              }
              next_href={
                if @detail.story_progress.page < @detail.story_progress.total_pages do
                  detail_page_path(
                    @detail,
                    @detail.story_progress.page + 1,
                    @detail.words.page
                  )
                end
              }
            />
          </div>
        </section>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/55">
            {gettext("Vocabulary progress")}
          </h2>
          <div class="overflow-x-auto rounded-2xl border border-base-300/70 bg-base-200/25 shadow-sm">
            <table id="admin-user-words-table" class="table w-full">
              <thead>
                <tr class="text-[0.68rem] uppercase tracking-wider text-base-content/50">
                  <th>{gettext("Word")}</th>
                  <th>{gettext("Pinyin")}</th>
                  <th>{gettext("Status")}</th>
                  <th>{gettext("Reviews")}</th>
                  <th>{gettext("Due")}</th>
                  <th>{gettext("Last reviewed")}</th>
                </tr>
              </thead>
              <tbody id="admin-user-words" phx-update="stream">
                <tr id="admin-user-words-empty" class="hidden only:table-row">
                  <td colspan="6" class="py-6 text-center text-sm text-base-content/50">
                    {gettext("No vocabulary activity yet.")}
                  </td>
                </tr>
                <tr :for={{dom_id, word} <- @streams.words} id={dom_id}>
                  <td>
                    <p class="font-cjk text-base font-medium">
                      {word.dictionary_entry.simplified}
                    </p>
                    <p class="text-xs text-base-content/45">
                      {List.first(word.dictionary_entry.definitions || [])}
                    </p>
                  </td>
                  <td class="text-xs text-base-content/65">{word.dictionary_entry.pinyin}</td>
                  <td>
                    <.admin_badge tone={word_status_tone(word.status)}>{word.status}</.admin_badge>
                  </td>
                  <td class="text-xs tabular-nums text-base-content/65">
                    {word.reps} <span class="text-base-content/35">/ {word.lapses} lapses</span>
                  </td>
                  <td class="whitespace-nowrap text-xs text-base-content/65">
                    {format_datetime(word.due_at)}
                  </td>
                  <td class="whitespace-nowrap text-xs text-base-content/65">
                    {format_datetime(word.last_reviewed_at)}
                  </td>
                </tr>
              </tbody>
            </table>
            <.admin_pagination
              id="admin-user-words-pagination"
              page={@detail.words.page}
              total_pages={@detail.words.total_pages}
              total_count={@detail.words.total_count}
              prev_href={
                if @detail.words.page > 1 do
                  detail_page_path(
                    @detail,
                    @detail.story_progress.page,
                    @detail.words.page - 1
                  )
                end
              }
              next_href={
                if @detail.words.page < @detail.words.total_pages do
                  detail_page_path(
                    @detail,
                    @detail.story_progress.page,
                    @detail.words.page + 1
                  )
                end
              }
            />
          </div>
        </section>

        <section class="space-y-2.5">
          <h2 class="text-sm font-semibold uppercase tracking-[0.14em] text-base-content/55">
            {gettext("Reader settings")}
          </h2>
          <dl
            id="admin-user-settings"
            class="grid gap-x-6 gap-y-3 rounded-2xl border border-base-300/70 bg-base-200/40 p-4 text-sm sm:grid-cols-2 lg:grid-cols-4"
          >
            <div>
              <dt class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/45">
                {gettext("Theme")}
              </dt>
              <dd class="mt-0.5 font-medium">{@detail.settings.theme}</dd>
            </div>
            <div>
              <dt class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/45">
                {gettext("Font size")}
              </dt>
              <dd class="mt-0.5 font-medium">{@detail.settings.font_size}</dd>
            </div>
            <div>
              <dt class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/45">
                {gettext("Pinyin mode")}
              </dt>
              <dd class="mt-0.5 font-medium">{@detail.settings.pinyin_mode}</dd>
            </div>
            <div>
              <dt class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/45">
                {gettext("Playback speed")}
              </dt>
              <dd class="mt-0.5 font-medium tabular-nums">{@detail.settings.playback_speed}×</dd>
            </div>
            <div>
              <dt class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/45">
                {gettext("Show English")}
              </dt>
              <dd class="mt-0.5 font-medium">{boolean_label(@detail.settings.show_english)}</dd>
            </div>
            <div>
              <dt class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/45">
                {gettext("Tone colors")}
              </dt>
              <dd class="mt-0.5 font-medium">{boolean_label(@detail.settings.tone_colors)}</dd>
            </div>
            <div>
              <dt class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/45">
                {gettext("Flashcard mode")}
              </dt>
              <dd class="mt-0.5 font-medium">{@detail.settings.flashcard_mode}</dd>
            </div>
            <div>
              <dt class="text-[0.65rem] font-medium uppercase tracking-wider text-base-content/45">
                {gettext("Shadow reading")}
              </dt>
              <dd class="mt-0.5 font-medium">{boolean_label(@detail.settings.shadow_reading)}</dd>
            </div>
          </dl>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp boolean_label(true), do: gettext("On")
  defp boolean_label(_), do: gettext("Off")

  defp word_status_tone("known"), do: :success
  defp word_status_tone("learning"), do: :info
  defp word_status_tone("needs_practice"), do: :warning
  defp word_status_tone(_), do: :neutral
end
