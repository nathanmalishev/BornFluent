defmodule LanguageAppWeb.AdminComponents do
  @moduledoc """
  Presentational components for the admin portal shell and pages.

  Provides the left sidebar navigation, mobile top navigation, stat cards,
  badges, and formatting helpers shared by admin LiveViews.
  """

  use LanguageAppWeb, :html

  alias LanguageAppWeb.AdminRoutes

  @doc "Returns the dev tool definitions available in the admin portal."
  def dev_tools do
    if dev_routes_enabled?() do
      [
        %{
          id: :live_dashboard,
          key: "live-dashboard",
          label: "Live Dashboard",
          icon: "hero-chart-bar-square",
          href: AdminRoutes.path("/tools/live-dashboard"),
          src: "/dev/dashboard",
          description: "Runtime metrics, processes, Ecto, and request logs."
        },
        %{
          id: :mailbox,
          key: "mailbox",
          label: "Email Mailbox",
          icon: "hero-envelope",
          href: AdminRoutes.path("/tools/mailbox"),
          src: "/dev/mailbox",
          description: "Preview emails captured by the local Swoosh adapter."
        }
      ]
    else
      []
    end
  end

  @doc "Finds a dev tool by its URL key."
  def get_dev_tool(key) when is_binary(key) do
    Enum.find(dev_tools(), &(&1.key == key))
  end

  def get_dev_tool(_), do: nil

  @doc "Returns true when dev-only routes (LiveDashboard/mailbox) are enabled."
  def dev_routes_enabled? do
    Application.get_env(:language_app, :dev_routes, false) == true
  end

  @doc "Builds sidebar navigation sections for the given active item."
  def nav_sections(active) do
    manage = [
      %{
        id: :dashboard,
        label: "Overview",
        icon: "hero-squares-2x2",
        href: AdminRoutes.path(),
        active: active == :dashboard
      },
      %{
        id: :users,
        label: "Users",
        icon: "hero-users",
        href: AdminRoutes.path("/users"),
        active: active in [:users, :user]
      }
    ]

    operations = [
      %{
        id: :oban,
        label: "Oban Dashboard",
        icon: "hero-cog-6-tooth",
        href: AdminRoutes.path("/oban"),
        active: active == :oban
      }
    ]

    dev_tools =
      Enum.map(dev_tools(), fn tool ->
        %{
          id: tool.id,
          label: tool.label,
          icon: tool.icon,
          href: tool.href,
          active: active == tool.id
        }
      end)

    [
      %{title: "Manage", items: manage},
      %{title: "Operations", items: operations},
      %{title: "Dev tools", items: dev_tools}
    ]
    |> Enum.reject(&(&1.items == []))
  end

  attr :active, :atom, default: nil

  @doc "Renders the desktop left sidebar for the admin portal."
  def admin_sidebar(assigns) do
    assigns = assign(assigns, :sections, nav_sections(assigns.active))

    ~H"""
    <aside
      id="admin-sidebar"
      class="hidden w-64 shrink-0 flex-col border-r border-base-300/70 bg-base-200/35 md:flex"
    >
      <div class="flex h-16 items-center border-b border-base-300/60 px-5">
        <.link
          id="admin-brand-link"
          navigate={AdminRoutes.path()}
          class="inline-flex items-center gap-2.5 rounded-lg focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-primary"
        >
          <img
            src={~p"/images/logo-mark.svg"}
            alt=""
            width="28"
            height="28"
            class="size-7 shrink-0 rounded-[22%] shadow-sm"
          />
          <span class="flex min-w-0 flex-col leading-none">
            <span class="font-serif text-lg tracking-tight">
              <span class="font-semibold">Born</span><span class="font-bold text-primary">Fluent</span>
            </span>
            <span class="mt-1 text-[0.6rem] font-semibold uppercase tracking-[0.16em] text-base-content/50">
              Admin
            </span>
          </span>
        </.link>
      </div>

      <nav aria-label="Admin navigation" class="flex-1 space-y-5 overflow-y-auto px-3 py-4">
        <div :for={section <- @sections} class="space-y-1">
          <p class="px-3 pb-1 text-[0.65rem] font-semibold uppercase tracking-[0.16em] text-base-content/40">
            {section.title}
          </p>
          <.admin_nav_link
            :for={item <- section.items}
            id={"admin-nav-#{item.id}"}
            href={item.href}
            icon={item.icon}
            label={item.label}
            active={item.active}
          />
        </div>
      </nav>

      <div class="border-t border-base-300/60 p-4">
        <.link
          href={~p"/"}
          id="admin-back-to-app"
          class="flex items-center justify-center gap-2 rounded-xl border border-base-300/70 bg-base-100/50 px-3 py-2 text-xs font-medium text-base-content/70 transition-colors hover:border-primary/35 hover:text-base-content"
        >
          <.icon name="hero-arrow-left" class="size-4" />
          {gettext("Back to app")}
        </.link>
      </div>
    </aside>
    """
  end

  attr :active, :atom, default: nil

  @doc "Renders the compact mobile navigation bar for the admin portal."
  def admin_mobile_nav(assigns) do
    assigns = assign(assigns, :items, nav_sections(assigns.active) |> Enum.flat_map(& &1.items))

    ~H"""
    <header
      id="admin-mobile-nav"
      class="sticky top-0 z-30 border-b border-base-300/70 bg-base-100/95 backdrop-blur-md md:hidden"
    >
      <div class="flex items-center justify-between gap-3 px-4 py-3">
        <.link navigate={AdminRoutes.path()} class="inline-flex items-center gap-2">
          <img
            src={~p"/images/logo-mark.svg"}
            alt=""
            width="24"
            height="24"
            class="size-6 shrink-0 rounded-[22%]"
          />
          <span class="font-serif text-base font-semibold tracking-tight">
            Born<span class="font-bold text-primary">Fluent</span>
            <span class="ml-1 text-[0.6rem] font-sans font-semibold uppercase tracking-[0.14em] text-base-content/45">
              Admin
            </span>
          </span>
        </.link>
        <.link
          href={~p"/"}
          class="rounded-lg px-2 py-1 text-xs font-medium text-base-content/60 hover:text-base-content"
        >
          {gettext("App")}
        </.link>
      </div>
      <nav aria-label="Admin navigation" class="flex gap-1 overflow-x-auto px-3 pb-2">
        <.admin_mobile_link :for={item <- @items} item={item} />
      </nav>
    </header>
    """
  end

  attr :item, :map, required: true

  defp admin_mobile_link(assigns) do
    ~H"""
    <.link
      id={"admin-mobile-nav-#{@item.id}"}
      navigate={@item.href}
      aria-current={if @item.active, do: "page", else: nil}
      class={[
        "inline-flex shrink-0 items-center gap-1.5 rounded-full px-3 py-1.5 text-xs font-medium transition-colors",
        if(@item.active,
          do: "bg-primary/15 text-primary",
          else: "text-base-content/60 hover:bg-base-200 hover:text-base-content"
        )
      ]}
    >
      <.icon name={@item.icon} class="size-3.5" />
      {@item.label}
    </.link>
    """
  end

  attr :id, :string, required: true
  attr :href, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :active, :boolean, default: false

  @doc "Renders a single desktop sidebar navigation link."
  def admin_nav_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@href}
      aria-current={if @active, do: "page", else: nil}
      class={[
        "flex items-center gap-2.5 rounded-xl px-3 py-2 text-sm font-medium transition-colors duration-150",
        if(@active,
          do: "bg-primary/10 text-primary",
          else: "text-base-content/65 hover:bg-base-200/70 hover:text-base-content"
        )
      ]}
    >
      <.icon name={@icon} class={["size-4 shrink-0", !@active && "opacity-75"]} />
      <span class="truncate">{@label}</span>
    </.link>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :icon, :string, required: true
  attr :hint, :string, default: nil

  @doc "Renders a compact admin stat card."
  def admin_stat(assigns) do
    ~H"""
    <div class="rounded-2xl border border-base-300/70 bg-base-200/40 p-4 shadow-sm">
      <div class="flex items-center gap-1.5 text-[0.65rem] font-medium uppercase tracking-wider text-base-content/50">
        <.icon name={@icon} class="size-3.5" />
        {@label}
      </div>
      <p id={@id} class="mt-1.5 text-2xl font-semibold tabular-nums">{@value}</p>
      <p :if={@hint} class="mt-0.5 text-xs text-base-content/50">{@hint}</p>
    </div>
    """
  end

  attr :id, :string, default: nil
  attr :tone, :atom, values: [:neutral, :success, :warning, :error, :info], default: :neutral
  attr :class, :any, default: nil
  slot :inner_block, required: true

  @doc "Renders a small status badge."
  def admin_badge(assigns) do
    ~H"""
    <span
      id={@id}
      class={[
        "inline-flex items-center gap-1 rounded-full px-2 py-0.5 text-[0.65rem] font-semibold uppercase tracking-wider",
        badge_tone_class(@tone),
        @class
      ]}
    >
      {render_slot(@inner_block)}
    </span>
    """
  end

  attr :id, :string, required: true
  attr :page, :integer, required: true
  attr :total_pages, :integer, required: true
  attr :total_count, :integer, required: true
  attr :prev_href, :string, default: nil
  attr :next_href, :string, default: nil

  @doc "Renders pagination summary and previous/next controls for an admin table."
  def admin_pagination(assigns) do
    ~H"""
    <nav
      id={@id}
      aria-label={gettext("Pagination")}
      class="flex flex-wrap items-center justify-between gap-3 border-t border-base-300/70 px-4 py-3 text-xs text-base-content/55"
    >
      <p id={"#{@id}-summary"}>
        {gettext("Page %{page} of %{pages}", page: @page, pages: @total_pages)}
        <span aria-hidden="true">·</span>
        {gettext("%{count} total", count: @total_count)}
      </p>
      <div class="flex items-center gap-1.5">
        <.link
          :if={@prev_href}
          id={"#{@id}-prev"}
          patch={@prev_href}
          rel="prev"
          class="inline-flex items-center gap-1 rounded-lg border border-base-300/70 px-2.5 py-1.5 font-medium text-base-content/70 transition-colors hover:border-primary/35 hover:text-base-content"
        >
          <.icon name="hero-chevron-left" class="size-3.5" />
          {gettext("Previous")}
        </.link>
        <span
          :if={is_nil(@prev_href)}
          id={"#{@id}-prev-disabled"}
          aria-disabled="true"
          class="inline-flex items-center gap-1 rounded-lg border border-base-300/50 px-2.5 py-1.5 font-medium text-base-content/30"
        >
          <.icon name="hero-chevron-left" class="size-3.5" />
          {gettext("Previous")}
        </span>
        <.link
          :if={@next_href}
          id={"#{@id}-next"}
          patch={@next_href}
          rel="next"
          class="inline-flex items-center gap-1 rounded-lg border border-base-300/70 px-2.5 py-1.5 font-medium text-base-content/70 transition-colors hover:border-primary/35 hover:text-base-content"
        >
          {gettext("Next")}
          <.icon name="hero-chevron-right" class="size-3.5" />
        </.link>
        <span
          :if={is_nil(@next_href)}
          id={"#{@id}-next-disabled"}
          aria-disabled="true"
          class="inline-flex items-center gap-1 rounded-lg border border-base-300/50 px-2.5 py-1.5 font-medium text-base-content/30"
        >
          {gettext("Next")}
          <.icon name="hero-chevron-right" class="size-3.5" />
        </span>
      </div>
    </nav>
    """
  end

  @doc "Formats a UTC datetime for display in admin tables."
  def format_datetime(nil), do: "—"

  def format_datetime(%DateTime{} = datetime) do
    Calendar.strftime(datetime, "%b %-d, %Y · %H:%M UTC")
  end

  def format_datetime(%NaiveDateTime{} = datetime) do
    Calendar.strftime(datetime, "%b %-d, %Y · %H:%M UTC")
  end

  def format_datetime(_), do: "—"

  @doc "Formats a UTC date for display in admin tables."
  def format_date(nil), do: "—"

  def format_date(%DateTime{} = datetime) do
    Calendar.strftime(datetime, "%b %-d, %Y")
  end

  def format_date(%NaiveDateTime{} = datetime) do
    Calendar.strftime(datetime, "%b %-d, %Y")
  end

  def format_date(_), do: "—"

  @doc "Formats a percent value rounded to one decimal place."
  def format_percent(value) when is_number(value) do
    "#{Float.round(value * 1.0, 1)}%"
  end

  def format_percent(_), do: "—"

  @doc "Maps an Oban job state to a badge tone."
  def oban_state_tone("completed"), do: :success
  def oban_state_tone("executing"), do: :info
  def oban_state_tone("available"), do: :info
  def oban_state_tone("scheduled"), do: :neutral
  def oban_state_tone("retryable"), do: :warning
  def oban_state_tone("discarded"), do: :error
  def oban_state_tone("cancelled"), do: :error
  def oban_state_tone(_), do: :neutral

  defp badge_tone_class(:success), do: "bg-emerald-500/10 text-emerald-700 dark:text-emerald-300"
  defp badge_tone_class(:warning), do: "bg-amber-500/10 text-amber-700 dark:text-amber-300"
  defp badge_tone_class(:error), do: "bg-error/10 text-error"
  defp badge_tone_class(:info), do: "bg-sky-500/10 text-sky-700 dark:text-sky-300"
  defp badge_tone_class(_), do: "bg-base-300/60 text-base-content/60"
end
