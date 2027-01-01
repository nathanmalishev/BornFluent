defmodule LanguageAppWeb.LegalController do
  @moduledoc """
  Public legal pages: `/privacy` (privacy policy + AI disclosure) and `/terms`.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Terms

  def privacy(conn, _params) do
    render(conn, :privacy,
      page_title: "Privacy Policy",
      page_description:
        "How BornFluent handles account data, cookies, local storage, and AI-generated content.",
      effective_date: effective_date(),
      canonical_url: url(~p"/privacy")
    )
  end

  def attribution(conn, _params) do
    render(conn, :attribution,
      page_title: "Content Attribution",
      page_description:
        "Third-party data, audio generation tooling, and asset licenses used by BornFluent.",
      effective_date: effective_date(),
      canonical_url: url(~p"/attribution")
    )
  end

  def terms(conn, _params) do
    render(conn, :terms,
      page_title: "Terms of Use",
      page_description:
        "Terms for using BornFluent, a Chinese, Russian, and Spanish graded-reading app with AI-generated content.",
      effective_date: effective_date(),
      terms_version: Terms.current_version(),
      canonical_url: url(~p"/terms")
    )
  end

  defp effective_date do
    Calendar.strftime(Date.utc_today(), "%B %-d, %Y")
  end
end
