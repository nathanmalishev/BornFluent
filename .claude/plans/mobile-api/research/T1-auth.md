# T1 — Mobile bearer auth / accounts / rate limits / Turnstile / test conventions

Scope: evidence for implementing `/api/v1` bearer-token auth per `docs/MOBILE_API.md`
§3.1, §2.2, §2.4, §6.2, §6.6, §8. Read-only research; no project code changed.

---

## 1. Accounts + UserToken (`users_tokens`)

### Paths
- `lib/language_app/accounts.ex` (module `LanguageApp.Accounts`)
- `lib/language_app/accounts/user_token.ex` (module `LanguageApp.Accounts.UserToken`)
- `priv/repo/migrations/20261216233233_create_users_accounts.exs`

### `LanguageApp.Accounts.UserToken` schema / table

`lib/language_app/accounts/user_token.ex`:

```elixir
@hash_algorithm :sha256
@rand_size 32
@session_validity_in_days 14

schema "users_tokens" do
  field :token, :binary          # stored SHA-256 hash, 32 bytes
  field :context, :string        # "session" today; add "mobile_api"
  belongs_to :user, LanguageApp.Accounts.User
  timestamps(type: :utc_datetime, updated_at: false)  # inserted_at only; NO updated_at column
end
```

Columns from migration `20261216233233_create_users_accounts.exs`:

```elixir
create table(:users_tokens) do
  add :user_id, references(:users, on_delete: :delete_all), null: false
  add :token, :binary, null: false
  add :context, :string, null: false
  timestamps(type: :utc_datetime, updated_at: false)
end
create index(:users_tokens, [:user_id])
create unique_index(:users_tokens, [:context, :token])
```

- FK cascades on user delete (`on_delete: :delete_all`).
- Unique index is `[:context, :token]`; lookup by token+context uses it.
- **No migration is needed** to reuse `users_tokens` for `"mobile_api"` (context is a free-form string).
- `changeset/2` casts only `[:token, :context]`, validates required, `unique_constraint([:context, :token])`. `user_id` is set directly on the struct.
- Existing `build_session_token/1` inserts via `Repo.insert!/1` (not the changeset).

Existing token functions:

```elixir
def build_session_token(%{id: user_id}) do
  raw = :crypto.strong_rand_bytes(@rand_size)
  cookie_token = Base.url_encode64(raw, padding: false)
  hashed_token = :crypto.hash(@hash_algorithm, raw)
  token_struct = %UserToken{token: hashed_token, context: "session", user_id: user_id}
  {cookie_token, token_struct}   # struct.token == SHA-256 of RAW random bytes
end

def verify_session_token_query(cookie_token) when is_binary(cookie_token) do
  case Base.url_decode64(cookie_token, padding: false) do
    {:ok, raw} ->
      hashed_token = :crypto.hash(@hash_algorithm, raw)
      cutoff = DateTime.add(DateTime.utc_now(), -@session_validity_in_days * 86_400, :second)
      query =
        from token in UserToken,
          join: user in assoc(token, :user),
          where: token.token == ^hashed_token and token.context == "session" and
                   token.inserted_at > ^cutoff,
          select: {user, token.inserted_at}
      {:ok, query}
    :error -> :error
  end
end
def verify_session_token_query(_), do: :error
def session_validity_in_days, do: @session_validity_in_days
```

Session context functions in `Accounts` (`lib/language_app/accounts.ex`):

```elixir
def generate_user_session_token(%User{} = user)          # -> {raw_cookie_token, %UserToken{}}
  # UserToken.build_session_token(user) |> Repo.insert!()
def get_user_by_session_token(token) when is_binary(token) # -> {User.t(), DateTime.t()} | nil
  # with {:ok, query} <- UserToken.verify_session_token_query(token), do: Repo.one(query)
def get_user_by_session_token(_), do: nil
def delete_user_session_token(token) when is_binary(token) # -> :ok, idempotent
  # Base.url_decode64(token, padding: false) -> hash raw bytes -> delete_all
  # WHERE token == hash AND context == "session"
def delete_user_session_token(_), do: :ok
def delete_all_user_session_tokens(user_id) when is_integer(user_id) # -> :ok
  # DELETE WHERE user_id == ^id AND context == "session"
```

### What to add for mobile (`"mobile_api"`, 30-day validity)

Blueprints in `docs/MOBILE_API.md` §6.2:

- `UserToken.build_mobile_token(%{id: user_id})` → `{raw_token, %UserToken{context: "mobile_api", ...}}`
- `UserToken.verify_mobile_token_query(raw)` with 30-day cutoff
- `Accounts.generate_mobile_token(user)` → `{raw_token, token_struct}` (uses `Repo.insert!`)
- `Accounts.get_user_by_mobile_token(raw)` → `%User{} | nil`
- `Accounts.delete_mobile_token(raw)` → `:ok`, deletes only matching hash + `context == "mobile_api"`, must NOT touch `"session"` rows
- Optional: `mobile_token_validity_in_days` or `@mobile_validity_in_days 30`

**Gotchas / decisions to get right:**

1. **Hash input mismatch in the doc snippet.** The spec snippet builds the raw token as
   `raw = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)` and then
   hashes `raw` (the base64 string), returning `{raw, token}`. That is *inconsistent* with
   `build_session_token/1`/`verify_session_token_query/1` which hash the decoded random
   bytes (`Base.url_decode64` in verify/delete). Pick ONE convention and make
   build/verify/delete agree:
   - Preferred for consistency: generate raw bytes; `client_token = Base.url_encode64(raw, padding: false)`; store `:crypto.hash(:sha256, raw)`; in verify/delete `Base.url_decode64` then hash raw bytes. Unknown/malformed tokens return `nil`/`:ok`.
   - If you hash the base64 string directly, do not `url_decode64` in verify/delete, and make the token parse never fail.
   Add the equivalent of `AccountsTest` line ~219 test asserting `token_struct.token == :crypto.hash(:sha256, Base.url_decode64!(token, padding: false))` (or the chosen direct-hash invariant).
2. **Verify query must return the user struct, not just `user_id`.** §6.2 snippet selects `t.user_id`; `get_user_by_mobile_token/1` is expected to return `%User{} | nil` (and auth plug needs a user). Join `assoc(token, :user)` and `select: user` (or fetch `Repo.get(User, user_id)`), returning `nil` when no row. Existing `get_user_by_session_token/1` returns `{user, inserted_at}`; mobile can return `%User{}` per §6.2, or mirror the tuple if convenient—just be consistent.
3. **Never call `delete_all_user_session_tokens/1` on mobile logout** (it only deletes `context == "session"` anyway, but use a dedicated `delete_mobile_token/1` scoped to `"mobile_api"`). `DELETE /api/v1/auth/session` deletes only the presented mobile token; idempotent `:ok`/204.
4. **Validity window** = 30 days via `DateTime.add(DateTime.utc_now(), -30 * 86_400, :second)` and `token.inserted_at > ^cutoff`. Session window stays 14 days; web cookie `session_max_age_seconds` in `config/config.exs` is 14 days—do not change.
5. Timestamps are UTC second-precision (`utc_datetime`), set automatically on insert; there is no `updated_at` on `users_tokens`. Tests backdate `inserted_at` with `Repo.update_all(from t in UserToken, where: t.id == ^token_struct.id, set: [inserted_at: old])` (`test/language_app/accounts_test.exs` ~lines 267–299).

---

## 2. User schema / registration / auth / terms

Path: `lib/language_app/accounts/user.ex` (`LanguageApp.Accounts.User`)
Migrations: `20261216233233_create_users_accounts.exs`,
`20261217211455_add_terms_acceptance_to_users.exs`,
`20261217221718_add_last_login_to_users.exs`,
`20261217231620_add_credits_to_users.exs`.

Schema:

```elixir
@username_min 3
@username_max 30
@password_min 8
@password_max 128
@signup_credits 150

schema "users" do
  field :username, :string
  field :password, :string, virtual: true, redact: true
  field :password_confirmation, :string, virtual: true, redact: true
  field :hashed_password, :string, redact: true
  field :last_login_at, :utc_datetime
  field :terms_accepted_at, :utc_datetime
  field :terms_version, :string
  field :credits, :integer, default: 150
  has_many :tokens, LanguageApp.Accounts.UserToken
  timestamps(type: :utc_datetime)   # inserted_at / updated_at -> createdAt from inserted_at
end
```

DB columns: `username` string NOT NULL (unique index), `hashed_password` string NOT NULL,
`inserted_at`/`updated_at` utc_datetime, `terms_accepted_at` nullable, `terms_version` nullable,
`last_login_at` nullable, `credits` integer NOT NULL default 150.

### `Accounts.register_user/1`

```elixir
def register_user(attrs) do
  %User{}
  |> User.registration_changeset(attrs)
  |> Repo.insert()
end
```

`User.registration_changeset(user, attrs, opts \\ [])`:
- casts `[:username, :password, :password_confirmation]` (string or atom keys both work; flat map).
- trims + downcases username (`normalize_username/1`).
- **always** `put_change(:credits, 150)` (`@signup_credits`); clients cannot pass credits.
- `validate_required([:username, :password])` → messages `"can't be blank"`.
- username length 3..30, format `~r/^[a-z0-9_]+$/`, message `"may only contain letters, numbers, and underscores"`.
- `validate_confirmation(:password, message: "does not match password")`; confirmation optional, must match if supplied.
- password length 8..128 (`"should be at least 8 character(s)"`, `"should be at most 128 character(s)"`).
- uniqueness: `unsafe_validate_unique(:username, Repo)` + `unique_constraint(:username)` message `"has already been taken"`. Options `validate_unique: false`, `hash_password: false` used by `Accounts.change_user_registration/2`.
- `maybe_hash_password/2`: `Pbkdf2.hash_pwd_salt(password)` into `:hashed_password`, deletes virtual password fields. Test config sets `pbkdf2_elixir rounds: 1`.
- Returns `{:ok, %User{}} | {:error, %Ecto.Changeset{}}`.

For 422 `fields`, use `Ecto.Changeset.traverse_errors/2` (see `DataCase.errors_on/1` for interpolation of `%{count}` opts) to build `%{username: [...], password: [...], password_confirmation: [...]}`.

### `Accounts.authenticate_user/2`

```elixir
def authenticate_user(username, password) when is_binary(username) and is_binary(password) do
  user = get_user_by_username(username)   # trims + downcases; Repo.get_by(User, username: normalized)
  if User.valid_password?(user, password), do: {:ok, user}, else: :error
end
# non-binary inputs also -> :error; User.valid_password?(nil, "") runs Pbkdf2.no_user_verify()
```

`get_user_by_username/1` normalizes with `String.trim() |> String.downcase()`.
Login flow in spec: `Accounts.authenticate_user/2` + `Accounts.record_login/1`.

### `Accounts.record_login/1`

```elixir
def record_login(%User{id: id}) when is_integer(id) do
  now = DateTime.utc_now() |> DateTime.truncate(:second)
  Repo.update_all(from(u in User, where: u.id == ^id), set: [last_login_at: now])
  :ok
end
```

Only updates `last_login_at`; does not touch `updated_at`. Web calls it from `UserAuth.log_in_user/3`; mobile login should call it (registration path: optional—`UserAuth.log_in_user` calls it on web register; spec §3.1 only mentions `record_login` for login).

### Terms

`lib/language_app/terms.ex`:
- `@current_version "custom-stories-v1"`, `Terms.current_version/0`.
- `Terms.user_accepted?/1` returns true only when `terms_accepted_at` is a `%DateTime{}` AND `terms_version == "custom-stories-v1"`.

`Accounts.accept_terms/2`:

```elixir
def accept_terms(%User{} = user, version \\ Terms.current_version()) when is_binary(version) do
  now = DateTime.utc_now() |> DateTime.truncate(:second)
  user |> User.terms_changeset(%{terms_accepted_at: now, terms_version: version}) |> Repo.update()
end
def terms_accepted?(%User{} = user), do: Terms.user_accepted?(user)
def terms_accepted?(nil), do: false
```

`User.terms_changeset/2` casts `[:terms_accepted_at, :terms_version]` and requires both.

**Registration does NOT accept terms today.** Web registration (`UserRegistrationController.do_register/2`) only calls `Accounts.register_user/2`; acceptance happens later via `POST /terms/accept` (`lib/language_app_web/controllers/terms_controller.ex`) which is a browser session/CSRF route. Mobile app has no accept-terms API call. §3.1 register response example shows `"termsAcceptedAt": null`; §6.6 recommends auto-accepting current terms on mobile registration (or leaving default flow). If auto-accepted, call `Accounts.accept_terms(user)` and return updated user's `terms_accepted_at`; otherwise `CustomStories.create_request/3` adds `fields.terms_accepted` error (`lib/language_app/custom_stories.ex` `ensure_terms_accepted/2`, ~line 956: `"must accept the Terms of Service before generating a custom story"`). Dev seed accepts terms for the demo user (`lib/language_app/dev_seed.ex` `maybe_accept_terms/1`).

---

## 3. RateLimiter

Path: `lib/language_app/rate_limiter.ex` (`LanguageApp.RateLimiter`), started in
`lib/language_app/application.ex` as `LanguageApp.RateLimiter` (default name/table `LanguageApp.RateLimiter`).
Single-node ETS fixed-window GenServer; no external deps/config.

API:

```elixir
@type hit_result :: :ok | {:limited, non_neg_integer()}

def hit(key, limit, window_ms, opts \\ []) :: hit_result()
  # opts: server: default __MODULE__
def reset(opts \\ []) :: :ok
def set_clock(clock_fn, opts \\ []) :: :ok   # clock_fn arity 0 -> integer ms
def reset_clock(opts \\ []) :: :ok
def entry_count(opts \\ []) :: non_neg_integer()
def prune(server \\ __MODULE__) :: :ok
def default_clock(), do: System.monotonic_time(:millisecond)
```

Semantics:
- Any term key; keys isolated. Fixed window starts at first hit: `{key, 1, now + window_ms}`.
- Allows `limit` hits (`:ok`). The call when `count >= limit` returns `{:limited, reset_at - now}` (remaining ms, does NOT increment).
- Window expiry resets on next call. Background prune every 60_000 ms default (`:cleanup_interval_ms`).
- `start_link(opts)` accepts `name:`, `table:`, `clock:`, `cleanup_interval_ms:`.

Web controller constants (not centralized config):

`lib/language_app_web/controllers/user_registration_controller.ex`:
```elixir
@register_window_ms 5 * 60 * 1000   # 300_000
@register_ip_limit 5
@register_username_limit 3
@rate_limit_message "Too many attempts. Please try again later."
```
- `create/2`: first `RateLimiter.hit({:register_ip, client_ip(conn)}, 5, 300_000)`. If `:ok`, verify Turnstile, then if username present hit `{:register_username, normalized_username}` (trim+downcase) with limit 3. Missing/non-string username skips username limit. All attempts count, including validation failures / failed captcha.
- On limited: `retry_after_seconds = max(div(retry_after_ms + 999, 1000), 1)`, `put_resp_header("retry-after", Integer.to_string(retry_after_seconds))`, status 429.

`lib/language_app_web/controllers/user_session_controller.ex`:
```elixir
@login_window_ms 5 * 60 * 1000
@login_ip_limit 10
@login_username_limit 5
```
- `create/2` with username+password: `with :ok <- hit({:login_ip, ip}, 10, 300_000), :ok <- hit({:login_username, normalized}, 5, 300_000)` — IP checked first; if IP limited, username key not hit.
- Missing params path only hits IP limit.
- Same `retry-after` ceil formula and 429 status.

`client_ip/1` in both controllers:
```elixir
defp client_ip(conn) do
  conn.remote_ip |> :inet.ntoa() |> to_string()
rescue
  _ -> "unknown"
end
```

Practice assess (session endpoint) for reference (`lib/language_app_web/controllers/practice_controller.ex` + `lib/language_app/practice.ex`): key `{:practice_assess, user_id}`, config `Practice.rate_limit/0` (default 30) and `Practice.rate_window_ms/0` (default 600_000, from `config :language_app, LanguageApp.Practice, rate_limit: 30, rate_window_ms: 600_000`). Error JSON includes `%{error: %{code: "rate_limited", message: ..., retry_after_ms: retry_after_ms}}` and `retry-after` header `Integer.to_string(div(retry_after_ms + 999, 1000))`.

Mobile limits per §2.4: login 10/5min per IP, 5/5min per username; register 5/5min per IP, 3/5min per username. Use `{:mobile_login_ip, ip}` etc. or shared web keys? **Decision/risk:** if you reuse exact web keys (`{:login_ip, ip}`, `{:register_username, ...}`) web and mobile share limits; prefixing mobile keys isolates them but still mirrors limits. Spec says "mirror existing web limits"; either is defensible—document choice and test it. RateLimiter is shared ETS across the test VM; `ConnCase` resets it.

---

## 4. Turnstile + web registration/login behavior

### `LanguageApp.Turnstile` (`lib/language_app/turnstile.ex`)
- Config: `config :language_app, :turnstile` with `site_key`, `secret_key`, `verify` (boolean, default true), optional `verify_url`, `http_client`.
- `site_key/0`, `enabled?/0` (both keys non-empty), `verify(token, remote_ip \\ nil) :: :ok | {:error, :missing_token | :not_configured | :verification_failed | :unexpected_response | :request_failed}`.
- `verify/2`: if `verify: false` returns `:ok` before checking token; else rejects missing/blank token, then POSTs to Cloudflare `siteverify` with `secret`, `response`, optional `remoteip` using `Req.post/2` (5s timeout).
- Test config (`config/test.exs`): `verify: false` (test keys). Dev (`config/dev.exs`): `verify: true` with always-pass test keys. Runtime (`config/runtime.exs`): prod requires real env `TURNSTILE_SITE_KEY`/`TURNSTILE_SECRET_KEY` and forces `verify: true`; dev/test honor config.

### Web registration (`lib/language_app_web/controllers/user_registration_controller.ex`)
- `create/2` → IP rate limit → `verify_and_create/2` → `Turnstile.verify(params["cf-turnstile-response"], client_ip(conn))` → username limit → `Accounts.register_user(user_params)`.
- Failure re-renders form 422 with flash `"Security check failed. Please complete the verification and try again."`; no user created.
- Params nested `%{"user" => %{"username", "password", "password_confirmation"}}`; on success calls `UserAuth.log_in_user(user)` (session cookie).

### Mobile bypass (§6.6, §8)
- `/api/v1/auth/register` request is flat `{username, password, password_confirmation}` and sends **no** `cf-turnstile-response`. Do **not** call `Turnstile.verify/2` on mobile (or only if an explicit `turnstile_token` is supplied—current app never sends it). Keep IP + username rate limits active. Do not alter web controller/Turnstile behavior.
- Mobile login never involves Turnstile.

Terms on registration: see §2 above. Recommend deciding explicitly whether mobile registration calls `Accounts.accept_terms/2`; returning `termsAcceptedAt: null` matches §3.1 example but means custom-story creation will fail `terms_accepted` validation until accepted (no mobile endpoint exists).

---

## 5. Existing JSON helpers / error shapes / health

### ErrorJSON (`lib/language_app_web/controllers/error_json.ex`)
```elixir
def render(template, _assigns) do
  %{errors: %{detail: Phoenix.Controller.status_message_from_template(template)}}
end
```
- Wired in `config/config.exs` via `render_errors: [formats: [html: ErrorHTML, json: ErrorJSON], layout: false]`.
- This is the **legacy** `%{errors: %{detail: ...}}` shape, not the mobile `%{error: {code, message, fields?}}` envelope. Tests `test/language_app_web/controllers/error_json_test.exs` assert this shape. Do not break them; API controllers should build the mobile envelope themselves, and note that uncaught 404/500 through Phoenix `render_errors` would currently produce the legacy shape (may need API-specific fallback or custom `ErrorJSON` template handling without breaking the existing test).

### PracticeController JSON error helper (only existing API-ish JSON error shape)
`lib/language_app_web/controllers/practice_controller.ex` has private:
```elixir
defp json_error(conn, status, code, message, extra \\ %{}) do
  error = Map.merge(%{code: code, message: message}, extra)
  conn |> put_status(status) |> json(%{error: error})
end
```
No shared `mobile_json` module yet. Mobile envelope per §2.2:
`{"error": {"code": "snake_case", "message": "...", "fields": {field: [msg]}}}` (`fields` only for 422). Status/code mapping table in `docs/MOBILE_API.md` §2.2:
400 `invalid_request`/`invalid_json`, 401 `unauthorized`/`invalid_credentials`, 403 `forbidden`, 404 `not_found`, 413 `payload_too_large`, 422 `validation_error`, 429 `rate_limited`, 503 provider unavailable codes, 500 `internal_server_error`.

### `LanguageAppWeb.UserAuth` (`lib/language_app_web/user_auth.ex`)
- Session-cookie only: `log_in_user/3` (calls `Accounts.record_login(user)`, `generate_user_session_token/1`, `renew_session`, puts `:user_token` + `:live_socket_id`, redirects), `log_out_user/1` (deletes session token + broadcasts disconnect + `renew_session` + redirect), plugs `fetch_current_scope_for_user/2`, `require_authenticated_user/2`, `redirect_if_user_is_authenticated/2` (HTML redirects), LiveView `on_mount/4` hooks.
- Do not reuse this for bearer auth; mobile needs new plugs (e.g. `FetchMobileUser` optional bearer never halts; `RequireMobileUser` returns 401 JSON envelope and halts). Auth assigns convention: `:current_user`, `:current_scope` (`Accounts.scope_for_user/1`).
- `Scope` (`lib/language_app/accounts/scope.ex`): `Scope.for_user(user | nil)`, `Scope.user/1`.

### Health controllers
`lib/language_app_web/controllers/health_controller.ex` (`LanguageAppWeb.HealthController`):
- `GET /health` → `show/2`: text/plain `"ok"` 200 or `"unavailable"` 503, header `x-app-version`, checks `Repo.query("SELECT 1")`.
- `GET /ping` → `ping/2`: JSON `%{status: "ok", version: version}` 200, or `%{status: "unavailable", version: version}` 503.
Mounted at root in `:browser` scope in `lib/language_app_web/router.ex`. Router currently has **no `/api/v1` routes**; `pipeline :api` exists (`plug :accepts, ["json"]`) but is unused; `:browser` includes CSRF/session—do not use for `/api/v1`. Keep `/health`/`/ping` unchanged and order routes so `/api/v1` doesn't shadow them.

---

## 6. Test conventions / fixtures / rate-limit + auth testing

### Test support
- `test/support/conn_case.ex` (`LanguageAppWeb.ConnCase`):
  - `use LanguageAppWeb.ConnCase, async: false` for DB-connected tests (SQLite sandbox does not support async; `DataCase` doc says keep synchronous).
  - Setup: `DataCase.setup_sandbox(tags)`, **`LanguageApp.RateLimiter.reset()` and `reset_clock()` before each test and on exit**.
  - Imports `Plug.Conn`, `Phoenix.ConnTest`, `Phoenix.LiveViewTest`, `LanguageAppWeb.ConnCase`, `LanguageApp.Fixtures`, `use Oban.Testing`.
  - `log_in_user(conn, user)` generates a real session token via `Accounts.generate_user_session_token/1`, calls `init_test_session(%{})`, `put_session(:user_token, token)`. It does **not** itself set `current_user` assigns; browser pipeline plug does.
  - `register_and_log_in_user/1` returns `%{conn, user, scope}` using `Fixtures.user_fixture/0`.
- `test/support/data_case.ex` (`LanguageApp.DataCase`): sandbox, imports `Ecto`, `Ecto.Changeset`, `Ecto.Query`, `DataCase`, `Fixtures`, Oban.Testing; provides `errors_on/1` mapping changeset errors to string lists (handles `%{count}` interpolation).
- `test/support/fixtures.ex` (`LanguageApp.Fixtures`):
  - `user_fixture(attrs \\ %{})` merges defaults `%{username: "user_<unique_suffix>", password: "password1234"}` and calls `{:ok, user} = Accounts.register_user(attrs)` (atom or string attrs accepted; `Map.new(attrs)`). Unique suffix via `System.unique_integer([:positive])`.
  - `unique_suffix/0`; also story/dictionary fixtures (not needed for auth).
- `test/support/content_fixtures.ex`: content-focused; not auth.

### Accounts test examples (`test/language_app/accounts_test.exs`)
- Uses `use LanguageApp.DataCase`; `@password "password1234"`.
- Registration tests cover whitespace/case normalization, 150 credits, PBKDF2 prefix `$pbkdf2`, password virtual cleared, invalid username list `["ab", "has space", "bad-dash", "bad.dot", "中文名", 31 chars]`, password min/max (`"should be at least 8 character(s)"`, `"should be at most 128 character(s)"`), confirmation mismatch message, duplicate case-insensitive `"has already been taken"`, no persistence on failure.
- Session token tests: generate stores hash not raw (`byte_size(token_struct.token) == 32`, `token_struct.token == :crypto.hash(:sha256, Base.url_decode64!(token, padding: false))`); unknown/malformed (`"not-a-real-token"`, `nil`, `123`) → `nil`; delete revokes only one, idempotent; delete-all only that user; expiry by backdating `inserted_at` 15 days → nil, 13 days → valid; delete user cascades tokens.
- Add parallel tests for mobile token: context `"mobile_api"`, 30-day cutoff (e.g. 29d valid, 31d expired), invalid/malformed/nil → nil, `delete_mobile_token/1` does not revoke session tokens and vice versa, session verify rejects mobile token and vice versa.

### Web auth/rate-limit tests (`test/language_app_web/auth_flow_test.exs`)
- `use LanguageAppWeb.ConnCase, async: false`; aliases `Accounts`, `RateLimiter`.
- Deterministic clock helper:
  ```elixir
  defp set_now(ms), do: RateLimiter.set_clock(fn -> ms end)
  ```
- 429 pattern (register): loop limit (5) invalid posts → each 422, next valid post → `response(conn, 429)`, flash message, `get_resp_header(conn, "retry-after") |> List.first()` is binary (JSON tests should assert integer string regex `~r/^\d+$/`), then `RateLimiter.reset()` and next attempt succeeds; or advance clock by window+1 (`set_now(2_000_000 + 300_001)`) to show recovery. Username limit loop 3 then 4th 429 even with normalized case `"TARGET_NAME"`.
- Login IP limit: 10 posts across different unknown usernames then 11th 429; username limit 5 attempts then 6th 429; also `recycle()` between conns in loops where needed.
- Turnstile tests use local helper `put_turnstile(overrides)` mutating `Application.put_env(:language_app, :turnstile, ...)` with `on_exit` restoring previous env; default test config bypasses verify, and tests set `verify: true` + stub `http_client` to inspect request. For mobile bypass test, set `verify: true` (or stub `http_client` that raises/sends message) and assert mobile register still succeeds without calling Turnstile.
- `test/language_app/rate_limiter_test.exs` uses `use ExUnit.Case, async: false` and `start_supervised!({RateLimiter, name: server, table: table, clock: clock_fun, cleanup_interval_ms: 60_000})` with unique atom names and Agent clock. Good model for isolated unit tests, though for controller tests use the app-global server with `set_clock`/`reset`.
- `test/language_app_web/controllers/practice_controller_test.exs`: overrides app env `rate_limit: 1, rate_window_ms: 60_000` with `on_exit` restore, asserts `json_response(conn, 429)["error"]["code"] == "rate_limited"`, integer `retry_after_ms`, and `retry-after` header numeric. Pattern to copy for mobile login/register 429.
- For bearer-auth controller tests: build conn via `build_conn()` and `put_req_header(conn, "authorization", "Bearer #{raw_token}")` / `post(conn, ~p"/api/v1/...", %{...})`; `ConnCase` still resets limiter. Test missing/expired/revoked/malformed bearer → 401 envelope; `DELETE /auth/session` revokes only mobile token; reload/reconnect equivalent is simply issuing a new request with token (no session state). Also ensure mobile login creates `users_tokens` row with `context == "mobile_api"` and does not set `:user_token` session cookie (assert `get_session(conn, :user_token) == nil`).

### Other config/test notes
- Test DB SQLite: `config/test.exs` `LanguageApp.Repo` sandbox, `foreign_keys: :on`; FK errors don't report constraint name on SQLite—contexts validate existence explicitly (see `Settings.ensure_user_exists/2`, `CustomStories.ensure_user_exists/2`).
- `test/config_test` / `config/config.exs` has no rate-limiter config; web limits are module attributes in the controllers. If you want configurable mobile limits, either mirror attributes or add config (not required by spec).
- `mix precommit` required after changes per AGENTS; add ExUnit tests for every behavior and run relevant `mix test test/...`.

---

## Key risks / open decisions

1. **Mobile token hashing convention** must be internally consistent across build/verify/delete; §6.2 snippet differs from existing session convention (hashes base64 string vs raw bytes). Choose and test one.
2. **Terms acceptance on mobile registration**: no mobile accept-terms endpoint; auto-accept current terms on registration vs leave `termsAcceptedAt` null (spec §3.1 example vs §6.6 recommendation). Pick explicitly and test; affects custom story creation success.
3. **Rate-limit key namespace**: reusing web keys couples web and mobile budgets; prefixed mobile keys isolate them. Both preserve the numeric limits; document/test.
4. **Err envelope for framework-level 404/500**: existing `ErrorJSON` returns legacy shape; API must guarantee envelope for all API errors, possibly requiring API-specific error handling without breaking `ErrorJSONTest`/web.
5. **Never touch web session tokens**: mobile logout must delete only `context == "mobile_api"` rows; mobile auth must not read/write browser session cookie or call `UserAuth.log_in_user/3`.
6. **Turnstile bypass**: mobile register must not call `Turnstile.verify/2` for the current app (no token sent), while web registration remains protected. Keep IP+username limits before account creation.
