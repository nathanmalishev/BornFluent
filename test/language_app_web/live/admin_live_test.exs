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

    test "allows any signed-in user when no ADMIN_USERNAMES allowlist is set locally", %{
      conn: conn
    } do
      user = user_fixture()
      conn = conn |> log_in_user(user) |> get("/admin")
      assert html_response(conn, 200) =~ "admin-dashboard-page"
    end

    test "denies access when the allowlist is empty and unlisted admins are disabled", %{
      conn: conn
    } do
      put_admin_env(:admin_allow_unlisted, false)
      put_admin_env(:admin_usernames, [])

      user = user_fixture()
      conn = conn |> sign_in_conn(user) |> get("/admin")
      assert conn.status == 404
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

    test "paginates the users directory", %{conn: conn, user: signed_in_user} do
      created = for i <- 1..10, do: user_fixture(%{username: "paged_user_#{i}"})
      newest = List.last(created)

      {:ok, view, _html} = live(conn, "/admin/users")

      assert has_element?(view, "#admin-users-pagination")
      assert view |> element("#admin-users-pagination-summary") |> render() =~ "Page 1 of 2"
      assert view |> element("#admin-users-pagination-summary") |> render() =~ "11 total"
      assert view |> element("#admin-users-count") |> render() =~ "11"
      assert has_element?(view, "#user-row-#{newest.id}")
      refute has_element?(view, "#user-row-#{signed_in_user.id}")
      assert has_element?(view, "#admin-users-pagination-next[href='/admin/users?page=2']")
      refute has_element?(view, "#admin-users-pagination-prev")
      assert has_element?(view, "#admin-users-pagination-prev-disabled")

      render_patch(view, "/admin/users?page=2")

      assert view |> element("#admin-users-pagination-summary") |> render() =~ "Page 2 of 2"
      assert has_element?(view, "#user-row-#{signed_in_user.id}")
      refute has_element?(view, "#user-row-#{newest.id}")
      assert has_element?(view, "#admin-users-pagination-prev[href='/admin/users']")
      refute has_element?(view, "#admin-users-pagination-next")
      assert has_element?(view, "#admin-users-pagination-next-disabled")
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
      assert view |> element("#admin-user-credits") |> render() =~ "150"
    end

    test "sets an individual user's credit balance from the user detail page", %{
      conn: conn
    } do
      learner = user_fixture(%{username: "credit_learner"})

      {:ok, view, _html} = live(conn, "/admin/users/#{learner.id}")

      assert has_element?(view, "#admin-user-credits-form")
      assert has_element?(view, "#admin-user-credits-input")
      assert view |> element("#admin-user-credits") |> render() =~ "150"

      view
      |> form("#admin-user-credits-form", user: %{"credits" => "42"})
      |> render_submit()

      assert has_element?(view, "#flash-info")
      assert view |> element("#admin-user-credits") |> render() =~ "42"
      assert Accounts.get_user(learner.id).credits == 42

      view
      |> form("#admin-user-credits-form", user: %{"credits" => "7"})
      |> render_submit()

      assert view |> element("#admin-user-credits") |> render() =~ "7"
      assert Accounts.get_user(learner.id).credits == 7

      # Negative balances are rejected.
      view
      |> form("#admin-user-credits-form", user: %{"credits" => "-3"})
      |> render_submit()

      assert has_element?(view, "#flash-error")
      assert Accounts.get_user(learner.id).credits == 7

      # Blank input is rejected instead of falling back to the schema default.
      view
      |> form("#admin-user-credits-form", user: %{"credits" => ""})
      |> render_submit()

      assert has_element?(view, "#flash-error")
      assert Accounts.get_user(learner.id).credits == 7
    end

    test "persists the explicit balance even when it matches the stale page value", %{
      conn: conn
    } do
      learner = user_fixture(%{username: "stale_credit_learner"})

      {:ok, view, _html} = live(conn, "/admin/users/#{learner.id}")
      assert view |> element("#admin-user-credits") |> render() =~ "150"

      # Balance changes behind the mounted LiveView (e.g. the learner spends a credit).
      {:ok, _} = Accounts.update_credits(learner, 149)
      assert Accounts.get_user(learner.id).credits == 149

      # Saving the originally displayed 150 must write 150 back to the database.
      view
      |> form("#admin-user-credits-form", user: %{"credits" => "150"})
      |> render_submit()

      assert has_element?(view, "#flash-info")
      assert Accounts.get_user(learner.id).credits == 150
    end

    test "paginates reading progress and vocabulary tables", %{conn: conn, user: user} do
      progresses =
        for _ <- 1..11 do
          story = story_fixture(%{status: "published", hsk_level: 1})

          {:ok, progress} =
            Library.update_user_story_progress(user.id, story.id, %{percent_complete: 50.0})

          progress
        end

      words =
        for _ <- 1..11 do
          entry = dictionary_entry_fixture()
          {:ok, word} = Vocabulary.mark_word(user.id, entry.id, "learning")
          word
        end

      {:ok, view, _html} = live(conn, "/admin/users/#{user.id}")

      assert view |> element("#admin-user-stories-started") |> render() =~ "11"
      assert view |> element("#admin-user-words-saved") |> render() =~ "11"

      assert view |> element("#admin-user-story-progress-pagination-summary") |> render() =~
               "Page 1 of 2"

      assert view |> element("#admin-user-words-pagination-summary") |> render() =~
               "Page 1 of 2"

      assert has_element?(view, "#story-progress-#{List.last(progresses).id}")
      refute has_element?(view, "#story-progress-#{List.first(progresses).id}")
      assert has_element?(view, "#word-progress-#{List.last(words).id}")
      refute has_element?(view, "#word-progress-#{List.first(words).id}")

      assert has_element?(
               view,
               "#admin-user-story-progress-pagination-next[href='/admin/users/#{user.id}?story_page=2']"
             )

      assert has_element?(
               view,
               "#admin-user-words-pagination-next[href='/admin/users/#{user.id}?word_page=2']"
             )

      render_patch(view, "/admin/users/#{user.id}?story_page=2")

      assert view |> element("#admin-user-story-progress-pagination-summary") |> render() =~
               "Page 2 of 2"

      assert has_element?(view, "#story-progress-#{List.first(progresses).id}")
      refute has_element?(view, "#story-progress-#{List.last(progresses).id}")

      assert has_element?(
               view,
               "#admin-user-words-pagination-next[href='/admin/users/#{user.id}?story_page=2&word_page=2']"
             )

      render_patch(view, "/admin/users/#{user.id}?story_page=2&word_page=2")

      assert view |> element("#admin-user-words-pagination-summary") |> render() =~
               "Page 2 of 2"

      assert has_element?(view, "#word-progress-#{List.first(words).id}")
      refute has_element?(view, "#word-progress-#{List.last(words).id}")
    end

    test "redirects back to the user list for an unknown user", %{conn: conn} do
      assert {:error, {:redirect, %{to: "/admin/users"}}} = live(conn, "/admin/users/999999")
    end
  end

  describe "oban web dashboard" do
    setup do
      start_supervised!(LanguageApp.TestSupport.FakeObanSonar)
      :ok
    end

    setup :register_and_log_in_user

    test "embeds the official Oban Web dashboard inside the admin shell", %{conn: conn} do
      assert {:ok, _job} = %{"value" => 3} |> TestWorker.new() |> Oban.insert()

      {:ok, view, _html} = live(conn, "/admin/oban")

      assert has_element?(view, "#admin-oban-page")
      assert has_element?(view, "#admin-sidebar")
      assert has_element?(view, "#admin-nav-oban[aria-current='page']")
      assert has_element?(view, "#admin-oban-frame[src='/oban-web']")
      assert has_element?(view, "#admin-oban-open-new[href='/oban-web']")

      oban_conn = build_conn() |> sign_in_conn(user_fixture())
      {:ok, oban_view, _html} = live(oban_conn, "/oban-web")

      assert has_element?(oban_view, "#jobs-page")
      assert has_element?(oban_view, "#jobs-table")
      assert has_element?(oban_view, "#new-job-button")
    end

    test "protects the embedded Oban Web dashboard with admin access rules", %{conn: _conn} do
      user = user_fixture()

      no_basic_auth = build_conn() |> log_in_user(user) |> get("/oban-web")
      assert no_basic_auth.status == 401

      wrong_basic_auth =
        build_conn()
        |> authorize_admin(@admin_username, "wrong-password")
        |> log_in_user(user)
        |> get("/oban-web")

      assert wrong_basic_auth.status == 401

      signed_out = build_conn() |> authorize_admin() |> get("/oban-web")
      assert redirected_to(signed_out) == "/users/log-in"

      put_admin_env(:admin_usernames, ["boss"])
      not_boss = user_fixture(%{username: "not_boss"})
      boss = user_fixture(%{username: "boss"})

      not_boss_conn = build_conn() |> sign_in_conn(not_boss) |> get("/oban-web")
      assert not_boss_conn.status == 404

      boss_conn = build_conn() |> sign_in_conn(boss) |> get("/oban-web")
      assert boss_conn.status == 200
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
