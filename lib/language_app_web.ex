defmodule LanguageAppWeb do
  @moduledoc """
  The entrypoint for defining your web interface, such
  as controllers, components, channels, and so on.

  This can be used in your application as:

      use LanguageAppWeb, :controller
      use LanguageAppWeb, :html

  The definitions below will be executed for every controller,
  component, etc, so keep them short and clean, focused
  on imports, uses and aliases.

  Do NOT define functions inside the quoted expressions
  below. Instead, define additional modules and import
  those modules here.
  """

  def static_paths,
    do:
      ~w(assets fonts images favicon.ico favicon.svg apple-touch-icon.png android-chrome-192x192.png android-chrome-512x512.png maskable-512x512.png site.webmanifest)

  @doc """
  Returns the `current_scope` assign (a `LanguageApp.Accounts.Scope` struct or nil).

  Use `current_user/1` when you only need the signed-in user struct.
  """
  def current_scope(assigns) when is_map(assigns), do: Map.get(assigns, :current_scope)

  @doc """
  Returns the signed-in `%LanguageApp.Accounts.User{}` or nil.

  Reads `current_scope.user` first (Phoenix 1.8 convention) and falls back to
  the `:current_user` assign. Works in layouts, LiveViews, and controller
  templates.
  """
  def current_user(assigns) when is_map(assigns) do
    case Map.get(assigns, :current_scope) do
      %{user: %{} = user} -> user
      _ -> Map.get(assigns, :current_user)
    end
  end

  def router do
    quote do
      use Phoenix.Router, helpers: false

      # Import common connection and controller functions to use in pipelines
      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def channel do
    quote do
      use Phoenix.Channel
    end
  end

  def controller do
    quote do
      use Phoenix.Controller, formats: [:html, :json]

      use Gettext, backend: LanguageAppWeb.Gettext

      import Plug.Conn

      unquote(verified_routes())
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView

      unquote(html_helpers())
    end
  end

  def live_component do
    quote do
      use Phoenix.LiveComponent

      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component

      # Import convenience functions from controllers
      import Phoenix.Controller,
        only: [get_csrf_token: 0, view_module: 1, view_template: 1]

      # Include general helpers for rendering HTML
      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      # Translation
      use Gettext, backend: LanguageAppWeb.Gettext

      # HTML escaping functionality
      import Phoenix.HTML
      # Core UI components (includes the `<.icon>` heroicons component)
      import LanguageAppWeb.CoreComponents

      # Current scope/user helpers (current_scope/1, current_user/1)
      import LanguageAppWeb, only: [current_scope: 1, current_user: 1]

      # Language-aware URL helpers
      import LanguageAppWeb.LanguageHelpers,
        only: [
          current_language: 1,
          language_path: 2,
          route_language_path: 3,
          language_home_path: 1,
          language_switch_path: 2,
          language_switch_label: 1,
          other_language: 1,
          absolute_language_url: 2,
          scoped_path: 1,
          route_prefix: 1
        ]

      # Common modules used in templates
      alias Phoenix.LiveView.JS
      alias LanguageAppWeb.Layouts
      alias LanguageApp.Accounts.Scope

      # Routes generation with the ~p sigil
      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: LanguageAppWeb.Endpoint,
        router: LanguageAppWeb.Router,
        statics: LanguageAppWeb.static_paths()
    end
  end

  @doc """
  When used, dispatch to the appropriate controller/live_view/etc.
  """
  defmacro __using__(which) when is_atom(which) do
    apply(__MODULE__, which, [])
  end
end
