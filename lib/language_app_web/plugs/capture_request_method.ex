defmodule LanguageAppWeb.Plugs.CaptureRequestMethod do
  @moduledoc """
  Preserves the original HTTP request method in
  `conn.private[:original_request_method]` before `Plug.MethodOverride` and
  `Plug.Head` rewrite it. Needed by upstream media handlers that must treat
  HEAD differently from GET (for example, method-specific presigned URLs).
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    put_private(conn, :original_request_method, conn.method)
  end
end
