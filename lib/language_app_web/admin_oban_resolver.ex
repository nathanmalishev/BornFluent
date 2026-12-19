defmodule LanguageAppWeb.AdminObanResolver do
  @moduledoc """
  `Oban.Web.Resolver` implementation for the admin portal's embedded Oban Web
  dashboard.

  The `/oban-web` route is protected by the same admin HTTP Basic Auth gate as
  the rest of the portal, so authenticated requests get full dashboard access
  without requiring a learner account login.
  """

  @behaviour Oban.Web.Resolver

  @impl Oban.Web.Resolver
  def resolve_user(conn), do: conn.assigns[:current_user]

  @impl Oban.Web.Resolver
  def resolve_access(_user), do: :all
end
