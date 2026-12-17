defmodule LanguageAppWeb.Admin.UsersLive do
  @moduledoc """
  Admin user directory (`/#{ADMIN_PREFIX}/users`).

  Lists users newest-first with account age, last login, reading activity, and
  vocabulary counts. Rows link to the per-user detail page.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.AdminComponents

  alias LanguageApp.Admin
  alias LanguageAppWeb.AdminRoutes

  @impl true
  def mount(_params, _session, socket) do
    users = Admin.list_users_with_stats()

    {:ok,
     socket
     |> assign(:page_title, "Users · Admin")
     |> assign(:noindex, true)
     |> assign(:user_count, length(users))
     |> stream_configure(:users, dom_id: &"user-row-#{&1.id}")
     |> stream(:users, users, reset: true)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} admin_nav={:users}>
      <div id="admin-users-page" class="mx-auto max-w-6xl space-y-5">
        <header class="flex flex-wrap items-end justify-between gap-3">
          <div class="space-y-1">
            <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
              {gettext("Admin")}
            </p>
            <h1 class="text-2xl font-semibold tracking-tight">{gettext("Users")}</h1>
            <p class="text-sm text-base-content/65">
              {gettext("Select a user to inspect account and learning activity.")}
            </p>
          </div>
          <p id="admin-users-count" class="text-sm text-base-content/55">
            <.admin_badge tone={:neutral}>
              {gettext("%{count} users", count: @user_count)}
            </.admin_badge>
          </p>
        </header>

        <div class="overflow-x-auto rounded-2xl border border-base-300/70 bg-base-200/25 shadow-sm">
          <table id="admin-users-table" class="table w-full">
            <thead>
              <tr class="text-[0.68rem] uppercase tracking-wider text-base-content/50">
                <th>{gettext("User")}</th>
                <th>{gettext("Created")}</th>
                <th>{gettext("Last login")}</th>
                <th>{gettext("Stories")}</th>
                <th>{gettext("Words")}</th>
                <th class="w-0"></th>
              </tr>
            </thead>
            <tbody id="admin-users-tbody" phx-update="stream">
              <tr id="admin-users-empty" class="hidden only:table-row">
                <td colspan="6" class="py-8 text-center text-sm text-base-content/50">
                  {gettext("No users yet.")}
                </td>
              </tr>
              <tr :for={{dom_id, row} <- @streams.users} id={dom_id} class="hover:bg-base-200/50">
                <td>
                  <.link
                    id={"admin-user-link-#{row.id}"}
                    navigate={AdminRoutes.path("/users/#{row.id}")}
                    class="font-medium text-base-content transition-colors hover:text-primary"
                  >
                    {row.user.username}
                  </.link>
                  <p class="text-xs text-base-content/40">#{row.id}</p>
                </td>
                <td class="whitespace-nowrap text-xs text-base-content/65">
                  {format_date(row.user.inserted_at)}
                </td>
                <td class="whitespace-nowrap text-xs text-base-content/65">
                  {format_datetime(row.last_login_at)}
                </td>
                <td class="whitespace-nowrap text-xs tabular-nums text-base-content/70">
                  {row.stories_completed}/{row.stories_started}
                  <span class="text-base-content/40">{gettext("done/started")}</span>
                </td>
                <td class="whitespace-nowrap text-xs tabular-nums text-base-content/70">
                  {row.words_known}/{row.words_saved}
                  <span class="text-base-content/40">{gettext("known/saved")}</span>
                </td>
                <td class="text-right">
                  <.link
                    navigate={AdminRoutes.path("/users/#{row.id}")}
                    aria-label={gettext("View user %{username}", username: row.user.username)}
                    class="inline-flex size-8 items-center justify-center rounded-lg text-base-content/40 transition-colors hover:bg-base-300/50 hover:text-base-content"
                  >
                    <.icon name="hero-chevron-right" class="size-4" />
                  </.link>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
