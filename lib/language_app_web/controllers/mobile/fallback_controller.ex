defmodule LanguageAppWeb.Mobile.FallbackController do
  @moduledoc """
  Catch-all controller for unknown `/api/v1` routes/methods and explicit
  `OPTIONS` preflight requests, returning mobile JSON envelopes.
  """
  use LanguageAppWeb, :controller

  alias LanguageAppWeb.MobileJSON

  def options(conn, _params) do
    send_resp(conn, 204, "")
  end

  def not_found(conn, _params) do
    MobileJSON.error(conn, 404, "not_found", "Route not found.")
  end
end
