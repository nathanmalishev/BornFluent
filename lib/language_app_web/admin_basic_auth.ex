defmodule LanguageAppWeb.AdminBasicAuth do
  @moduledoc """
  HTTP Basic Auth gate for the admin portal.

  Credentials come from `config :language_app, :admin_basic_auth`, populated at
  runtime from the required `ADMIN_USERNAME` and `ADMIN_PASSWORD` environment
  variables. When either value is missing or blank, every admin request is
  rejected with 401 so the portal is never left unprotected.

  Admin access is intentionally independent of the app's learner login/session
  system. A signed marker derived from the configured Basic Auth credentials is
  stored in the session only after HTTP Basic Auth succeeds so the connected
  LiveView mount can verify the same gate without redirecting to user login.
  """

  @behaviour Plug

  import Plug.Conn

  alias Plug.BasicAuth

  @realm "Admin"
  @session_key "admin_basic_auth_session"

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    case Application.get_env(:language_app, :admin_basic_auth) do
      %{username: username, password: password}
      when is_binary(username) and username != "" and
             is_binary(password) and password != "" ->
        conn =
          BasicAuth.basic_auth(conn,
            username: username,
            password: password,
            realm: @realm
          )

        if conn.halted do
          conn
        else
          conn
          |> put_session(@session_key, session_token())
          |> assign(:admin_authenticated, true)
        end

      _ ->
        conn
        |> put_resp_content_type("text/plain")
        |> BasicAuth.request_basic_auth(realm: @realm)
        |> halt()
    end
  end

  @doc "Returns a signed session marker for the configured Basic Auth credentials."
  @spec session_token() :: String.t() | nil
  def session_token do
    case Application.get_env(:language_app, :admin_basic_auth) do
      %{username: username, password: password}
      when is_binary(username) and username != "" and
             is_binary(password) and password != "" ->
        :crypto.hash(:sha256, "bornfluent-admin:" <> username <> "\0" <> password)
        |> Base.url_encode64(padding: false)

      _ ->
        nil
    end
  end

  @doc "Returns true when the session was authorized by the current admin Basic Auth credentials."
  @spec authenticated_session?(map()) :: boolean()
  def authenticated_session?(session) when is_map(session) do
    token = session_token()
    stored = session[@session_key]

    is_binary(token) and is_binary(stored) and byte_size(token) == byte_size(stored) and
      Plug.Crypto.secure_compare(token, stored)
  end

  def authenticated_session?(_session), do: false
end
