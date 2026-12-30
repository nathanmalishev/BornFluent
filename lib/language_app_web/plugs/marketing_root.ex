defmodule LanguageAppWeb.Plugs.MarketingRoot do
  @moduledoc """
  Serves the public marketing landing page at `/` for first-time visitors.

  Returning visitors who already have a study language in their session keep
  going straight to the app library at `/`. Cookieless crawlers, agents, and
  first-time visitors get the indexable marketing page, which links to the web
  portal (`/welcome`) and the mobile downloads.

  This runs at the endpoint level (after `Plug.Session`, before the router) so
  the LiveView route `live "/"` stays untouched for app users.
  """
  import Plug.Conn

  alias LanguageApp.Languages

  def init(opts), do: opts

  def call(conn, _opts) do
    if candidate_request?(conn) do
      conn = fetch_session(conn)

      if marketing_request?(conn) do
        conn
        |> Map.put(:path_info, ["marketing"])
        |> LanguageAppWeb.Router.call(LanguageAppWeb.Router.init([]))
        |> halt()
      else
        conn
      end
    else
      conn
    end
  end

  defp candidate_request?(conn) do
    conn.method in ["GET", "HEAD"] and conn.request_path == "/"
  end

  defp marketing_request?(conn) do
    is_nil(Languages.normalize(get_session(conn, "language_code"))) and
      is_nil(get_session(conn, "user_token"))
  end
end
