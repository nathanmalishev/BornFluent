defmodule LanguageAppWeb.AdminBasicAuth do
  @moduledoc """
  HTTP Basic Auth gate for the admin portal.

  Credentials come from `config :language_app, :admin_basic_auth`, populated at
  runtime from the required `ADMIN_USERNAME` and `ADMIN_PASSWORD` environment
  variables. When either value is missing or blank, every admin request is
  rejected with 401 so the portal is never left unprotected.
  """

  @behaviour Plug

  import Plug.Conn

  alias Plug.BasicAuth

  @realm "Admin"

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    case Application.get_env(:language_app, :admin_basic_auth) do
      %{username: username, password: password}
      when is_binary(username) and username != "" and
             is_binary(password) and password != "" ->
        BasicAuth.basic_auth(conn, username: username, password: password, realm: @realm)

      _ ->
        conn
        |> put_resp_content_type("text/plain")
        |> BasicAuth.request_basic_auth(realm: @realm)
        |> halt()
    end
  end
end
