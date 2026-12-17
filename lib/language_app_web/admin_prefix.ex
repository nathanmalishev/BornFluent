defmodule LanguageAppWeb.AdminPrefix do
  @moduledoc """
  Router-level plug that rejects requests whose first path segment does not
  match the configured `ADMIN_PREFIX`.

  Admin routes are declared with a dynamic `/:admin_prefix` segment so
  LiveView's route resolution (which matches on the browser URL during the
  websocket connect) works for any runtime-configured prefix. This plug turns
  mismatched dynamic matches into 404s before authentication runs.
  """

  import Plug.Conn

  alias LanguageAppWeb.AdminRoutes

  def init(opts), do: opts

  def call(conn, _opts) do
    case conn.path_info do
      [prefix | _] ->
        if prefix == AdminRoutes.prefix() do
          conn
        else
          not_found(conn)
        end

      _ ->
        not_found(conn)
    end
  end

  defp not_found(conn) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(:not_found, "Not Found")
    |> halt()
  end
end
