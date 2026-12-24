defmodule LanguageAppWeb.Plugs.RequireMobileUser do
  @moduledoc """
  Requires a valid mobile Bearer token (run after
  `LanguageAppWeb.Plugs.FetchMobileUser`). Returns a 401 mobile error envelope
  when no user was authenticated.
  """
  alias LanguageAppWeb.MobileJSON

  def init(opts), do: opts

  def call(conn, _opts) do
    case conn.assigns[:current_user] do
      %{} -> conn
      _ -> MobileJSON.unauthorized(conn, "unauthorized", "Please sign in to continue.")
    end
  end
end
