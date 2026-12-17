defmodule LanguageAppWeb.AdminLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Accounts, Library, Vocabulary}
  alias LanguageApp.TestWorker

  @admin_username "admin"
  @admin_password "admin-password"

  setup %{conn: conn} do
    put_admin_env(:admin_basic_auth, %{username: @admin_username, password: @admin_password})
    {:ok, conn: authorize_admin(conn)}
  end

  defp put_admin_env(key, value) do
    previous = Application.get_env(:language_app, key)
    Application.put_env(:language_app, key, value)

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:language_app, key)
      else
        Application.put_env(:language_app, key, previous)
      end
    end)
  end

  defp authorize_admin(conn, username \\ @admin_username, password \\ @admin_password) do
    conn
    |> delete_req_header("authorization")
    |> put_req_header("authorization", Plug.BasicAuth.encode_basic_auth(username, password))
  end

  defp sign_in_conn(conn, user) do
    conn
    |> authorize_admin()
    |> log_in_user(user)
  end

  describe "access control" do
    test "rejects requests without Basic Auth credentials", %{conn: _conn} do
      user = user_fixture()
      conn = build_conn() |> log_in_user(user) |> get("/admin")

      assert conn.status == 401
      assert get_resp_header(conn, "www-authenticate") == ["Basic realm=\"Admin\""]
    end

    test "rejects wrong Basic Auth credentials", %{conn: _conn} do
      user = user_fixture()

      conn =
        build_conn()
        |> log_in_user(user)
        |> authorize_admin(@admin_username, "wrong-password")
        |> get("/admin")

      assert conn.status == 401
    end

    test "denies admin access when Basic Auth is not configured", %{conn: _conn} do
      put_admin_env(:admin_basic_auth, nil)
      user = user_fixture()

      conn =
        build_conn()
        |> log_in_user(user)
        |> authorize_admin()
        |> get("/admin")

      assert conn.status == 401
    end

    test "allows access with valid Basic Auth credentials", %{conn: _conn} do
      user = user_fixture()

      conn =
        build_conn()
        |> log_in_user(user)
        |> authorize_admin()
        |> get("/admin")

      assert html_response(conn, 200) =~ "admin-dashboard-page"
    end

    test "redirects signed-out visitors to the login page", %{conn: conn} do
      conn = get(conn, "/admin")
      assert redirected_to(conn) == "/users/log-in"
      assert get_session(conn, :user_return_to) == "/admin"
    end

    test "allows any signed-in user when no ADMIN_USERNAMES allowlist is set", %{conn: conn} do
      user = user_fixture()
      conn = conn |> log_in_user(user) |> get("/admin")
      assert html_response(conn, 200) =~ "admin-dashboard-page"
    end

    test "enforces the ADMIN_USERNAMES allowlist", %{conn: conn} do
      put_admin_env(:admin_usernames, ["boss"])
      user = user_fixture(%{username: "not_boss"})
      boss = user_fixture(%{username: "boss"})

      conn = conn |> sign_in_conn(user) |> get("/admin")
      assert conn.status == 404

      conn = build_conn() |> sign_in_conn(boss) |> get("/admin")
      assert html_response(conn, 200) =~ "admin-dashboard-page"
    end

    test "honors a runtime ADMIN_PREFIX and blocks the internal /admin path", %{conn: conn} do
      user = user_fixture()
      put_admin_env(:admin_prefix, "secret-console")

      conn = conn |> sign_in_conn(user) |> get("/admin")
      assert conn.status == 404

      {:ok, view, _html} =
        build_conn()
        |> sign_in_conn(user)
        |> live("/secret-console")

      assert has_element?(view, "#admin-shell")
      assert has_element?(view, "#admin-nav-users[href='/secret-console/users']")
      assert has_element?(view, "#admin-dashboard-users-link[href='/secret-console/users']")
    end
  end

  describe "dashboard" do
    setup :register_and_log_in_user

    test "renders admin shell, navigation, and headline stats", %{conn: conn} do
      story_fixture(%{status: "published", hsk_level: 1})
      {:ok, _job} = %{"value" => 1} |> TestWorker.new() |> Oban.insert()

      {:ok, view, _html} = live(conn, "/admin")

      assert has_element?(view, "#admin-dashboard-page")
      assert has_element?(view, "#admin-shell")
      assert has_element?(view, "#admin-sidebar")
      assert has_element?(view, "#admin-mobile-nav")
      assert has_element?(view, "#admin-nav-dashboard[aria-current='page']")
      assert has_element?(view, "#admin-nav-users")
      assert has_element?(view, "#admin-nav-oban")

      assert view |> element("#admin-stat-total-users") |> render() =~ "1"
      assert view |> element("#admin-stat-stories-published") |> render() =~ "1"
      assert has_element?(view, "#admin-dashboard-job-state-available", "1")
      assert has_element?(view, "#admin-dashboard-users-link[href='/admin/users']")
      assert has_element?(view, "#admin-dashboard-oban-link[href='/admin/oban']")
    end

    test "shows embedded dev tool links when dev routes are enabled", %{conn: conn} do
      put_admin_env(:dev_routes, true)

      {:ok, view, _html} = live(conn, "/admin")

      assert has_element?(view, "#admin-nav-live_dashboard")
      assert has_element?(view, "#admin-nav-mailbox")
      assert has_element?(view, "#admin-dashboard-tool-live-dashboard")
      assert has_element?(view, "#admin-dashboard-tool-mailbox")
    end

    test "omits embedded dev tool links when dev routes are disabled", %{conn: conn} do
      put_admin_env(:dev_routes, false)

      {:ok, view, _html} = live(conn, "/admin")

      refute has_element?(view, "#admin-nav-live_dashboard")
      refute has_element?(view, "#admin-nav-mailbox")
    end
  end

  describe "users directory and detail" do
    setup :register_and_log_in_user

    test "lists users and links to the user detail page", %{conn: conn} do
      learner = user_fixture(%{username: "learner_two"})
      Accounts.record_login(learner)

      {:ok, view, _html} = live(conn, "/admin/users")

      assert has_element?(view, "#admin-users-page")
      assert has_element?(view, "#admin-users-table")
      assert has_element?(view, "#user-row-#{learner.id}")

      assert has_element?(
               view,
               "#admin-user-link-#{learner.id}[href='/admin/users/#{learner.id}']"
             )

      assert view |> element("#admin-user-link-#{learner.id}") |> render() =~ "learner_two"
      assert view |> element("#admin-users-count") |> render() =~ "2"
    end

    test "shows account, reading, vocabulary, and settings details", %{conn: conn} do
      learner = user_fixture(%{username: "learner_detail"})
      Accounts.record_login(learner)

      story = story_fixture(%{status: "published", hsk_level: 2, title_en: "Detail Story"})
      entry = dictionary_entry_fixture(%{simplified: "朋友", pinyin: "péng you"})

      {:ok, progress} =
        Library.update_user_story_progress(learner.id, story.id, %{
          percent_complete: 60.0,
          last_read_at: DateTime.utc_now()
        })

      {:ok, word} = Vocabulary.mark_word(learner.id, entry.id, "needs_practice")

      {:ok, view, _html} = live(conn, "/admin/users/#{learner.id}")

      assert has_element?(view, "#admin-user-page")
      assert has_element?(view, "#admin-back-to-users[href='/admin/users']")
      assert view |> element("#admin-user-username") |> render() =~ "learner_detail"
      assert view |> element("#admin-user-created-at") |> render() =~ "2026"
      assert view |> element("#admin-user-last-login") |> render() =~ "2026"
      assert view |> element("#admin-user-stories-started") |> render() =~ "1"
      assert view |> element("#admin-user-stories-in-progress") |> render() =~ "1"
      assert view |> element("#admin-user-words-saved") |> render() =~ "1"
      assert view |> element("#admin-user-words-needs-practice") |> render() =~ "1"
      assert has_element?(view, "#story-progress-#{progress.id}")
      assert has_element?(view, "#word-progress-#{word.id}")
      assert view |> element("#admin-user-settings") |> render() =~ "dark"
    end

    test "redirects back to the user list for an unknown user", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/admin/users"}}} = live(conn, "/admin/users/999999")
    end
  end

  describe "oban jobs" do
    setup :register_and_log_in_user

    test "lists jobs and allows cancelling and retrying", %{conn: conn} do
      assert {:ok, job} = %{"value" => 3} |> TestWorker.new() |> Oban.insert()

      {:ok, view, _html} = live(conn, "/admin/oban")

      assert has_element?(view, "#admin-oban-page")
      assert has_element?(view, "#oban-job-#{job.id}")
      assert has_element?(view, "#oban-job-state-#{job.id}", "available")
      assert has_element?(view, "#oban-cancel-job-#{job.id}")
      refute has_element?(view, "#oban-retry-job-#{job.id}")
      assert has_element?(view, "#admin-oban-count-available", "1")

      view |> element("#oban-cancel-job-#{job.id}") |> render_click()

      assert has_element?(view, "#flash-info")
      assert has_element?(view, "#oban-job-state-#{job.id}", "cancelled")
      assert has_element?(view, "#oban-retry-job-#{job.id}")

      view |> element("#oban-retry-job-#{job.id}") |> render_click()

      assert has_element?(view, "#oban-job-state-#{job.id}", "available")
    end

    test "filters jobs by state and queue", %{conn: conn} do
      assert {:ok, default_job} = %{"value" => 1} |> TestWorker.new() |> Oban.insert()

      assert {:ok, content_job} =
               %{"value" => 2}
               |> TestWorker.new(queue: :content)
               |> Oban.insert()

      {:ok, view, _html} = live(conn, "/admin/oban")

      assert has_element?(view, "#oban-job-#{default_job.id}")
      assert has_element?(view, "#oban-job-#{content_job.id}")

      view
      |> element("#oban-filter-form")
      |> render_change(%{"state" => "available", "queue" => "content"})

      assert has_element?(view, "#oban-job-#{content_job.id}")
      refute has_element?(view, "#oban-job-#{default_job.id}")
    end
  end

  describe "embedded dev tools" do
    setup :register_and_log_in_user

    test "renders LiveDashboard inside an iframe with admin navigation", %{conn: conn} do
      put_admin_env(:dev_routes, true)

      {:ok, view, _html} = live(conn, "/admin/tools/live-dashboard")

      assert has_element?(view, "#admin-tool-page")
      assert has_element?(view, "#admin-sidebar")
      assert has_element?(view, "#admin-nav-live_dashboard[aria-current='page']")
      assert has_element?(view, "#admin-dev-tool-frame[src='/dev/dashboard']")
      assert has_element?(view, "#admin-tool-open-new[href='/dev/dashboard']")
    end

    test "renders the Swoosh mailbox inside an iframe", %{conn: conn} do
      put_admin_env(:dev_routes, true)

      {:ok, view, _html} = live(conn, "/admin/tools/mailbox")

      assert has_element?(view, "#admin-nav-mailbox[aria-current='page']")
      assert has_element?(view, "#admin-dev-tool-frame[src='/dev/mailbox']")
    end

    test "redirects to the dashboard when a dev tool is unavailable", %{conn: conn} do
      put_admin_env(:dev_routes, false)

      assert {:error, {:redirect, %{to: "/admin"}}} = live(conn, "/admin/tools/live-dashboard")
    end
  end
end
