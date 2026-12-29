defmodule LanguageAppWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. The SQLite3 adapter
  does not support asynchronous tests with the SQL sandbox, so
  keep database tests synchronous (`async: false`, the default).

  ## Auth helpers

  `register_and_log_in_user/1` can be used in a `setup`:

      setup :register_and_log_in_user

  `log_in_user/2` stores a freshly generated session token in the test
  connection's session so LiveView and controller tests run as that user.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      # The default endpoint for testing
      @endpoint LanguageAppWeb.Endpoint

      use LanguageAppWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
      import LanguageAppWeb.ConnCase
      import LanguageApp.Fixtures

      use Oban.Testing, repo: LanguageApp.Repo, engine: Oban.Engines.Lite
    end
  end

  setup tags do
    LanguageApp.DataCase.setup_sandbox(tags)
    # Auth rate limiting uses a shared ETS table; reset it between tests so
    # unrelated auth tests do not trip limits from earlier cases.
    LanguageApp.RateLimiter.reset()
    LanguageApp.RateLimiter.reset_clock()
    LanguageApp.MobileAPI.ContentIds.reset()
    LanguageApp.MobileAPI.CatalogCache.reset()
    LanguageApp.MobileAPI.MediaManifest.reset()

    original_public_base_url = System.get_env("MOBILE_PUBLIC_BASE_URL")
    System.delete_env("MOBILE_PUBLIC_BASE_URL")

    on_exit(fn ->
      LanguageApp.RateLimiter.reset()
      LanguageApp.RateLimiter.reset_clock()
      LanguageApp.MobileAPI.ContentIds.reset()
      LanguageApp.MobileAPI.CatalogCache.reset()
      LanguageApp.MobileAPI.MediaManifest.reset()
      restore_public_base_url(original_public_base_url)
    end)

    # Most tests exercise the app after onboarding; start with Chinese chosen.
    # Tests for the first-run chooser should build a fresh conn without a
    # language session (see `build_conn_without_language/0`).
    {:ok,
     conn:
       build_conn_without_language()
       |> Phoenix.ConnTest.init_test_session(%{"language_code" => "zh"})}
  end

  @doc """
  Builds a fresh test connection with no study language chosen yet (first-run
  visitor). Mirrors a browser with no session cookie.
  """
  def build_conn_without_language do
    Phoenix.ConnTest.build_conn()
  end

  defp restore_public_base_url(nil), do: System.delete_env("MOBILE_PUBLIC_BASE_URL")

  defp restore_public_base_url(value),
    do: System.put_env("MOBILE_PUBLIC_BASE_URL", value)

  @doc """
  Logs the given user into the conn by placing a real database session token in
  the session. Returns the updated conn.
  """
  def log_in_user(conn, user) do
    {token, _token_struct} = LanguageApp.Accounts.generate_user_session_token(user)

    language_code =
      case LanguageApp.Settings.get_persisted_user_settings(user.id) do
        %{default_language: code} -> code
        nil -> "zh"
      end

    conn
    |> Phoenix.ConnTest.init_test_session(%{"language_code" => language_code})
    |> Plug.Conn.put_session(:user_token, token)
  end

  @doc """
  Creates a user fixture and logs them into the test connection.

  Returns a map with `:conn`, `:user`, and `:scope` keys (merged into the test
  context).
  """
  def register_and_log_in_user(%{conn: conn} = _context) do
    user = LanguageApp.Fixtures.user_fixture()

    %{
      conn: log_in_user(conn, user),
      user: user,
      scope: LanguageApp.Accounts.Scope.for_user(user)
    }
  end

  def register_and_log_in_user(context) when is_map(context) do
    register_and_log_in_user(Map.put_new(context, :conn, build_conn_without_language()))
  end

  @doc """
  Puts an `Authorization: Bearer <token>` header on the conn.
  """
  def put_bearer(conn, token) do
    Plug.Conn.put_req_header(conn, "authorization", "Bearer #{token}")
  end

  @doc """
  Generates (and persists) a fresh mobile API bearer token for `user`.

  Returns the raw token string.
  """
  def mobile_token_for(user) do
    {token, _token_struct} = LanguageApp.Accounts.generate_mobile_token(user)
    token
  end

  @doc """
  Builds a conn with a JSON body and the mobile content-type header, then
  dispatches `method` to `path`. Useful for testing raw JSON/array bodies.
  """
  def json_request(conn, method, path, body) when is_binary(path) do
    conn =
      conn
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Phoenix.ConnTest.dispatch(
        LanguageAppWeb.Endpoint,
        method,
        path,
        if(is_binary(body), do: body, else: Jason.encode!(body))
      )

    conn
  end
end
