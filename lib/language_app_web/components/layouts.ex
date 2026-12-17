defmodule LanguageAppWeb.Layouts do
  @moduledoc """
  Application layouts and shell components.

  `app/1` renders the mobile-first app shell: a centered content column, a fixed
  bottom navigation bar (Library `/`, Vocab `/vocab`, Settings `/settings`,
  Account `/account` or `/users/log-in` when signed out), and the flash group.

  All LiveView templates and controller-rendered pages render inside:

      <Layouts.app flash={@flash} current_scope={@current_scope}>
        ...
      </Layouts.app>

  Optional attrs:

    * `active_nav` - `:library | :vocab | :settings | :account` to highlight a
      bottom-nav item
    * `hide_nav` - set `true` to hide the bottom nav (used by auth pages)

  `<.flash_group>` lives only in this module; never call it from other
  templates. Current user is available via `current_user(assigns)` or
  `current_scope(assigns)` (imported into templates by `LanguageAppWeb`).
  """
  use LanguageAppWeb, :html

  # Embed all files in layouts/* within this module.
  embed_templates "layouts/*"

  @doc """
  Renders the app shell with bottom navigation and flash group.

  ## Examples

      <Layouts.app flash={@flash} current_scope={@current_scope}>
        <h1>Content</h1>
      </Layouts.app>

      <Layouts.app flash={@flash} current_scope={@current_scope} active_nav={:vocab}>
        ...
      </Layouts.app>
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :active_nav, :atom,
    default: nil,
    doc: "highlighted bottom nav item: :library, :vocab, :settings, or :account"

  attr :hide_nav, :boolean, default: false, doc: "hide the bottom navigation bar"

  slot :inner_block, required: true

  def app(assigns) do
    user = current_user(assigns)
    active_nav = Map.get(assigns, :active_nav)

    assigns =
      assigns
      |> assign(:signed_in?, not is_nil(user))
      |> assign(:account_path, if(user, do: ~p"/account", else: ~p"/users/log-in"))
      |> assign(:account_active, active_nav == :account and not is_nil(user))

    ~H"""
    <div class="flex min-h-dvh flex-col bg-base-100 text-base-content">
      <main
        id="main-content"
        class={[
          "mx-auto w-full max-w-2xl flex-1 px-4 pt-5 sm:px-6",
          if(@hide_nav, do: "pb-10", else: "pb-28")
        ]}
      >
        {render_slot(@inner_block)}
      </main>

      <nav
        :if={!@hide_nav}
        id="bottom-nav"
        aria-label={gettext("Primary navigation")}
        class="fixed inset-x-0 bottom-0 z-30 border-t border-base-300/70 bg-base-100/90 backdrop-blur-md supports-[backdrop-filter]:bg-base-100/75"
      >
        <div class="mx-auto flex w-full max-w-2xl items-stretch gap-1 px-2 pb-[max(0.5rem,env(safe-area-inset-bottom))] pt-1.5">
          <.nav_link
            id="nav-library"
            href={~p"/"}
            icon="hero-book-open"
            label={gettext("Library")}
            active={@active_nav == :library}
          />
          <.nav_link
            id="nav-vocab"
            href={~p"/vocab"}
            icon="hero-rectangle-stack"
            label={gettext("Vocab")}
            active={@active_nav == :vocab}
          />
          <.nav_link
            id="nav-settings"
            href={~p"/settings"}
            icon="hero-adjustments-horizontal"
            label={gettext("Settings")}
            active={@active_nav == :settings}
          />
          <.nav_link
            id="nav-account"
            href={@account_path}
            icon="hero-user-circle"
            label={gettext("Account")}
            active={@account_active}
          />
        </div>
      </nav>

      <.flash_group flash={@flash} />

      <div id="theme-sync" phx-hook=".ThemeSync" hidden></div>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".ThemeSync">
        export default {
          mounted() {
            this.handleEvent("set-theme", (payload) => {
              const theme = payload && payload.theme;

              if (theme) {
                window.dispatchEvent(new CustomEvent("phx:set-theme", {detail: {theme}}));
              }
            });
          },
        };
      </script>
    </div>
    """
  end

  @doc """
  Renders a bottom navigation item. Uses `<.link navigate>` for LiveView routes
  and falls back to a full navigation for dead views (such as `/users/log-in`).
  """
  attr :id, :string, required: true
  attr :href, :string, required: true
  attr :icon, :string, required: true
  attr :label, :string, required: true
  attr :active, :boolean, default: false

  def nav_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@href}
      aria-current={if @active, do: "page", else: nil}
      class={[
        "flex min-h-11 flex-1 flex-col items-center justify-center gap-1 rounded-xl px-2 py-1.5 text-[0.7rem] font-medium transition-colors duration-150",
        if(@active,
          do: "bg-primary/10 text-primary",
          else: "text-base-content/60 hover:bg-base-200/70 hover:text-base-content"
        )
      ]}
    >
      <.icon name={@icon} class={["size-6", !@active && "opacity-80"]} />
      <span>{@label}</span>
    </.link>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages to display"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides a light/warm/dark theme toggle based on the `data-theme` attribute.

  The pre-paint script in `root.html.heex` applies the stored theme and handles
  `phx:set-theme` events dispatched via `JS.dispatch("phx:set-theme", detail:
  %{theme: "warm"})`.
  """
  attr :class, :any, default: nil

  def theme_toggle(assigns) do
    ~H"""
    <div class={[
      "relative flex flex-row items-center rounded-full border border-base-300 bg-base-200 p-1",
      @class
    ]}>
      <button
        type="button"
        class="flex flex-1 cursor-pointer items-center justify-center rounded-full p-1.5 text-base-content/70 transition-colors hover:text-base-content"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
        aria-label={gettext("Dark theme")}
        title={gettext("Dark")}
      >
        <.icon name="hero-moon-micro" class="size-4" />
      </button>
      <button
        type="button"
        class="flex flex-1 cursor-pointer items-center justify-center rounded-full p-1.5 text-base-content/70 transition-colors hover:text-base-content"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
        aria-label={gettext("Light theme")}
        title={gettext("Light")}
      >
        <.icon name="hero-sun-micro" class="size-4" />
      </button>
      <button
        type="button"
        class="flex flex-1 cursor-pointer items-center justify-center rounded-full p-1.5 text-base-content/70 transition-colors hover:text-base-content"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="warm"
        aria-label={gettext("Warm theme")}
        title={gettext("Warm")}
      >
        <.icon name="hero-fire-micro" class="size-4" />
      </button>
    </div>
    """
  end
end
