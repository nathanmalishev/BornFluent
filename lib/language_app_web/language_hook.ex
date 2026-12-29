defmodule LanguageAppWeb.LanguageHook do
  @moduledoc """
  LiveView `on_mount` hooks that assign the current study language.

  Language-prefixed routes (`/:language/...`) use `:set_language`; legacy
  unprefixed routes use `:default_language` (Chinese) so existing URLs keep
  working.
  """

  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4]

  alias LanguageApp.Languages

  @doc """
  Requires a study language to have been chosen for this session. First-time
  visitors (no valid `language_code` in the session) are sent to the language
  onboarding screen instead of guessing a default.
  """
  def on_mount(:require_language, _params, session, socket) do
    case Languages.normalize(session["language_code"]) do
      nil ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/welcome")}

      _code ->
        {:cont, socket}
    end
  end

  def on_mount(:from_session, _params, session, socket) do
    language = Languages.get(session["language_code"] || "zh") || Languages.default()

    socket =
      socket
      |> assign_language(language)
      |> assign(
        :session_language_code,
        Languages.normalize(session["language_code"]) || language.code()
      )
      |> assign(:language_route_prefixed?, true)
      |> assign(:current_path, "/")
      |> attach_hook(:language_current_path, :handle_params, fn _params, uri, socket ->
        {:cont, assign(socket, :current_path, URI.parse(uri).path || "/")}
      end)

    {:cont, socket}
  end

  def on_mount(:default_language, _params, session, socket) do
    socket =
      socket
      |> assign_language(Languages.default())
      |> assign(:session_language_code, Languages.normalize(session["language_code"]) || "zh")
      |> assign(:language_route_prefixed?, false)
      |> assign(:current_path, "/")
      |> attach_hook(:language_current_path, :handle_params, fn _params, uri, socket ->
        {:cont, assign(socket, :current_path, URI.parse(uri).path || "/")}
      end)

    {:cont, socket}
  end

  def on_mount(:set_language, %{"language" => code}, _session, socket) do
    case Languages.get(code) do
      nil ->
        socket =
          socket
          |> Phoenix.LiveView.put_flash(:error, "Unsupported language.")
          |> Phoenix.LiveView.redirect(to: "/")
          |> attach_default_redirect_hook()

        {:halt, socket}

      language ->
        socket =
          socket
          |> assign_language(language)
          |> attach_hook(:language_handle_params, :handle_params, fn _params, uri, socket ->
            # Keep the language assign available after LiveView reconnect /
            # handle_params updates and record the canonical current path for
            # the language switcher.
            path = URI.parse(uri).path || "/"

            socket =
              socket
              |> assign(:language, language)
              |> assign(:language_code, language.code())
              |> assign(
                :language_prefix,
                LanguageAppWeb.LanguageHelpers.language_prefix(language)
              )
              |> assign(:current_path, path)

            {:cont, socket}
          end)

        {:cont, socket}
    end
  end

  def on_mount(:set_language, _params, _session, socket) do
    {:cont, assign_language(socket, Languages.default())}
  end

  defp assign_language(socket, language) do
    LanguageAppWeb.LanguageHelpers.put_scoped_language(language.code())

    socket
    |> assign(:language, language)
    |> assign(:language_code, language.code())
    |> assign(:language_prefix, LanguageAppWeb.LanguageHelpers.language_prefix(language))
    |> assign(:language_features, language.features())
  end

  defp attach_default_redirect_hook(socket) do
    attach_hook(socket, :language_invalid_redirect, :handle_params, fn _params, _uri, socket ->
      {:cont, socket}
    end)
  end
end
