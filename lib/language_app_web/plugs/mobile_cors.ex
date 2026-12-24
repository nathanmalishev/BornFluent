defmodule LanguageAppWeb.Plugs.MobileCORS do
  @moduledoc """
  Hand-written CORS plug for the `/api/v1` mobile API.

  Auth is Bearer-token based (no cookies), so `*` is safe. Headers are added to
  every response (success, errors, media) via `register_before_send`, and
  `OPTIONS` preflight requests return `204` with `Access-Control-Max-Age`.
  """
  import Plug.Conn

  @cors_headers [
    {"access-control-allow-origin", "*"},
    {"access-control-allow-methods", "GET, POST, PUT, DELETE, HEAD, OPTIONS"},
    {"access-control-allow-headers", "Authorization, Content-Type"},
    {"access-control-expose-headers", "Content-Range, ETag, Retry-After, Accept-Ranges"},
    {"access-control-max-age", "86400"}
  ]

  def init(opts), do: opts

  def call(conn, _opts) do
    conn = register_before_send(conn, &put_cors_headers/1)

    if conn.method == "OPTIONS" do
      conn
      |> put_cors_headers()
      |> send_resp(204, "")
      |> halt()
    else
      conn
    end
  end

  @doc "Adds all mobile CORS response headers to a connection."
  def put_cors_headers(conn) do
    Enum.reduce(@cors_headers, conn, fn {name, value}, conn ->
      put_resp_header(conn, name, value)
    end)
  end
end
