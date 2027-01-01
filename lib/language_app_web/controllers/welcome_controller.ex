defmodule LanguageAppWeb.WelcomeController do
  @moduledoc """
  First-run study-language chooser (`/welcome`).

  New visitors must choose a language before browsing the app. The choice is
  stored in the session under `"language_code"` (and persisted to
  `user_settings.default_language` for signed-in users), then the visitor is
  sent to that language's home page. Once a choice exists, `/welcome` simply
  redirects home; changing languages later happens in Settings.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.{Languages, Settings}
  alias LanguageAppWeb.LanguageHelpers

  plug :put_noindex

  defp put_noindex(conn, _opts), do: assign(conn, :noindex, true)

  def new(conn, _params) do
    case chosen_language(conn) do
      nil -> render_new(conn, 200)
      code -> redirect(conn, to: LanguageHelpers.language_path(code, "/"))
    end
  end

  def create(conn, %{"language" => code}) do
    case Languages.normalize(code) do
      nil ->
        conn
        |> put_flash(:error, gettext("Please choose a supported language."))
        |> render_new(422)

      normalized ->
        conn
        |> put_session("language_code", normalized)
        |> persist_signed_in_language(normalized)
        |> redirect(to: LanguageHelpers.language_path(normalized, "/"))
    end
  end

  def create(conn, _params) do
    conn
    |> put_flash(:error, gettext("Please choose a supported language."))
    |> render_new(422)
  end

  defp render_new(conn, status) do
    conn
    |> put_status(status)
    |> render(:new,
      form: Phoenix.Component.to_form(%{}),
      page_title: gettext("Choose your study language"),
      page_description:
        "Choose Mandarin Chinese, Russian, Spanish, or French as your study language in BornFluent.",
      language_options: language_options()
    )
  end

  defp persist_signed_in_language(conn, code) do
    case conn.assigns[:current_user] do
      %{id: user_id} ->
        _ = Settings.update_user_settings(user_id, %{default_language: code})
        conn

      _ ->
        conn
    end
  end

  defp chosen_language(conn) do
    conn
    |> get_session("language_code")
    |> Languages.normalize()
  end

  defp language_options do
    [
      %{
        code: "zh",
        native: "中文",
        name: gettext("Chinese"),
        detail: gettext("HSK 1–9 · Pinyin, tones, tone guesser, numbers")
      },
      %{
        code: "ru",
        native: "Русский",
        name: gettext("Russian"),
        detail: gettext("CEFR A1–C2 · Stress marks, Russian audio")
      },
      %{
        code: "es",
        native: "Español",
        name: gettext("Spanish"),
        detail: gettext("CEFR A1–C2 · Listening games, Spanish audio")
      },
      %{
        code: "fr",
        native: "Français",
        name: gettext("French"),
        detail: gettext("CEFR A1–C2 · Listening games, French audio")
      }
    ]
  end
end
