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

    * `active_nav` - `:library | :vocab | :practice | :settings | :account` to
      highlight a bottom-nav item
    * `hide_nav` - set `true` to hide the bottom nav (used by auth pages)
    * `hide_footer` - set `true` to hide the site footer (used by the reader)
    * `main_class` - override the default `<main>` classes (padding, max width)

  `<.flash_group>` lives only in this module; never call it from other
  templates. Current user is available via `current_user(assigns)` or
  `current_scope(assigns)` (imported into templates by `LanguageAppWeb`).
  """
  use LanguageAppWeb, :html

  import LanguageAppWeb.AdminComponents, only: [admin_sidebar: 1, admin_mobile_nav: 1]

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

  attr :language, :any, default: nil, doc: "current study language module"

  attr :current_path, :string, default: "/", doc: "current path for the language switcher"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :active_nav, :atom,
    default: nil,
    doc: "highlighted bottom nav item: :library, :vocab, :practice, :settings, or :account"

  attr :hide_nav, :boolean, default: false, doc: "hide the bottom navigation bar"

  attr :hide_footer, :boolean, default: false, doc: "hide the site footer"

  attr :main_class, :any, default: nil, doc: "override the default <main> classes"

  attr :admin_nav, :atom,
    default: nil,
    doc: "render the admin shell with this active nav item (e.g. :dashboard, :users, :oban)"

  slot :inner_block, required: true

  def app(assigns) do
    user = current_user(assigns)
    active_nav = Map.get(assigns, :active_nav)
    language = assigns[:language] || LanguageApp.Languages.default()
    language_features = language.features()

    assigns =
      assigns
      |> assign(:language, language)
      |> assign(:language_features, language_features)
      |> assign(:signed_in?, not is_nil(user))
      |> assign(:home_path, language_path(language, "/"))
      |> assign(:vocab_path, language_path(language, "/vocab"))
      |> assign(:practice_path, language_path(language, "/practice"))
      |> assign(:settings_path, language_path(language, "/settings"))
      |> assign(
        :account_path,
        if(user, do: language_path(language, "/account"), else: ~p"/users/log-in")
      )
      |> assign(:account_active, active_nav == :account and not is_nil(user))
      |> assign(:language_name, language.name())
      |> assign(:language_description, language.locale())

    ~H"""
    <div class="app-top-safe min-h-dvh bg-base-100 text-base-content">
      <%= if @admin_nav do %>
        <div id="admin-shell" class="flex min-h-dvh">
          <.admin_sidebar active={@admin_nav} />
          <div class="flex min-w-0 flex-1 flex-col">
            <.admin_mobile_nav active={@admin_nav} />
            <main
              id="main-content"
              class={@main_class || "flex-1 px-5 py-6 sm:px-8"}
            >
              {render_slot(@inner_block)}
            </main>
          </div>
        </div>
      <% else %>
        <div class="flex min-h-dvh flex-col bg-base-100 text-base-content">
          <main
            id="main-content"
            class={
              @main_class ||
                [
                  "mx-auto w-full max-w-2xl flex-1",
                  "px-4 pt-5 sm:px-6",
                  if(@hide_nav, do: "pb-10", else: "pb-32")
                ]
            }
          >
            {render_slot(@inner_block)}

            <footer
              :if={!@hide_footer}
              id="site-footer"
              class="mt-10 flex flex-col items-center gap-1 border-t border-base-300/60 py-4 text-center text-xs text-base-content/45"
            >
              <div class="flex items-center gap-3">
                <.link navigate={~p"/privacy"} class="transition-colors hover:text-base-content">
                  {gettext("Privacy")}
                </.link>
                <span aria-hidden="true">·</span>
                <.link navigate={~p"/terms"} class="transition-colors hover:text-base-content">
                  {gettext("Terms")}
                </.link>
                <span aria-hidden="true">·</span>
                <.link navigate={~p"/attribution"} class="transition-colors hover:text-base-content">
                  {gettext("Attribution")}
                </.link>
              </div>
              <p>{gettext("BornFluent · %{language} graded reader", language: @language_name)}</p>
            </footer>
          </main>

          <nav
            :if={!@hide_nav}
            id="bottom-nav"
            aria-label={gettext("Primary navigation")}
            class="pointer-events-none fixed inset-x-0 bottom-0 z-30 flex justify-center px-3"
            style="padding-bottom: max(0.75rem, var(--bf-safe-bottom))"
          >
            <div class="pointer-events-auto flex w-full max-w-md items-stretch gap-1 rounded-[1.75rem] border border-base-300/60 bg-base-100/75 p-1.5 shadow-[0_12px_36px_-12px_rgb(0_0_0/0.55),0_1px_0_0_rgb(255_255_255/0.05)_inset] backdrop-blur-xl backdrop-saturate-150 supports-[backdrop-filter]:bg-base-100/60">
              <.nav_link
                id="nav-library"
                href={@home_path}
                icon="hero-book-open"
                label={gettext("Library")}
                active={@active_nav == :library}
              />
              <.nav_link
                id="nav-vocab"
                href={@vocab_path}
                icon="hero-rectangle-stack"
                label={gettext("Vocab")}
                active={@active_nav == :vocab}
              />
              <.nav_link
                :if={@language_features[:assessment]}
                id="nav-practice"
                href={@practice_path}
                icon="hero-microphone"
                label={gettext("Practice")}
                active={@active_nav == :practice}
              />
              <.nav_link
                id="nav-settings"
                href={@settings_path}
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
        </div>
      <% end %>

      <.flash_group flash={@flash} />
    </div>
    """
  end

  @default_description "BornFluent is a graded reader for Mandarin Chinese (HSK 1–9), Russian, Spanish, and French (CEFR A1–C2) with synchronized audio, tap-to-look-up words, and spaced-repetition vocabulary review."

  @doc "Default meta description used when a page does not assign `:page_description`."
  def default_description, do: @default_description

  @doc "JSON-LD structured data for the BornFluent website."
  def default_json_ld do
    %{
      "@context" => "https://schema.org",
      "@type" => "WebSite",
      "name" => "BornFluent",
      "alternateName" => "BornFluent Chinese, Russian, Spanish & French Graded Reader",
      "url" => url(~p"/"),
      "description" => @default_description,
      "inLanguage" => ["en", "zh", "ru", "es", "fr"]
    }
  end

  @doc """
  Encodes a map as safe JSON for an inline JSON-LD script tag.
  """
  def json_ld(data) when is_map(data) do
    data
    |> Jason.encode!()
    |> String.replace("<", "\\u003c")
    |> Phoenix.HTML.raw()
  end

  @doc """
  Renders the BornFluent brand lockup: the rising-reader mark and wordmark.

  ## Options

    * `:size` - `:sm` (compact header use) or `:lg` (auth pages)
    * `:tagline` - show "Graded Reader" under the wordmark (defaults
      to `true` for `:lg` and `false` for `:sm`)
    * `:navigate` - optional LiveView path; wraps the lockup in a link when set
  """
  attr :id, :string, default: "brand"
  attr :size, :atom, values: [:sm, :lg], default: :sm
  attr :tagline, :boolean, default: nil
  attr :navigate, :string, default: nil
  attr :class, :any, default: nil

  def brand(assigns) do
    assigns =
      assigns
      |> assign(
        :tagline,
        if(is_nil(assigns.tagline), do: assigns.size == :lg, else: assigns.tagline)
      )
      |> assign(:mark_class, if(assigns.size == :lg, do: "size-14", else: "size-7"))
      |> assign(:word_class, if(assigns.size == :lg, do: "text-4xl", else: "text-xl"))

    ~H"""
    <%= if @navigate do %>
      <.link
        id={@id}
        navigate={@navigate}
        aria-label={gettext("BornFluent home")}
        class={[
          "inline-flex items-center gap-2.5 rounded-xl outline-none transition-opacity hover:opacity-90 focus-visible:ring-2 focus-visible:ring-primary/60",
          @class
        ]}
      >
        <img
          src={~p"/images/logo-mark.svg"}
          alt=""
          width={if(@size == :lg, do: "56", else: "28")}
          height={if(@size == :lg, do: "56", else: "28")}
          class={["shrink-0 rounded-[22%] shadow-sm", @mark_class]}
        />
        <span class="flex min-w-0 flex-col leading-none">
          <span class={["font-serif tracking-tight text-base-content", @word_class]}>
            <span class="font-semibold">Born</span><span class="font-bold text-primary">Fluent</span>
          </span>
          <span
            :if={@tagline}
            class="mt-2 text-[0.66rem] font-semibold uppercase tracking-[0.18em] text-base-content/55"
          >
            Graded Reader
          </span>
        </span>
      </.link>
    <% else %>
      <span id={@id} class={["inline-flex items-center gap-2.5", @class]}>
        <img
          src={~p"/images/logo-mark.svg"}
          alt=""
          width={if(@size == :lg, do: "56", else: "28")}
          height={if(@size == :lg, do: "56", else: "28")}
          class={["shrink-0 rounded-[22%] shadow-sm", @mark_class]}
        />
        <span class="flex min-w-0 flex-col leading-none">
          <span class={["font-serif tracking-tight text-base-content", @word_class]}>
            <span class="font-semibold">Born</span><span class="font-bold text-primary">Fluent</span>
          </span>
          <span
            :if={@tagline}
            class="mt-2 text-[0.66rem] font-semibold uppercase tracking-[0.18em] text-base-content/55"
          >
            Graded Reader
          </span>
        </span>
      </span>
    <% end %>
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
        "flex min-h-[3.25rem] flex-1 flex-col items-center justify-center gap-0.5 rounded-[1.35rem] px-1 py-2 text-[0.64rem] font-semibold tracking-tight transition-all duration-200 active:scale-95",
        if(@active,
          do: "bg-primary text-primary-content shadow-md shadow-primary/25",
          else: "text-base-content/55 hover:bg-base-200/60 hover:text-base-content"
        )
      ]}
    >
      <.icon name={@icon} class={["size-[1.35rem]", !@active && "opacity-85"]} />
      <span class="leading-none">{@label}</span>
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
    <div
      id={@id}
      aria-live="polite"
      class="pointer-events-none fixed inset-x-0 z-50 flex flex-col items-center gap-2 px-3 sm:px-4"
      style="top: calc(var(--bf-safe-top) + 0.75rem)"
    >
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
        data-phx-theme="light"
        aria-label={gettext("White theme")}
        title={gettext("White")}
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
    </div>
    """
  end
end
