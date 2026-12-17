defmodule LanguageAppWeb.AdminObanResolver do
  @moduledoc """
  `Oban.Web.Resolver` implementation for the admin portal's embedded Oban Web
  dashboard.

  Only signed-in users allowed by `LanguageAppWeb.AdminAuth.admin?/1` get full
  access to the dashboard; everyone else is forbidden.
  """

  @behaviour Oban.Web.Resolver

  alias LanguageAppWeb.AdminAuth

  @impl Oban.Web.Resolver
  def resolve_user(conn), do: conn.assigns[:current_user]

  @impl Oban.Web.Resolver
  def resolve_access(user) do
    if AdminAuth.admin?(user), do: :all, else: {:forbidden, "/"}
  end
end
