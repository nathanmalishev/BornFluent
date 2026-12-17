defmodule LanguageAppWeb.UserAuthTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Accounts
  alias LanguageApp.Accounts.Scope
  alias LanguageAppWeb.UserAuth

  setup %{conn: conn} do
    conn =
      conn
      |> Map.replace!(:secret_key_base, LanguageAppWeb.Endpoint.config(:secret_key_base))
      |> init_test_session(%{})
      |> Phoenix.Controller.fetch_flash([])

    %{conn: conn, user: user_fixture()}
  end

  describe "log_in_user/3" do
    test "creates a session token, stores it in the session, and redirects to /", %{
      conn: conn,
      user: user
    } do
      conn = UserAuth.log_in_user(conn, user)

      token = get_session(conn, :user_token)
      assert is_binary(token)
      assert {resolved, %DateTime{}} = Accounts.get_user_by_session_token(token)
      assert resolved.id == user.id

      assert get_session(conn, :live_socket_id) ==
               "users_sessions:#{Base.url_encode64(token)}"

      assert redirected_to(conn) == "/"
    end

    test "clears all previously stored session data", %{conn: conn, user: user} do
      conn =
        conn
        |> put_session(:to_be_removed, "value")
        |> UserAuth.log_in_user(user)

      refute get_session(conn, :to_be_removed)
      assert get_session(conn, :user_token)
    end

    test "redirects to the stored return-to path and clears it", %{conn: conn, user: user} do
      conn =
        conn
        |> put_session(:user_return_to, "/settings")
        |> UserAuth.log_in_user(user)

      assert redirected_to(conn) == "/settings"
      refute get_session(conn, :user_return_to)
    end
  end

  describe "log_out_user/1" do
    test "deletes the database token, clears the session, and redirects to /", %{
      conn: conn,
      user: user
    } do
      {token, _} = Accounts.generate_user_session_token(user)

      conn =
        conn
        |> put_session(:user_token, token)
        |> put_session(:other_key, "value")
        |> put_session(:live_socket_id, "users_sessions:#{Base.url_encode64(token)}")
        |> UserAuth.log_out_user()

      assert redirected_to(conn) == "/"
      refute get_session(conn, :user_token)
      refute get_session(conn, :other_key)
      refute get_session(conn, :live_socket_id)
      assert Accounts.get_user_by_session_token(token) == nil
    end
  end

  describe "fetch_current_scope_for_user/2" do
    test "assigns current_user and current_scope for a valid session", %{conn: conn, user: user} do
      conn =
        conn
        |> UserAuth.log_in_user(user)
        |> UserAuth.fetch_current_scope_for_user([])

      refute conn.halted
      assert conn.assigns.current_user.id == user.id
      assert %Scope{user: scoped_user} = conn.assigns.current_scope
      assert scoped_user.id == user.id
    end

    test "assigns nil without a session token", %{conn: conn} do
      conn = UserAuth.fetch_current_scope_for_user(conn, [])

      refute conn.halted
      assert conn.assigns.current_user == nil
      assert conn.assigns.current_scope == nil
    end

    test "assigns nil for an invalid token", %{conn: conn} do
      conn =
        conn
        |> put_session(:user_token, "not-a-valid-token")
        |> UserAuth.fetch_current_scope_for_user([])

      assert conn.assigns.current_user == nil
      assert conn.assigns.current_scope == nil
    end
  end

  describe "require_authenticated_user/2" do
    test "redirects to login and stores return_to when signed out", %{conn: conn} do
      conn =
        conn
        |> Map.merge(%{request_path: "/vocab", path_info: ["vocab"], method: "GET"})
        |> UserAuth.require_authenticated_user([])

      assert conn.halted
      assert redirected_to(conn) == "/users/log-in"
      assert get_session(conn, :user_return_to) == "/vocab"

      assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
               "You must log in to access this page."
    end

    test "does not store return_to for non-GET requests", %{conn: conn} do
      conn =
        conn
        |> Map.merge(%{request_path: "/vocab", path_info: ["vocab"], method: "POST"})
        |> UserAuth.require_authenticated_user([])

      assert conn.halted
      assert redirected_to(conn) == "/users/log-in"
      refute get_session(conn, :user_return_to)
    end

    test "passes through when signed in", %{conn: conn, user: user} do
      conn =
        conn
        |> assign(:current_user, user)
        |> UserAuth.require_authenticated_user([])

      refute conn.halted
    end
  end

  describe "redirect_if_user_is_authenticated/2" do
    test "redirects signed-in users to /", %{conn: conn, user: user} do
      conn =
        conn
        |> assign(:current_user, user)
        |> UserAuth.redirect_if_user_is_authenticated([])

      assert conn.halted
      assert redirected_to(conn) == "/"
    end

    test "lets signed-out users through", %{conn: conn} do
      conn = UserAuth.redirect_if_user_is_authenticated(conn, [])
      refute conn.halted
    end
  end

  describe "on_mount hooks" do
    test "mount_current_scope assigns nil without a session", %{conn: _conn} do
      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, flash: %{}}}

      assert {:cont, socket} =
               UserAuth.on_mount(:mount_current_scope, %{}, %{}, socket)

      assert socket.assigns.current_user == nil
      assert socket.assigns.current_scope == nil
    end

    test "mount_current_scope assigns the user from a session token", %{user: user} do
      {token, _} = Accounts.generate_user_session_token(user)
      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, flash: %{}}}

      assert {:cont, socket} =
               UserAuth.on_mount(:mount_current_scope, %{}, %{"user_token" => token}, socket)

      assert socket.assigns.current_user.id == user.id
      assert %Scope{user: scoped} = socket.assigns.current_scope
      assert scoped.id == user.id
    end

    test "ensure_authenticated halts and redirects when signed out", %{conn: _conn} do
      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, flash: %{}}}

      assert {:halt, socket} =
               UserAuth.on_mount(:ensure_authenticated, %{}, %{}, socket)

      assert {:redirect, %{to: "/users/log-in"}} = socket.redirected
      assert socket.assigns.flash["error"] == "You must log in to access this page."
    end

    test "ensure_authenticated continues when signed in", %{user: user} do
      {token, _} = Accounts.generate_user_session_token(user)
      socket = %Phoenix.LiveView.Socket{assigns: %{__changed__: %{}, flash: %{}}}

      assert {:cont, socket} =
               UserAuth.on_mount(:ensure_authenticated, %{}, %{"user_token" => token}, socket)

      assert socket.assigns.current_user.id == user.id
    end
  end
end
