defmodule LanguageAppWeb.LegalController do
  @moduledoc """
  Public legal and support pages: `/privacy`, `/terms`, `/attribution`,
  `/support`, and `/data-deletion`.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Terms

  def privacy(conn, _params) do
    render(conn, :privacy,
      page_title: "Privacy Policy",
      page_description:
        "How BornFluent, a Chinese, Russian, Spanish, and French graded-reading app, handles account data, cookies, local storage, and AI-generated content.",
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
        "Terms for using BornFluent, a Chinese, Russian, Spanish, and French graded-reading app with AI-generated content.",
      effective_date: effective_date(),
      terms_version: Terms.current_version(),
      canonical_url: url(~p"/terms")
    )
  end

  def support(conn, _params) do
    render(conn, :support,
      page_title: "Support",
      page_description:
        "BornFluent support: contact email, reporting community content, blocking authors, and account deletion help.",
      effective_date: effective_date(),
      canonical_url: url(~p"/support")
    )
  end

  def data_deletion(conn, _params) do
    render(conn, :data_deletion,
      page_title: "Delete Your Account and Data",
      page_description:
        "How to delete your BornFluent account and data in the app or by email, what is removed, and backup retention.",
      effective_date: effective_date(),
      canonical_url: url(~p"/data-deletion")
    )
  end

  defp effective_date do
    Calendar.strftime(Date.utc_today(), "%B %-d, %Y")
  end
end
