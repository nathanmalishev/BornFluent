defmodule LanguageAppWeb.UserAuth do
  @moduledoc """
  Session-based authentication plugs and LiveView `on_mount` hooks.

  Sessions are database-backed tokens stored in the signed Phoenix session
  cookie under `:user_token` (see `LanguageApp.Accounts`). Both plugs and hooks
  assign:

    * `:current_scope` - a `LanguageApp.Accounts.Scope` struct, or `nil` when
      signed out
    * `:current_user` - a `%LanguageApp.Accounts.User{}`, or `nil` when signed
      out

  ## Plugs (used in `LanguageAppWeb.Router`)

    * `fetch_current_scope_for_user/2` - loads the current user from the session
    * `require_authenticated_user/2` - redirects to `/users/log-in` when signed
      out (stores `:user_return_to` for GET requests)
    * `redirect_if_user_is_authenticated/2` - redirects signed-in users to `/`

  ## `on_mount` hooks (used by `live_session`)

    * `:mount_current_scope` - assigns scope/user without requiring login
    * `:ensure_authenticated` - redirects to `/users/log-in` when signed out
  """

  use LanguageAppWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias LanguageApp.{Accounts, Languages, Settings}
  alias LanguageApp.Accounts.Scope

  @doc """
  Logs a user in: creates a database session token, renews the session (clearing
  old session data to prevent fixation), stores the token under `:user_token`,
  and redirects to `:user_return_to` or `/`.
  """
  @spec log_in_user(Plug.Conn.t(), Accounts.User.t(), map()) :: Plug.Conn.t()
  def log_in_user(conn, %Accounts.User{} = user, _params \\ %{}) do
    user_return_to = get_session(conn, :user_return_to)
    language_code = login_language_code(conn, user)
    Accounts.record_login(user)
    {token, _token_struct} = Accounts.generate_user_session_token(user)

    conn
    |> renew_session()
    |> maybe_put_language_code(language_code)
    |> put_session(:user_token, token)
    |> put_session(:live_socket_id, "users_sessions:#{Base.url_encode64(token)}")
    |> delete_session(:user_return_to)
    |> redirect(to: user_return_to || signed_in_path())
  end

  @doc """
  Logs the current user out: deletes the database session token, disconnects
  LiveView sockets for that session, clears session data, and redirects to `/`.
  """
  @spec log_out_user(Plug.Conn.t()) :: Plug.Conn.t()
  def log_out_user(conn) do
    if token = get_session(conn, :user_token) do
      Accounts.delete_user_session_token(token)
    end

    if live_socket_id = get_session(conn, :live_socket_id) do
      LanguageAppWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    language_code = session_language_code(conn)

    conn
    |> renew_session()
    |> maybe_put_language_code(language_code)
    |> redirect(to: ~p"/")
  end

  @doc """
  Plug: fetches the current user/scope from the session token and assigns
  `:current_user` and `:current_scope`.
  """
  @spec fetch_current_scope_for_user(Plug.Conn.t(), keyword()) :: Plug.Conn.t()
  def fetch_current_scope_for_user(conn, _opts) do
    {user, _inserted_at} =
      with token when is_binary(token) <- get_session(conn, :user_token),
           {user, inserted_at} <- Accounts.get_user_by_session_token(token) do
        {user, inserted_at}
      else
        _ -> {nil, nil}
      end

    conn
    |> assign(:current_user, user)
    |> assign(:current_scope, Scope.for_user(user))
  end

  @doc "Plug: requires a signed-in user, otherwise redirects to `/users/log-in`."
  @spec require_authenticated_user(Plug.Conn.t(), keyword()) :: Plug.Conn.t()
  def require_authenticated_user(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
    else
      conn
      |> put_flash(:error, "You must log in to access this page.")
      |> maybe_store_return_to()
      |> redirect(to: ~p"/users/log-in")
      |> halt()
    end
  end

  @doc "Plug: redirects signed-in users to `/`."
  @spec redirect_if_user_is_authenticated(Plug.Conn.t(), keyword()) :: Plug.Conn.t()
  def redirect_if_user_is_authenticated(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
      |> redirect(to: signed_in_path())
      |> halt()
    else
      conn
    end
  end

  @doc """
  LiveView `on_mount` hooks.

    * `:mount_current_scope` - assigns `current_scope` and `current_user`
      without requiring authentication.
    * `:ensure_authenticated` - assigns current scope and redirects to
      `/users/log-in` when no user is signed in.
  """
  def on_mount(:mount_current_scope, _params, session, socket) do
    {:cont, mount_current_scope(socket, session)}
  end

  def on_mount(:ensure_authenticated, _params, session, socket) do
    socket = mount_current_scope(socket, session)

    if socket.assigns.current_user do
      {:cont, socket}
    else
      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, "You must log in to access this page.")
        |> Phoenix.LiveView.redirect(to: ~p"/users/log-in")

      {:halt, socket}
    end
  end

  defp mount_current_scope(socket, session) do
    user =
      with token when is_binary(token) <- session["user_token"],
           {user, _inserted_at} <- Accounts.get_user_by_session_token(token) do
        user
      else
        _ -> nil
      end

    socket
    |> Phoenix.Component.assign(:current_user, user)
    |> Phoenix.Component.assign(:current_scope, Scope.for_user(user))
  end

  defp renew_session(conn) do
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  # A user's persisted settings win on login; otherwise keep the device's
  # onboarding choice when present. If neither exists, the session has no
  # language and the first-run chooser will be shown after redirect.
  defp login_language_code(conn, user) do
    case Settings.get_persisted_user_settings(user.id) do
      %{default_language: code} -> Languages.normalize(code)
      nil -> session_language_code(conn)
    end
  end

  defp session_language_code(conn) do
    conn
    |> get_session("language_code")
    |> Languages.normalize()
  end

  defp maybe_put_language_code(conn, nil), do: conn

  defp maybe_put_language_code(conn, code) do
    put_session(conn, "language_code", code)
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :user_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn

  @doc "Where to send a user after logging in."
  @spec signed_in_path() :: String.t()
  def signed_in_path, do: ~p"/"
end
