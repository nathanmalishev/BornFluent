defmodule LanguageAppWeb.Admin.ObanLive do
  @moduledoc """
  Admin Oban page (`/#{ADMIN_PREFIX}/oban`).

  Embeds the official Oban Web dashboard (mounted at `/oban-web`) inside the
  admin shell, mirroring the dev tools pattern so the admin navigation stays
  visible. All job inspection and queue/job actions are handled by Oban Web.
  """
  use LanguageAppWeb, :live_view

  @oban_web_path "/oban-web"

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Oban Dashboard · Admin")
     |> assign(:noindex, true)
     |> assign(:oban_web_path, @oban_web_path)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      admin_nav={:oban}
      main_class="flex-1 p-0"
    >
      <div id="admin-oban-page" class="flex h-[calc(100dvh-5.25rem)] flex-col md:h-dvh">
        <div class="flex items-center justify-between gap-3 border-b border-base-300/70 px-4 py-2.5">
          <div class="min-w-0">
            <h1 class="truncate text-sm font-semibold tracking-tight">
              {gettext("Oban Dashboard")}
            </h1>
            <p class="truncate text-xs text-base-content/50">
              {gettext("Official Oban Web dashboard for queues, jobs, and metrics.")}
            </p>
          </div>
          <a
            id="admin-oban-open-new"
            href={@oban_web_path}
            target="_blank"
            rel="noopener"
            class="inline-flex shrink-0 items-center gap-1.5 rounded-lg border border-base-300/70 px-2.5 py-1.5 text-xs font-medium text-base-content/65 transition-colors hover:border-primary/35 hover:text-base-content"
          >
            <.icon name="hero-arrow-top-right-on-square" class="size-3.5" />
            {gettext("Open in new tab")}
          </a>
        </div>
        <iframe
          id="admin-oban-frame"
          src={@oban_web_path}
          title={gettext("Oban Dashboard")}
          class="min-h-0 w-full flex-1 border-0 bg-base-100"
        ></iframe>
      </div>
    </Layouts.app>
    """
  end
end
