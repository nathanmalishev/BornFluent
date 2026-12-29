defmodule LanguageAppWeb.Admin.ToolsLive do
  @moduledoc """
  Embedded dev tools (`/#{ADMIN_PREFIX}/tools/:tool`).

  Displays LiveDashboard or the Swoosh mailbox preview inside an iframe while
  keeping the admin sidebar navigation visible. Only available when
  `:dev_routes` is enabled.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.AdminComponents

  alias LanguageAppWeb.AdminRoutes

  @impl true
  def mount(%{"tool" => key}, _session, socket) do
    case get_dev_tool(key) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, gettext("That dev tool is not available."))
         |> redirect(to: AdminRoutes.path())}

      tool ->
        {:ok,
         socket
         |> assign(:page_title, "#{tool.label} · Admin")
         |> assign(:noindex, true)
         |> assign(:tool, tool)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      language={@language}
      admin_nav={@tool.id}
      main_class="flex-1 p-0"
    >
      <div id="admin-tool-page" class="flex h-[calc(100dvh-5.25rem)] flex-col md:h-dvh">
        <div class="flex items-center justify-between gap-3 border-b border-base-300/70 px-4 py-2.5">
          <div class="min-w-0">
            <h1 class="truncate text-sm font-semibold tracking-tight">{@tool.label}</h1>
            <p class="truncate text-xs text-base-content/50">{@tool.description}</p>
          </div>
          <a
            id="admin-tool-open-new"
            href={@tool.src}
            target="_blank"
            rel="noopener"
            class="inline-flex shrink-0 items-center gap-1.5 rounded-lg border border-base-300/70 px-2.5 py-1.5 text-xs font-medium text-base-content/65 transition-colors hover:border-primary/35 hover:text-base-content"
          >
            <.icon name="hero-arrow-top-right-on-square" class="size-3.5" />
            {gettext("Open in new tab")}
          </a>
        </div>
        <iframe
          id="admin-dev-tool-frame"
          src={@tool.src}
          title={@tool.label}
          class="min-h-0 w-full flex-1 border-0 bg-base-100"
        ></iframe>
      </div>
    </Layouts.app>
    """
  end
end
