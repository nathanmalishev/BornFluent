# T6 evidence — Router, endpoint/config, seed parity, tests/verification, contract suite

Read-only research for wiring `/api/v1` into the Phoenix app without changing web behavior.
Spec: `docs/MOBILE_API.md` §2.1, §3.0, §5, §6.3, §6.4, §7, §9.

---

## 1. Router (`lib/language_app_web/router.ex`)

### Current pipelines (lines 7–52)
```elixir
pipeline :browser do
  plug :accepts, ["html"]
  plug :fetch_session
  plug :fetch_live_flash
  plug :put_root_layout, html: {LanguageAppWeb.Layouts, :root}
  plug :protect_from_forgery
  plug :put_secure_browser_headers, %{
    "permissions-policy" => "camera=(), microphone=(self), geolocation=()"
  }
  plug :fetch_current_scope_for_user
end

pipeline :api do
  plug :accepts, ["json"]
end

pipeline :practice_api do
  plug :accepts, ["json", "html"]
  plug :fetch_session
  plug :fetch_live_flash
  plug :protect_from_forgery
  plug :put_secure_browser_headers, %{...same permissions-policy...}
  plug :fetch_current_scope_for_user
end
```
`:api` exists but is unused. `:practice_api` is only for the web `POST /practice/assess` controller (session + CSRF protected). Do not reuse `:browser` or `:practice_api` for `/api/v1`; no session, no CSRF, bearer token only.

### Existing scope layout (in order)
1. `scope "/", LanguageAppWeb` + `pipe_through :browser`:
   - `GET /robots.txt` → `SitemapController.robots`
   - `GET /sitemap.xml` → `SitemapController.sitemap`
   - `GET /health` → `HealthController.show`
   - `GET /ping` → `HealthController.ping`
   - `GET /privacy`, `GET /terms`, `POST /terms/accept`
2. Auth pages (`:browser, :redirect_if_user_is_authenticated`): register/login GET+POST.
3. Logout: `DELETE /users/log-out` (`:browser`).
4. Signed local uploads, **outside `:browser`**: `GET /uploads/*path` and `PUT /uploads/*path` → `UploadController.show/put`. Must remain untouched; signatures handle auth, Range/416 behavior is in `UploadController`.
5. Public LiveViews (`:browser`, `live_session :current_user`): `/`, `/car-mode`, `/stories/:id`, `/community`.
6. Authenticated LiveViews (`:browser, :require_authenticated_user`, `live_session :require_authenticated_user`): `/vocab*`, `/practice`, `/practice/setup`, `/settings`, `/account`, `/custom*`.
7. Web practice API (`:practice_api, :require_authenticated_user`): `POST /practice/assess` → `PracticeController.assess`. Keep untouched.
8. Oban dashboard `/oban-web` (`:browser, AdminBasicAuth`).
9. Admin portal `scope "/", LanguageAppWeb.Admin` (`:browser, AdminPrefix, AdminBasicAuth`), `live "/:admin_prefix"...`.
10. A commented-out template:
```elixir
# scope "/api", LanguageAppWeb do
#   pipe_through :api
# end
```
11. `if Application.compile_env(:language_app, :dev_routes)` dev dashboard/mailbox under `/dev` (`:browser`).

### Health / ping (`lib/language_app_web/controllers/health_controller.ex`)
- `GET /health` returns `text/plain` `"ok"` or `"unavailable"` (503), sets `x-app-version` on both paths. Checks DB via `Repo.query("SELECT 1")`.
- `GET /ping` returns JSON `%{status: "ok", version: LanguageApp.version()}` (or 503 `%{status: "unavailable", version: ...}`). Does **not** set `x-app-version`.
- Both are currently under `:browser`; tests (`test/language_app_web/seo_test.exs` ~73–94) verify these exact shapes. Contract test only checks `GET /health` `.ok === true` and `/ping` JSON `status === "ok"`.

### Where to add `/api/v1`
- Add two scopes under `/api/v1` (probably after the web `/practice/assess` scope and before admin/dev, or anywhere after web routes; there is no path collision with `/health`, `/ping`, `/uploads/*`, `/practice/assess`).
- **Do not** add `:browser` or `:practice_api` plugs; use a new `:mobile_api` and `:mobile_api_auth` pipeline per §6.3.
- **Media must be a separate scope** (e.g. `scope "/api/v1", LanguageAppWeb.Mobile` with only CORS, no `accepts ["json"]`) for `GET /media/*key` (and `media-manifest` if desired). `GET /api/v1/media/*key` should not be under an `accepts ["json"]` pipeline; embedded players send `Accept: audio/*` or none.
- `get "/media-manifest"` does not collide with `get "/media/*key"` (different static segment), but put literal `/media-manifest` before wildcard or in the JSON scope for clarity.
- **Route ordering / OPTIONS gotcha:** Phoenix Router only runs a scope's pipeline when a route matches the request method+path. `Plug.Head` (`lib/language_app_web/endpoint.ex`) converts `HEAD` → `GET`, so a `get` route already serves HEAD, but **there is no automatic `OPTIONS` route**. A pipeline-level CORS plug will not run on `OPTIONS /api/v1/...` unless you add an explicit `options`/catch-all route. Add e.g. `options "/api/v1/*path", ...` or a bottom `match :*, "/api/v1/*path", ...` route (piped through the CORS plug) plus a JSON 404 fallback envelope for unknown `/api/v1` paths/methods. `match :*` is supported by Phoenix Router (`@http_methods` includes `:options`; catch-all `:*` works).
- Existing `/practice/assess` web controller returns `practice_unavailable` for disabled practice; mobile needs `assessment_unavailable` per §3.7 — do not alter the web controller.

---

## 2. Endpoint & config

### `lib/language_app_web/endpoint.ex`
- Session cookie config `@session_options` (`store: :cookie`, key `_language_app_key`, `same_site: "Lax"`, `secure` from config, max_age 14 days). LiveView socket `/live`. Session cookie is used only by web routes; mobile API must not rely on it.
- Static serving:
```elixir
plug LanguageAppWeb.Static,
  at: "/",
  from: :language_app,
  gzip: not code_reloading?,
  only: LanguageAppWeb.static_paths(),
  raise_on_missing_only: code_reloading?
```
`lib/language_app_web/plugs/static.ex` skips `/uploads` and `/uploads/*` so uploads are only served by signed `/uploads/*path`. `static_paths/0` in `lib/language_app_web.ex` is `~w(assets fonts images favicon.ico ...)`. Do not add `/api` static handling; media is controller-served.
- Dev code reloading block adds LiveReloader/CodeReloader/CheckRepoStatus.
- Always-on plugs: `Phoenix.LiveDashboard.RequestLogger`, `Plug.RequestId`, `Plug.Telemetry`, then:
```elixir
plug Plug.Parsers,
  parsers: [:urlencoded, :multipart, :json],
  pass: ["*/*"],
  json_decoder: Phoenix.json_library()
```
  **No `length` override.** Plug defaults: 8_000_000 bytes for multipart/json, 1_000_000 for urlencoded; exceeding raises `Plug.Parsers.RequestTooLargeError` (413) / `Plug.Parsers.ParseError` (400). Spec §2.1 wants JSON ≤ ~1 MB and multipart audio ≤ 8 MB. To enforce a 1 MB JSON limit without tightening multipart, configure per-parser limits in `Endpoint` (e.g. `{:json, length: 1_100_000}` / `{:multipart, length: ...}`) or enforce in a mobile plug. Note global parser errors render through `ErrorJSON` (see below), not the mobile envelope.
- Then `Plug.MethodOverride`, `Plug.Head`, `Plug.Session`, `LanguageAppWeb.Router`.
- **No custom `Plug.ErrorHandler` in endpoint.** Config `config/config.exs` line ~75:
```elixir
config :language_app, LanguageAppWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: LanguageAppWeb.ErrorHTML, json: LanguageAppWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: LanguageApp.PubSub,
  live_view: [signing_salt: "YlZdGAEG"]
```
`lib/language_app_web/controllers/error_json.ex` renders `%{errors: %{detail: status_message}}` (e.g. `{"errors":{"detail":"Not Found"}}`), **not** the mobile `{"error": {"code", "message", ...}}` envelope. `test/language_app_web/controllers/error_json_test.exs` asserts this shape. Therefore:
  - Do not change `ErrorJSON` globally without preserving those tests/web behavior; for mobile, handle known errors in controllers/plugs and add a `/api/v1` catch-all returning the mobile envelope for unknown routes/methods.
  - Malformed JSON / oversized bodies raised by `Plug.Parsers` currently bypass controller code; if contract/ExUnit requires `invalid_json`/`payload_too_large` envelopes, add handling (e.g. custom parser/error wrapper in mobile scope or endpoint error handling that only special-cases `/api/v1`).

### `config/config.exs`
- SQLite `Repository` shared: `journal_mode: :wal, busy_timeout: 5000, foreign_keys: :on`.
- Oban: `engine: Oban.Engines.Lite`, `repo: LanguageApp.Repo`, queues `[default: 10, content: 5, audio: 5, verification: 3]`, cron `LinkVocabToStoriesWorker` every 15 min.
- Storage: `LanguageApp.Storage.Local`, `local: [root: "priv/static/uploads", url_prefix: "/uploads"]`. Local files live under `priv/static/uploads/<key>`; seed assets tracked under `priv/static/uploads/seed/`. `Storage.Local.root/0`, `path_for/1`, `file_exists?/1`, `validate_key!/1` available; `UploadController` shows reference `send_file`/Range/416 handling.
- Endpoint `url: [host: "localhost"]` (no scheme/port override). In dev/test, `Endpoint.url()` comes from this config (`http://localhost` / default port), whereas dev/test `http` listener ports are 4000/4002; for absolute `coverUrl` (§4.5/§6.7), derive from request host/scheme or config, and check whether `Endpoint.url()` includes the expected port in tests. Spec permits optional `MOBILE_PUBLIC_BASE_URL` with fallback.
- `LanguageApp.Practice`: `rate_limit: 30`, `rate_window_ms: 600_000`, `max_concurrency: 2`; `:practice_enabled` true.
- `LanguageApp.Practice.Assessment`: adapter `TonePerfect`, base_url `https://api.toneperfect.app`, timeouts, retry.
- JSON library Jason; filter params includes `authorization`, `password`, `token`, keys etc.
- pbkdf2 rounds 210_000 (prod), `session_max_age_seconds` 14 days.
- Turntable/turnstile config defaults nil (dev/test override).

### `config/runtime.exs`
- For `config_env() != :prod`, loads untracked `../.env` via `Dotenvy.source!/1` (does not override already-set env vars). `.env` currently has `TONEPERFECT_API_KEY` **set** (plus DeepSeek/Azure/R2 vars). This matters for contract run (see risks).
- Non-prod turnstile: `verify` defaults to `Keyword.get(base_turnstile, :verify, true)`; dev config sets `verify: true` with always-pass test keys. Mobile registration must not call Turnstile (spec §6.6/§8).
- `TONEPERFECT_API_KEY` sets `Practice.Assessment` `:api_key`; empty/missing leaves nil. `PRACTICE_ENABLED` can disable practice.
- Dev: `http: [port: System.get_env("PORT", "4000")]` (runtime) and `config/dev.exs` binds `127.0.0.1`, `check_origin: false`, code_reloader, watchers, dev_routes.
- Prod: `sync_seed_assets_on_boot: true`, requires `SECRET_KEY_BASE`, `R2_*`, sets R2 storage, endpoint `url: [host: host, port: 443, scheme: "https"]`, `force_ssl` excludes `/health` and `/ping` in `config/prod.exs`.

### `config/test.exs`
- SQLite `LanguageApp.Repo` database `../language_app_test#{MIX_TEST_PARTITION}.db`, `pool: Ecto.Adapters.SQL.Sandbox`, `pool_size: schedulers_online() * 2`.
- Endpoint `http: [ip: {127,0,0,1}, port: 4002]`, `server: false`, fixed test `secret_key_base`.
- Swoosh `Test`; Oban `testing: :manual`; `oban_met auto_testing_modes: [:disabled, :manual]`.
- Assessment adapter **`LanguageApp.Practice.Assessment.Fake`**; `Practice.WordAudio auto_generate: false`.
- pbkdf2 rounds 1; Turnstile `verify: false`, test keys.
- Logger `:warning`; `phoenix :plug_init_mode :runtime`; LiveView expensive runtime checks true; `sort_verified_routes_query_params: true`.
- Mox is in deps (`{:mox, "~> 1.3", only: :test}`) but no Mox config/adapter is used in test config; existing practice tests start the `Fake` process with `start_supervised!(Fake)` and `Fake.reset()`.

---

## 3. Dev/test seed (`lib/language_app/dev_seed.ex`, Mix tasks, current DB)

### Current `DevSeed` API
- Module: `lib/language_app/dev_seed.ex`.
- Public functions:
  - `default_password/0` → `"password1234"`
  - `usernames/0` → `["learner", "learner_active"]`
  - `seed!(opts \\ [])`: `:ensure_content` default true → calls `LanguageApp.Release.sync()` first; then seeds `learner` (empty) and `learner_active` (populated). Returns `%{accounts: [%{username, password: @password | :unchanged, status: :created | :existing, ...counts}]}`.
- `learner_active` currently seeds:
  - Terms accepted via `Accounts.accept_terms(user, Terms.current_version())` if not already accepted.
  - Non-default settings (`pinyin_mode: "full"`, `show_english: true`, `theme: "warm"`, `font_size: "large"`, `playback_speed: 1.25`, `auto_scroll: false`, `continuous_reading: true`, `flashcard_mode: "both"`, `shadow_reading: true`, `shadow_pause_seconds: 5.0`).
  - Six dictionary words by simplified form: `谢谢 known`, `我们 learning`, `今天 needs_practice`, `学校 known`, `朋友 :review_good` (calls `Vocabulary.review_word(user.id, entry.id, :good)`), `老师 saved`. Missing dictionary entries are skipped.
  - Two story progress rows from `Library.list_published_stories() |> Enum.filter(chapters > 0)`: first story in-progress at `percent_complete: 35.0` (chapter index `min(1, len-1)`, first sentence, **no explicit `last_read_at`** → `Library.update_user_story_progress` defaults to now), second story completed `percent_complete: 100.0`, `completed_at: now`, `last_read_at: now`. Note: `Library.list_published_stories/0` orders `asc: hsk_level, desc_nulls_last: published_at, desc: id` — **not manifest story id order**. So existing DevSeed does not guarantee story 1 = manifest `authored-hsk1-01` (“你好！”/Hello!).
  - Idempotent: existing accounts keep password (`:unchanged`), existing settings/word/story rows are left untouched; only adds missing rows.
- Module itself has **no `Mix.env()` guard**. Guard is only in `lib/mix/tasks/dev.seed.ex`:
  ```elixir
  if Mix.env() == :prod do
    Mix.raise("mix dev.seed is for local development only and refuses to run in prod")
  end
  ```
  OptionParser strict `[content: :boolean]`, supports `--no-content`, runs `Mix.Task.run("app.start")`, calls `DevSeed.seed!(...)`, prints accounts. If adding demo/community, guard the seeding path too (e.g. `Code.ensure_loaded?(Mix) and function_exported?(Mix, :env, 0) and Mix.env() in [:dev, :test]`; existing pattern in `lib/language_app_web/controllers/practice_controller.ex:351` and `practice_components.ex:585`). Note tests run with `MIX_ENV=test`.

### Invocation
- `priv/repo/seeds.exs` does **not** call `DevSeed`; it imports `priv/data/hsk_words.json`, restores `priv/repo/seed_data/stories.json` (`SeedManifest.restore!`), and links word audio. `mix setup` runs `priv/repo/seeds.exs` and creates no users.
- `.workmux.yaml` `post_create` runs `mix setup` then `mix dev.seed`.
- `README.md` lines ~53–70 documents `mix dev.seed` accounts (`learner`, `learner_active`) and that setup creates no users.
- `test/language_app/dev_seed_test.exs` uses `DataCase` (sandbox) with fixture dictionary entries for the six words and two `story_with_content_fixture` stories. Tests assert:
  - `report.accounts` usernames exactly `["learner", "learner_active"]` (adding `demo` breaks this; update tests)
  - mix task output includes `"learner / password1234 [created]"`, `"learner_active / password1234 [created]"`, `"words seeded: 6"`, and unchanged lines.
  - active statuses map, due words >= 2, reviewed `朋友` reps 1 + due future, two story progress rows (one 100/completed, one 35/in-progress).
  - Idempotency preserves fresh user's edited settings/word and active rows.

### Current local DB state
- `language_app_dev.db` (read-only inspection): `users` has only `1|melonchef|150|` (no demo, learner, learner_active); `custom_story_requests` 0 rows; `user_story_progress` 0 rows; `user_word_progress` 0 rows; `dictionary_entries` 11008 rows; `stories` 24 `seed|published` rows with older `seed/covers/hsk*-*.svg` (not current manifest's `authored-hsk1-01` etc). `Release.sync` on `mix dev.seed` restores missing current manifest stories (`priv/repo/seed_data/stories.json` has 123 stories; story 1 = `authored-hsk1-01`, title_zh “你好！”, title_en “Hello!”, cover `seed/covers/authored-hsk1-01.svg`, 1 chapter/18 sentences; story 2 = `authored-hsk1-02`, “你饿吗？”/“Are You Hungry?”, cover `seed/covers/authored-hsk1-02.svg`).
- `language_app_test.db` is empty (0 users, 0 stories, 0 custom requests, 0 dictionary entries); tests rely on fixtures/sandbox, not seeded DB.

### Gaps vs §5
1. **No `demo` account**: must add `demo` / `password1234`, terms accepted (`Accounts.register_user/1` then `Accounts.accept_terms/2`), credits 150, default settings (leave no `user_settings` row or write defaults; `Settings.get_user_settings/1` returns defaults without writing). Ensure seeding does **not** spend demo's credits: contract asserts `GET /me` `user.credits == 150`. If seeding a custom request, attribute it to another account (e.g. `learner_active` or a `demo_writer`) or use a no-cost direct request row so demo stays at 150.
2. **Words**: §5 table matches existing `DevSeed` vocabulary statuses; `Vocabulary.mark_word/4` sets `due_at` to now for learning/needs_practice (unless existing due in future) and clears for new/saved; `review_word(..., :good)` runs SRS (existing test asserts reps 1, due future). For demo, seed the same six word progress rows (look up by simplified; mobile serializer translates to mobile IDs later).
3. **Story progress**: existing logic does not guarantee manifest stories 1 & 2 and timestamps differ from §5: in-progress should have `last_read_at` ~2 hours ago, `completed_at` nil, 35%; completed should have `completed_at` yesterday, `last_read_at` set, 100%. Select manifest stories deterministically by cover key (`seed/covers/authored-hsk1-01.svg`, `authored-hsk1-02.svg`) or manifest mapping, not `list_published_stories` order. Existing `Library.update_user_story_progress/3` accepts `last_read_at`/`completed_at`; if omitted `last_read_at` defaults to now (`put_default_last_read_at`).
4. **No published community story**: `CustomStories.list_community_stories/2` queries `Story.status == "published" and source == "custom"`, preloads author + ordered chapters. Seed at least one published custom story with complete chapter/sentence/token tree, `author_id` set (a non-demo user recommended), `published_at` set, and a linked `CustomStoryRequest` with `word_list` + `status: "published"` + `story_id` (so `word_lists_by_story_id` finds `word_list` and `author_username` non-nil).
   - Existing test pattern (`test/language_app_web/live/community_live_test.exs` `community_story/3`):
     ```elixir
     {:ok, request} = CustomStories.create_request(author.id, %{
       "word_list" => Enum.join(words, " "),
       "hsk_level" => level,
       "voice" => "zh-CN-XiaoxiaoNeural"
     })
     story = story_fixture(%{status: "published", source: "custom", author_id: author.id, ...})
     {:ok, _} = CustomStories.attach_story(request, story.id)
     CustomStories.mark_published_for_story(story)
     ```
     In `lib/`, replace `story_fixture` with `Library.system_create_story/1` + `Library.create_chapter/create_sentence/create_token` + `Library.publish_story/1` (or `status: "published"` in `system_changeset`). `create_request/3` requires terms accepted, credits, dictionary-recognized words, valid voice, and enqueues `GenerateStoryWorker`; pass `enqueue_fun: fn _request -> :ok end` to avoid enqueuing during seeding. Alternatively insert a `%Request{}` via `Request.internal_changeset`/Repo (fields/casts in `lib/language_app/custom_stories/request.ex`) and set `story_id`; `attach_story` + `mark_published_for_story` are idempotent-ish and broadcast PubSub. Keep seeding idempotent (check existing seeded community story/request before creating).
   - `Story` (`lib/language_app/library/story.ex`) validates required `title_zh`, `hsk_level` in 1..9, `status` draft/published, `source` seed/generated/custom, `verification_status` pending/passed/failed. `published_at` set by `Library.publish_story/1` or `system_changeset`.
   - `Request.create_request` defaults kind `"word_list"`, format `"story"`, `max_story_tokens` 90, `vocab_preference` `"level"`, voice `Speech.voice([])` default `zh-CN-XiaoxiaoNeural`. `word_list` stored via JSON field.
5. Keep `learner_active`; update README and `DevSeedTest` expectations for new account/community story.

---

## 4. Test setup, patterns, precommit

### Helpers
- `test/test_helper.exs`:
  ```elixir
  exclude = if System.get_env("R2_LIVE_TEST") == "1", do: [], else: [:live_r2]
  ExUnit.start(exclude: exclude)
  Ecto.Adapters.SQL.Sandbox.mode(LanguageApp.Repo, :manual)
  ```
- `test/support/conn_case.ex` (`LanguageAppWeb.ConnCase`): imports `Plug.Conn`, `Phoenix.ConnTest`, `Phoenix.LiveViewTest`, `ConnCase`, `LanguageApp.Fixtures`, `use Oban.Testing, repo: LanguageApp.Repo, engine: Oban.Engines.Lite`; setup calls `DataCase.setup_sandbox(tags)`, resets `RateLimiter` and `RateLimiter.reset_clock()` before and on_exit, returns `%{conn: build_conn()}`. Helpers `log_in_user/2` (generates real session token and puts in test session) and `register_and_log_in_user/1` (`%{conn,user,scope}`). Docs explicitly: SQLite adapter does not support async DB tests with SQL sandbox → use `async: false` (default).
- `test/support/data_case.ex`: imports Ecto/fixtures/Oban testing; `setup_sandbox(tags)` starts `Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: not tags[:async])`, stops on_exit; `errors_on/1`.
- Fixtures (`test/support/fixtures.ex`): `user_fixture/1` uses `Accounts.register_user` default password `password1234`; `dictionary_entry_fixture`, `story_fixture` (default draft seed; if status published calls `Library.publish_story`), `chapter_fixture`, `sentence_fixture`, `token_fixture`, `story_with_content_fixture/1`. `test/support/content_fixtures.ex` provides `insert_test_dictionary!`, sample payloads, etc.
- Test DB: empty `language_app_test.db` SQLite; `mix test` alias creates/migrates quietly; sandbox rolls back each test. Oban manual (`Oban.Testing` helpers `perform_job`, `assert_enqueued`).

### Existing test patterns
- `test/language_app_web/controllers/error_json_test.exs`: `use LanguageAppWeb.ConnCase, async: true`, asserts `ErrorJSON.render("404.json", %{}) == %{errors: %{detail: "Not Found"}}` and 500 similarly.
- `test/language_app_web/seo_test.exs`: `ConnCase, async: false`; health/ping tests at lines ~73–94 using `get(conn, ~p"/health")` + `text_response(conn, 200) == "ok"` + `get_resp_header(conn, "x-app-version")`; `get(conn, ~p"/ping") |> json_response(200) == %{"status" => "ok", "version" => version}`.
- `test/language_app_web/controllers/practice_controller_test.exs`: `ConnCase, async: false`; setup creates temp dir, `start_supervised!(Fake)`, `Fake.reset()`; helper builds `%Plug.Upload{path, filename, content_type}` files; calls `post(conn, ~p"/practice/assess", params)` (often `conn |> log_in_user(user)`); asserts status + `json_response(conn, 422)["error"]["code"]`, rate-limit `429`, `retry-after`, `503`. Note web practice tests use codes like `practice_unavailable`; mobile controller must return `assessment_unavailable` / envelopes from spec.
- `test/language_app_web/upload_controller_test.exs`: signed GET/PUT URLs via `Storage.signed_get_url/1`/`signed_put_url/2`, local storage root temp cleanup, Range behavior.
- `test/language_app_web/live/community_live_test.exs`: `ConnCase, async: false`; setup `ContentFixtures.insert_test_dictionary!()`, author user with terms/credits, `community_story/3` fixture above.
- `test/language_app/dev_seed_test.exs`: see §3.
- `test/language_app_web/auth_flow_test.exs`: `ConnCase, async: false`, uses `RateLimiter.set_clock/1`, Turnstile env overrides with `Application.put_env` + on_exit restore.

### `mix precommit` (`mix.exs`)
```elixir
def cli, do: [preferred_envs: [precommit: :test]]
aliases: [
  setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
  "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
  test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
  ...
  precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "test"]
]
```
- `precommit` runs with `MIX_ENV=test`; **compile warnings are fatal** (`--warnings-as-errors`). `format` can modify files; `deps.unlock --unused` can modify `mix.lock`; README notes this.
- CI `.github/workflows/ci.yml` separately runs `mix compile --warnings-as-errors`, `mix format --check-formatted`, `mix deps.unlock --check-unused`, `mix assets.build`, tests. Keep format/format check clean.

---

## 5. Application supervision (`lib/language_app/application.ex`)

```elixir
children = [
  LanguageAppWeb.Telemetry,
  LanguageApp.Repo,
  {DNSCluster, query: Application.get_env(:language_app, :dns_cluster_query) || :ignore},
  {Phoenix.PubSub, name: LanguageApp.PubSub},
  LanguageApp.RateLimiter,
  LanguageApp.Practice.Concurrency,
  {Oban, Application.fetch_env!(:language_app, Oban)},
  {Task.Supervisor, name: LanguageApp.TaskSupervisor},
  LanguageAppWeb.Endpoint
]
```
- Before children: if `Storage.adapter() == Storage.Local`, `Storage.Local.ensure_root!()`.
- After start: `maybe_start_seed_asset_sync/0`—only when `Application.get_env(:language_app, :sync_seed_assets_on_boot, false)` (prod runtime sets true) starts a `Task.Supervisor` child running `Release.sync_seed_assets_safely()`.
- Existing ETS/cache patterns:
  - `RateLimiter` is a GenServer owning a private named ETS table (`:named_table, :set, :private`), reset/clock injectable.
  - `LanguageApp.Content.ListeningGrader` lazily caches pinyin index in `:persistent_term` (`@pinyin_index_key`, get/put on miss at `lib/language_app/content/listening_grader.ex:280-290`).
  - No other persistent_term/ETS caches in `lib/`.
- For media manifest/catalog/dictionary/ContentIds caching (§3.3/§4.2): follow a lazy `:persistent_term` pattern (keyed map/struct) or add a supervised GenServer/ETS cache child in this tree; avoid blocking boot on scanning 14k files / building translation maps; background refresh can use existing `LanguageApp.TaskSupervisor` pattern. Note tests may call cache modules repeatedly; ensure it can be reset/invalidated in test if needed.

---

## 6. Mobile contract suite & mock reference

### Contract test `/Users/nathan/coding/language_device/app/src/lib/api.contract.test.ts`
- Vitest node environment; `const BASE = process.env.API_BASE_URL || 'http://127.0.0.1:8787'`; `const run = process.env.RUN_API_CONTRACT === '1'`; entire suite `describe.runIf(run)`.
- `beforeAll`: sets API base URL, clears auth token, then `api.login({username: 'demo', password: 'password1234'})`, stores token, `setAuthToken(token)`. `afterAll`: clears token.
- **11 tests / assertions:**
  1. `health + ping`: `GET /health` ok (`health.ok === true`); `GET /ping` JSON `status === "ok"`.
  2. `auth: login, me, bad credentials, register, logout`:
     - `GET /me`: `user.username === "demo"`, `user.credits === 150`, `settings` truthy.
     - login demo wrong password rejects with `{status: 401}`.
     - register unique `contract_<base36 timestamp>` with password `password1234` + confirmation: `token` truthy, `user.username === username`; `/me` returns same username; `DELETE /auth/session` logout; then `/me` rejects 401.
     - restore demo token; `/me` again `user.username === "demo"` (demo token still valid).
  3. `auth: validation errors use the error envelope`: `POST /api/v1/auth/register` body `{username:'x', password:'short'}` → status 422, JSON `body.error` truthy and `body.error.code` truthy.
  4. `catalog + dictionary with ETag/304`:
     - `GET /api/v1/catalog` ok; reads `etag` header; `body.stories.length > 0`; `body.stories[0].chapters` truthy; `body.version` truthy.
     - if etag present: `GET /catalog` with `If-None-Match: etag` → status 304.
     - `GET /api/v1/dictionary`: `entries.length > 1000`; `entries[0].audioKey` matches `/^seed\/audio\/words\//`.
  5. `media: full, Range, 416, traversal rejected`:
     - `GET /api/v1/media-manifest`: `keys.length > 0`; picks first key ending `.mp3` (fallback `seed/audio/words/test-missing.mp3`).
     - full `GET mediaUrl(key)`: ok; `accept-ranges: bytes`; numeric `content-length > 0`.
     - `Range: bytes=0-99`: status 206; `content-range` matches `/^bytes 0-99\//`; response arrayBuffer length 100.
     - `Range: bytes=<total+10>-`: status 416.
     - traversal `GET /api/v1/media/..%2F..%2Fpackage.json`: status in `[400, 403, 404]`.
  6. `sync get/post round-trip`:
     - `GET /api/v1/sync`: `wordProgress.length > 0`; `storyProgress.map(p => p.storyId)` contains `1` (seed state).
     - `POST /api/v1/sync` with `{baseRevision: sync.revision, settings, wordProgress, categories, storyProgress, listeningMisses}`: `posted.serverState.revision >= sync.revision`.
  7. `community: list, levels, upvote toggle`:
     - `GET /api/v1/community/stories`: `stories.length > 0`; first entry `story.id` truthy, `author_username` truthy, `word_list` is Array.
     - `POST /api/v1/community/stories/:id/upvote`: first toggle `upvoted === !story.upvoted`, `upvotes_count === before + (upvoted ? 1 : -1)`; second toggle reverses: `upvoted === story.upvoted`, `upvotes_count === before`.
     - `GET /api/v1/community/liked`: `stories` is Array.
     - `GET /api/v1/community/levels`: `levels` is Array.
  8. `custom: options, word list validate, requests list, create validation`:
     - raw `GET /api/v1/custom/options` with Bearer demo: `voices.length > 0`; `max_story_tokens == {min:30,max:500,default:90}`; `credit_cost_per_token == 1`.
     - normalized `api.customOptions()`: `voices.length > 0`; `maxStoryTokens == {min:30,max:500,default:90}`; `creditCostPerToken == 1`.
     - `api.validateWordList('苹果 香蕉 猫')`: `recognized` Array and length > 0.
     - `api.customRequests()`: `typeof credits === 'number'`; `requests` Array.
     - invalid create `{kind:'word_list', format:'story', hsk_level:99, max_story_tokens:10}` rejects `{status: 422}`.
  9. `listening: grade + misses`:
     - `api.catalog()` → first story/chapter/sentence.
     - `gradeListening(sentence.id, 'definitely wrong')`: `score < 80`, `passed === false`.
     - `gradeListening(sentence.id, sentence.zhText)`: `score >= 80`, `passed === true`.
     - `api.listeningMisses()`: `missed_counts` truthy; `focus_sentence_ids` Array.
  10. `practice: config + disabled assess`:
      - `GET /api/v1/practice/config`: `typeof enabled === 'boolean'`.
      - catalog sentence first token with `dictionaryEntryId` gives `wordTargetId` truthy.
      - multipart `POST /api/v1/practice/assess` fields `kind=word`, `target_id=<wordTargetId>`, `audio=Blob([1,2,3], type audio/webm) filename test.webm`, Bearer demo:
        - status must be 200 or 503 (otherwise throws).
        - if 503: `body.error.code === "assessment_unavailable"`.
  11. `unauthenticated requests get 401`:
      - clear token; `api.getSync()` rejects `{status: 401}`; `api.me()` rejects 401; `api.communityLiked()` rejects `ApiError` with status 401.
- **Seed state it relies on:** `demo`/`password1234` exists with credits exactly 150, settings present (defaults), `/sync` non-empty wordProgress and storyProgress including storyId 1 (mobile story id 1), community has at least one published custom story with full nested `story` tree/author/word_list and upvote toggle, catalog non-empty official published, dictionary >1000, media manifest with `.mp3` + files, listening grade for catalog first sentence works with DeepSeek fake/real? In dev it uses configured DeepSeek (or deterministic? no fake). Practice config/assess works or returns 503 `assessment_unavailable`; register unique user works without Turnstile; login/logout token isolation.
- **How to run:** `package.json` script `test:contract: "RUN_API_CONTRACT=1 vitest run src/lib/api.contract.test.ts"`; run from `/Users/nathan/coding/language_device/app` with `API_BASE_URL=http://localhost:4010 npm run test:contract`. `api.ts` uses `setApiBaseUrl(BASE)` in test; `mediaUrl(key)` = `${base}/api/v1/media/${key}`; `request()` sends `Content-Type: application/json` when body, `Authorization: Bearer <token>` on auth requests (skips on auth:false calls like login/register/catalog/dictionary/practice config), parses error body `json.error.{code,message,fields}` into `ApiError(status, code, message, fields)`. It reads `import.meta.env.VITE_API_BASE_URL` when not overridden by `setApiBaseUrl`.
- **Risk in dev:** `.env` has `TONEPERFECT_API_KEY` set, so `Practice.assessment_enabled?()` is true in dev and the contract's 3-byte bogus audio would call real TonePerfect (likely 4xx), not the accepted 200/503. Run contract with `PRACTICE_ENABLED=false` or unset `TONEPERFECT_API_KEY` so mobile practice assess returns `503 assessment_unavailable` (after validating auth/inputs). Also dev Turnstile has `verify: true` with test keys; mobile register must bypass Turnstile per spec.

### Mock reference notes (`/Users/nathan/coding/language_device/api-mock/src/app.mjs`, `content.mjs`, `store.mjs`)
- Mock content loads mobile bundled `app/public/content/catalog.json` (123 stories) and `dictionary.json` (11,008 entries) directly, computes catalog/dictionary digest versions + ETags; real Phoenix must build from DB + ContentIds and match mobile IDs/audioKey shape. Mock manifest scans `content/seed` (not `priv/static/uploads/seed`) and caches in memory (`manifestCache`); sorts keys and version = first 16 hex of sha256 of `key:bytes:sha256` lines. Mock media only serves keys starting `seed/`, rejects `\0`, `\`, `.`/`..`/empty segments, uses `path.resolve` + realpath containment; Range/206/416/HEAD/Content-Range/Accept-Ranges/Cache-Control immutable; 416 returns envelope `range_not_satisfiable` with `Content-Range: bytes */size`.
- Mock CORS: `applyCors` echoes `Origin` only if it is `capacitor://localhost` or `https?://(localhost|127.0.0.1)(:port)?`, else `*`; sets `Vary: Origin` when echoed; `Access-Control-Allow-Methods: GET,POST,PUT,DELETE,OPTIONS` (no HEAD), `Allow-Headers: Authorization, Content-Type`, `Expose-Headers: Content-Range, ETag` (spec asks broader list including `Retry-After`, `Accept-Ranges`, `HEAD`, `PUT`); `OPTIONS` returns 204 + `Access-Control-Max-Age: 86400` before routing. Spec allows `*` since Bearer auth/no cookies.
- Mock body limits: `JSON_BODY_LIMIT = 1 MB` (returns 413 `payload_too_large` envelope; invalid JSON/non-object → 400 `invalid_json`), `MULTIPART_BODY_LIMIT = 16 MB`, `MAX_AUDIO_BYTES = 8 MB`; JSON parser treats empty body as `{}`; Phoenix endpoint defaults (8 MB all parsers) and Plug errors differ (see §2).
- Mock auth: 401 code is `unauthenticated` (message “Please sign in to continue.”) vs spec table `unauthorized`/`invalid_credentials`; contract only checks status 401 for `/me`, `/sync`, `/community/liked`. Login missing/invalid → 401 `invalid_credentials`. Logout deletes only presented token; returns 204.
- Mock `/health` returns JSON `{"status":"ok"}` unlike Phoenix plain `"ok"`; contract only checks `ok`.
- Mock seed/store: `store.json` users `learner` (id1), `learner_active` (id2, terms accepted, active settings), `demo` (id3, terms accepted, default settings, credits 150); custom request id1 on `learner_active` title `我的周末` status published storyId 9001; votes on 9001/9002. `seedProgressForUser` seeds sync for `learner_active` and `demo` with exact §5 wordProgress/storyProgress timestamps (due past 1h, reviewed now/future 24h, completed 24h ago, in-progress lastRead 2h ago). Mock community entries are two synthetic clones of catalog stories 1/2 with ids 9001/9002, authors `demo_writer`/`learner_active`, `source:'custom'`, `status:'published'`, word_list derived from first tokens; contract only expects truthy nested IDs, so Phoenix offset IDs (§4.4) are fine.
- Mock custom create always creates request in `status:'processing'` synchronously and debits credits; no Oban/LLM. Phoenix `CustomStories.create_request/3` returns `queued` and enqueues `GenerateStoryWorker` (manual in tests); contract only tests invalid create 422 + list shape.
- Mock practice assess always returns 503 `assessment_unavailable` after validating Bearer, multipart content-type, kind, target id existence, audio file + <=8MB; `practice/config` always `{enabled:false}`; `practice/attempts/:id` always 404. Real Phoenix may return 200 result when enabled (contract accepts 200 or 503), but disabled path must use exact code `assessment_unavailable`.

---

## 7. Plan format example (`.claude/plans/listening-game/plan.md`)

Structure to mirror:
```markdown
# Title (revised: ...)

## Goal
...

## Depth / routing
Depth: standard. Single plan. No cross-domain split.

## Decisions
1. **Decision title**: ...
2. ...

## System map (breadboard)
- Existing modules...
- New module path — responsibilities...

## Phase 1 — Name `[tag]`
- [x] **P1-T1 Task** — done: summary
  - Files: `path`
  - Bullet details/tests
```
Also `progress.md` (`# Name Progress`, `- Started/Completed/Verification` bullets) and `research/*.md` evidence files (like this one), plus `scratchpad.md`. Existing mobile plan already has `.claude/plans/mobile-api/scratchpad.md` tracking T1–T6 and expected evidence files `research/T1-auth.md` … `research/T6-router-tests-seed.md`.
