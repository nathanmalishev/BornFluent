# T5 — Practice API evidence (`/api/v1/practice/config`, `POST /practice/assess`, `GET /practice/attempts/:id`)

Scope: read-only research for spec `docs/MOBILE_API.md` §3.7, §3.9, §6.9.
No `/api/v1` routes/controllers exist in this checkout (`grep -rn "api/v1\|MobileAPI\|ContentIds" lib test` is empty). The only practice HTTP endpoint today is the web session endpoint.

---

## 1. Web controller: `lib/language_app_web/controllers/practice_controller.ex`

### Route / auth assumption
Router (`lib/language_app_web/router.ex:113-119`):
```elixir
scope "/", LanguageAppWeb do
  pipe_through [:practice_api, :require_authenticated_user]
  post "/practice/assess", PracticeController, :assess
end
```
Pipeline `:practice_api` (`router.ex:27-38`) = `accepts ["json", "html"]`, `fetch_session`, `fetch_live_flash`, `protect_from_forgery`, secure browser headers (`permissions-policy`), `fetch_current_scope_for_user`. `require_authenticated_user` redirects to `/users/log-in` on nil user before the controller runs.
Controller itself has a defensive branch:
```elixir
def assess(conn, params) when is_map(params) do
  user = conn.assigns[:current_user]
  cond do
    is_nil(user) -> json_error(conn, :unauthorized, "unauthenticated", "Please sign in to continue.")
    not Practice.assessment_enabled?() ->
      json_error(conn, :service_unavailable, "practice_unavailable",
        "Practice is not configured right now.")
    true -> handle_assess(conn, user, params)
  end
end
```
**Gotcha for mobile:** mobile auth is Bearer and must return `401` JSON envelope (`{"error":{"code":"unauthenticated",...}}`), not a redirect. Also mobile spec (§3.7) requires disabled assessment to be returned **after auth/basic field validation** with code **`assessment_unavailable`** (503) — the web controller currently checks `assessment_enabled?/0` *before* validating kind/target/audio and emits `practice_unavailable`. §6.9 explicitly says use `assessment_unavailable` for mobile.

### Constants / allowed MIME types
`@max_audio_bytes 8 * 1024 * 1024` (8 MiB = 8_388_608).
`@allowed_content_types` (MapSet):
`audio/webm`, `video/webm`, `audio/ogg`, `application/ogg`, `audio/mp4`, `video/mp4`, `audio/m4a`, `audio/x-m4a`, `audio/wav`, `audio/x-wav`, `audio/wave`, `audio/vnd.wave`, `audio/mpeg`, `audio/mp3`.
`@extension_by_type` maps each to fallback extension: webm→webm, ogg/application-ogg→ogg, mp4/m4a/x-m4a→m4a, wav variants→wav, mpeg/mp3→mp3.

### Validation order and logic (`handle_assess/3`)
```elixir
with {:ok, kind} <- validate_kind(params["kind"]),
     {:ok, target_id} <- validate_target_id(params["target_id"]),
     {:ok, kind, target} <- fetch_target(kind, target_id),
     {:ok, audio} <- validate_audio(params["audio"]),
     :ok <- check_rate_limit(user.id) do
  ...
  case kind do
    "word" -> Practice.assess_word(user, target, audio.bytes, audio.filename, audio.content_type, [])
    "sentence" -> Practice.assess_sentence(user, target, audio.bytes, audio.filename, audio.content_type, [])
  end
```
Order: kind → target_id parse → target lookup → audio validation → rate limit → assess. So target is validated before audio and rate limit; rate-limit hit only after target/audio pass.

- `validate_kind(kind) when kind in ["word", "sentence"] -> {:ok, kind}`; else `{:error, :unprocessable_entity, "unsupported_kind", "That practice mode is not supported."}` (422).
- `validate_target_id(nil)` → `{:error, 422, "missing_target", "Choose a practice item first."}`.
- `validate_target_id(value) when is_integer(value) and value > 0 -> {:ok, value}`.
- binary: `Integer.parse(String.trim(value))`; `{parsed, ""} when parsed > 0 -> {:ok, parsed}`; everything else (including non-integer, 0, negative) → `{:error, :not_found, "target_not_found", "Practice item not found."}` (404).
- Fetch:
  - `fetch_target("word", id)` → `Practice.get_practice_word(id)` else 404 `target_not_found`.
  - `fetch_target("sentence", id)` → `Practice.get_practice_sentence(id)` else 404 `target_not_found`.
- **Mobile differs:** `target_id` is the **mobile ID**, must translate to DB `DictionaryEntry`/`Sentence` (§4); unknown → **422** `validation_error` envelope with `fields: {target_id: ["does not exist"]}` (mock + spec). Existing web uses 404 `target_not_found`. Mobile must not pass mobile IDs straight to `Practice.get_practice_*` (which expect DB integer PKs).
- Words: `get_practice_word/1` is just `Repo.get(DictionaryEntry, id)` (any entry); sentences: `get_practice_sentence/1` only published non-custom stories (see §2).

`validate_audio/1`:
```elixir
defp validate_audio(%Plug.Upload{path: path} = upload) when is_binary(path) do
  content_type = normalize_content_type(upload.content_type) # split ";" -> hd -> trim -> downcase
  cond do
    not MapSet.member?(@allowed_content_types, content_type) ->
      {:error, :unprocessable_entity, "unsupported_audio_type",
       "That audio format isn't supported — try recording again."}
    true ->
      read_result = File.read(path)
      _ = Plug.Upload.delete(upload)
      case read_result do
        {:ok, bytes} ->
          cond do
            byte_size(bytes) == 0 -> {:error, 422, "invalid_audio", "That recording was empty — please record again."}
            byte_size(bytes) > @max_audio_bytes -> {:error, 422, "audio_too_large", "That recording is too large — keep it under 8 MB."}
            true ->
              filename = normalized_filename(upload.filename, content_type)
              {:ok, %{bytes: bytes, filename: filename, content_type: content_type}}
          end
        {:error, _} -> {:error, 422, "invalid_audio", "That recording could not be read — please record again."}
      end
  end
end
defp validate_audio(_other), do: {:error, 422, "missing_audio", "Please record audio before submitting."}
```
- `normalized_filename/2`: trim filename; if empty/nil, fallback `"recording.#{extension}"` using `@extension_by_type` (default `"webm"`).
- Content type is normalized before being passed to `Practice.assess_*` (so `"audio/webm;codecs=opus"` becomes `"audio/webm"`).
- Upload temp file is read then deleted (`Plug.Upload.delete/1`); no audio persisted to storage.
- **Mobile status nuance:** spec says missing/oversized → 422/413 envelopes; mock returns 422 validation for size >8MB and 413 `payload_too_large` only when raw multipart body >16MiB (`MULTIPART_BODY_LIMIT`). Web returns 422 for >8MB. Consider matching spec/mock field validation (`fields: {audio: [...]}`) if contract expectations tighten; contract test only exercises valid small audio.

### Rate limit
```elixir
defp check_rate_limit(user_id) do
  case RateLimiter.hit({:practice_assess, user_id}, Practice.rate_limit(), Practice.rate_window_ms()) do
    :ok -> :ok
    {:limited, retry_after_ms} -> {:error, :rate_limited, retry_after_ms}
  end
end
```
- Key: **`{:practice_assess, user_id}`**. Defaults: 30 requests / 600_000 ms (10 min), configurable under `config :language_app, LanguageApp.Practice` (`rate_limit`, `rate_window_ms`).
- On limited:
```elixir
{:error, :rate_limited, retry_after_ms} ->
  conn
  |> put_resp_header("retry-after", Integer.to_string(div(retry_after_ms + 999, 1000)))
  |> json_error(:too_many_requests, "rate_limited",
       "Too many attempts — take a breath and try again in a few seconds.",
       %{retry_after_ms: retry_after_ms})
```
Body: `{"error":{"code":"rate_limited","message":"...","retry_after_ms":<int>}}`, status 429, plus HTTP `retry-after` seconds header (ceil).
- `RateLimiter` ETS/GenServer (`lib/language_app/rate_limiter.ex`); `hit/4` fixed window; `reset/1`, `set_clock/2`, `reset_clock/1` available.

### Success response
```elixir
case result do
  {:ok, payload} ->
    payload =
      if dev_or_test?() do
        Map.put(payload, :test_mode, payload[:test?] == true)
      else
        payload
      end
    conn |> put_status(:ok) |> json(payload)
  {:error, reason} -> error_response(conn, reason)
end
```
`dev_or_test?/0` checks `Mix.env() in [:dev, :test]`. Web returns the `assess_*` payload **flat** (not wrapped in `{attempt_id, result}`). Mobile must wrap `{"attempt_id": id, "result": ...}` per §3.7 and use `Practice.result_for_attempt(attempt)` for the `result` (includes `chart`, sentence `characters`; web `assess_*` payload lacks `chart`, and words lack `dictionary_entry_id`).

### Error mapping (`error_response/2`, `map_provider_error/2`)
```elixir
:busy -> 503 "practice_busy" "Practice is busy right now — please try again in a moment."
:invalid_target -> 404 "target_not_found" "Practice item not found."
:invalid_user -> 401 "unauthenticated" "Please sign in to continue."
{:toneperfect, :not_configured} -> 503 "practice_unavailable" "Practice is not configured right now."
{:toneperfect, reason, _details} -> map_provider_error(conn, reason)
{:toneperfect, reason} -> map_provider_error(conn, reason)
_other -> 422 "assessment_failed" "Assessment could not be completed — please try again."
```
`map_provider_error`:
- reason in `[:invalid_audio, :missing_audio, :invalid_content_type]` → 422 `"invalid_audio"` "That recording could not be processed — please record again."
- reason in `[:invalid_reference, :invalid_language, :invalid_request, :different_content]` → 422 `"invalid_reference"` "This practice item could not be processed."
- `[:rate_limit]` → 429 `"rate_limited"` (message same as rate limiter, no `retry_after_ms` extra here)
- any other reason → 503 `"practice_unavailable"` "Practice is temporarily unavailable — please try again."
No provider details/keys/status leaked. Note: `different_content` / `incomplete_reading` provider errors are actually converted inside `Practice.assess_*` into a **200** unassessable payload (see §2), so they don't reach `map_provider_error` in practice; the mapping exists defensively.
All JSON errors are:
```elixir
defp json_error(conn, status, code, message, extra \\ %{}) do
  error = Map.merge(%{code: code, message: message}, extra)
  conn |> put_status(status) |> json(%{error: error})
end
```
(atom keys encode to strings; envelope `{"error":{"code","message", optional extra}}`).

Mobile spec/mock additionally expects `422 validation_error` with `fields` for bad multipart/kind/target/audio; web has no `validation_error` envelope.

---

## 2. Context: `lib/language_app/practice.ex`

### `assessment_enabled?/0` (lines ~524-543)
```elixir
def assessment_enabled? do
  if Application.get_env(:language_app, :practice_enabled, true) == false do
    false
  else
    adapter = Assessment.adapter([])
    api_key = Assessment.config()[:api_key] || System.get_env("TONEPERFECT_API_KEY")
    cond do
      adapter == LanguageApp.Practice.Assessment.Fake -> true
      is_binary(api_key) and String.trim(api_key) != "" -> true
      true -> false
    end
  end
end
```
- `config :language_app, :practice_enabled, true` in `config/config.exs`; runtime env `PRACTICE_ENABLED=false/0/no/off` sets it false (`config/runtime.exs:120-132`).
- `config :language_app, LanguageApp.Practice.Assessment, adapter: Fake` in `config/test.exs`, so in tests assessment is **enabled by default** (adapter Fake). To test disabled: override Assessment config to `adapter: Assessment.TonePerfect, api_key: nil` **and** `System.delete_env("TONEPERFECT_API_KEY")` (see existing test setup), or set `:practice_enabled` false. Restore both on exit.
- Runtime key injection in `config/runtime.exs:92-107` from `TONEPERFECT_API_KEY`; base URL override `TONEPERFECT_BASE_URL`.

### Config / rate helpers
- `config/0` → `Application.get_env(:language_app, __MODULE__, [])`.
- `rate_limit/0` → integer > 0 from config or default **30**.
- `rate_window_ms/0` → integer > 0 or default **600_000**.
- `config/config.exs:92-95` sets `rate_limit: 30, rate_window_ms: 600_000, max_concurrency: 2`.

### `assess_word/6` and `assess_sentence/6`
```elixir
@spec assess_word(integer() | map() | nil, DictionaryEntry.t(), binary(),
                  String.t() | nil, String.t() | nil, keyword()) :: {:ok, map()} | {:error, term()}
def assess_word(user, entry, audio, filename, content_type, opts \\ []) when is_binary(audio) do
  assess_target(user, "word", entry, audio, filename, content_type, opts)
end

@spec assess_sentence(integer() | map() | nil, Sentence.t(), binary(),
                      String.t() | nil, String.t() | nil, keyword()) :: {:ok, map()} | {:error, term()}
def assess_sentence(user, sentence, audio, filename, content_type, opts \\ []) when is_binary(audio) do
  assess_target(user, "sentence", sentence, audio, filename, content_type, opts)
end
```
- `user` can be `%User{id: id}`, integer id, or nil; `start_attempt` returns `{:error, :invalid_user}` when no integer id.
- `entry`/`sentence` must be `%DictionaryEntry{}`/`%Sentence{}` (or map with required fields); invalid target → `{:error, :invalid_target}` (web maps 404).
- Side effects: creates a pending `practice_attempts` row first (`start_attempt/4`), calls adapter behind concurrency gate, finishes attempt + inserts `practice_syllable_results` in a transaction, emits telemetry. On provider error the pending attempt row **remains** (unfinished). On `assess_word`/`assess_sentence` success it returns `{:ok, payload}` from `finalize_normalized`:
  - `payload = build_payload(finished, policy)` then for sentences `attach_attempt_sentence_characters` adds `:characters` (or `characters: []` + `alignment_error: true`). Words do not get `characters`.
  - **Payload from assess_* lacks `:chart`.** It includes `attempt_id`, `kind`, `sentence_id` (DB id or nil), `text`, `assessable`, `assessable?`, `reason`, `message`, `scores`, `syllables`, `sandhi_notes`, `notes`, `summary`, `provider`, `engine_route`, `model_version`, `duration_ms`, `credits`, `latency_ms`, `test?`, `is_test` (see `build_payload/2` lines ~1072-1098).
  - `build_payload` does **not** include `dictionary_entry_id`. For mobile word responses, add it from `attempt.dictionary_entry_id` translated to mobile ID (or omit optional field within app tolerance; spec prefers setting it).
  - `sentence_id` in payload is the DB `Attempt.sentence_id`; translate to mobile sentence ID at the API boundary.
- `assess_target/7` concurrency:
```elixir
case Concurrency.acquire() do
  :ok -> try do Assessment.assess(audio, attempt.text, adapter_opts) after Concurrency.release() end
  :busy -> {:error, :busy}
end
```
`{:error, :busy}` → web maps 503 `practice_busy`.
- Provider error handling in `assess_target`:
```elixir
{:error, {:toneperfect, reason, details}}
when reason in [:different_content, :incomplete_reading] ->
  normalized = unassessable_normalized(attempt, reason, details, elapsed_ms)
  finalize_normalized(attempt, normalized, target, kind, opts, elapsed_ms) # => {:ok, payload} with assessable:false, 200

{:error, {:toneperfect, reason, details} = error} ->
  log_assessment_failure(attempt, reason, details); emit_assess_failure_telemetry(...); {:error, error}
{:error, reason} -> ...; {:error, reason}
```
So `different_content`/`incomplete_reading` are **HTTP 200 unassessable results**, not errors. `unassessable_normalized` sets all 7 scores nil, `syllables: []`, `credits: 0`, `reason: Atom.to_string(reason)`.
- `assess_target` adapter opts: `idempotency_key: attempt.idempotency_key`, `task: attempt.task` (`"isolated_word"`/`"connected_speech"`), `filename: filename || "recording.webm"`, `content_type: content_type || "audio/webm"`, optional `:pinyin` for words if valid numbered pinyin matching Hanzi count, `:test_outcome` from opts or dev/test env `TONEPERFECT_TEST_OUTCOME` (blank ignored).
- Test `Fake` records `opts[:filename]` and `opts[:content_type]`; existing test asserts content type stripped of codec params (`"audio/webm;codecs=opus"` → `"audio/webm"`).

### `get_attempt/2` and ownership (lines ~405-413)
```elixir
def get_attempt(user_id, id) when is_integer(user_id) and is_integer(id) do
  Attempt
  |> where([a], a.id == ^id and a.user_id == ^user_id)
  |> preload(syllable_results: ^from(s in SyllableResult, order_by: s.index))
  |> Repo.one()
end
def get_attempt(_, _), do: nil
```
- Returns `nil` for missing, non-integer, or other-user attempts. API route param must be parsed to positive integer first (otherwise nil → 404). Mock returns `404 attempt_not_found "Practice attempt not found."`; spec says 404/403 envelope.
- `list_attempts/2` also scoped by user_id.

### `result_for_attempt/1` (default opts `[]`) (lines ~625-653)
```elixir
def result_for_attempt(%Attempt{} = attempt, opts \\ []) do
  attempt = ensure_syllables_loaded(attempt)
  syllable_results = attempt.syllable_results || []
  normalized = normalized_from_attempt(attempt, syllable_results)
  surface = surface_from_attempt_syllables(syllable_results, attempt)
  policy =
    if surface == [] and normalized.syllables != [] do
      Policy.evaluate(normalized, [])
    else
      Policy.evaluate(normalized, surface)
    end
  payload =
    attempt
    |> build_payload(policy)
    |> Map.put(:chart, chart_payload_for(attempt, policy, opts))
  if attempt.kind == "sentence" do
    case sentence_for_attempt(attempt) do
      %Sentence{} = sentence -> attach_sentence_characters(payload, sentence, policy)
      _ -> Map.put(payload, :characters, [])
    end
  else
    payload
  end
end
```
- Keys returned: all `build_payload` keys above **plus `:chart`**, and for `"sentence"` kind `:characters` (or empty list; may include `:alignment_error`). `build_payload` keys: `attempt_id, kind, sentence_id, text, assessable, assessable?, reason, message, scores, syllables, sandhi_notes, notes, summary, provider, engine_route, model_version, duration_ms, credits, latency_ms, test?, is_test`. **No `dictionary_entry_id` key** — API must add mobile dict ID for word attempts from `attempt.dictionary_entry_id`.
- `sentence_id` is DB sentence ID (nil for words) — API must translate to mobile ID.
- `opts` supports `tone_colors: true/false` (passed to `ChartPayload.build`; default true). Web PracticeLive passes `tone_colors: socket.assigns.settings.tone_colors == true`.
- `chart` shape from `ChartPayload.build/4` (`lib/language_app/practice/chart_payload.ex`): `%{duration_ms, spans: [%{index, hanzi, citation_tone, surface_tone, expected_tone, heard_tone, policy_outcome, start_ms, end_ms, accept_set, approximate?}], expected, y_range, reference, tone_colors}`. Chart includes `attempt_id` only when added by `PracticeLive.chart_payload_for/2` (`Map.put(:chart, :attempt_id)`); `ChartPayload.build` itself does not add `attempt_id`.
- For an unassessable attempt, `result_for_attempt` still works: `assessable: false`, `reason`, `message` from `Policy.unassessable_copy/1`, scores nil, syllables `[]`, chart with empty spans. `Policy.unassessable_copy` messages (`lib/language_app/practice/policy.ex:178-207`): `no_speech`/`no_audio` → "We didn't hear anything — check your mic and try again."; `too_short`; `too_long`; `different_content`; `incomplete_reading`; `content_mismatch_suspected`; `unsupported_phonetic_symbols`; default "We couldn't assess that recording — please try again."
- `ensure_syllables_loaded/1` handles NotLoaded/nil by preloading ordered `syllable_results`; `get_attempt/2` already preloads.
- JSON encoding: payload uses atom keys; `Jason.encode` converts to string keys. `test?`/`is_test` booleans present; web controller injects `test_mode` only in dev/test (not part of context payload). Spec §3.9 lists `test?`/`is_test` (and mentions `test_mode` in web test).

### Attempt schema (`lib/language_app/practice/attempt.ex`) + migration
`priv/repo/migrations/20261218060047_create_practice_tables.exs`:
- `practice_attempts`: `user_id` (ref users, delete_all, not null), `kind` string not null, `dictionary_entry_id` (ref dictionary_entries, nilify_all), `sentence_id` (ref sentences, nilify_all), `text` text, `pinyin` text, `task` string, `provider` string not null default `"toneperfect"`, `provider_request_id`, `model_version`, `engine_route`, `idempotency_key`, `is_test` boolean not null default false, `assessable` boolean, `reason` string, `warnings` text default "[]", `scores` text default "{}", `duration_ms` integer, `credits` integer, `latency_ms` integer, `raw_result` text default "{}", `actual_contour` text, `timestamps(type: :utc_datetime)`. Indexes on `[:user_id, :inserted_at]`, `[:kind, :dictionary_entry_id]`, `[:kind, :sentence_id]`.
- `practice_syllable_results`: `attempt_id` (delete_all, not null), `index` integer not null, `hanzi`, `citation_pinyin`, `surface_pinyin`, `expected_tone`, `heard_tone`, `accept_set` text default "[]", `rule_fired`, `tone_score` float, `tone_decision`, `tone_confidence`, `alternatives` text default "[]", `initial_expected/heard/score/decision`, `final_expected/heard/score/decision`, `policy_outcome`, `start_ms`, `end_ms`; unique index `[:attempt_id, :index]`.
- `practice_reference_contours`: `target_kind`, `target_key`, text/pinyin/voice/audio_storage_key/duration_ms/syllables/contour, timestamps; unique `[:target_kind, :target_key]`.
Schema fields mirror columns; `warnings`, `scores`, `raw_result`, `actual_contour` use `LanguageApp.Ecto.JSON` (maps load with string keys). Associations: `belongs_to :user`, `:dictionary_entry`, `:sentence`, `has_many :syllable_results`. `dictionary_entry_id`/`sentence_id` are set programmatically by context, not castable.
- `Attempt.create_changeset` requires `[:user_id, :kind, :text, :provider, :idempotency_key]`, kind in `word|sentence`, text 1..2000.
- `start_attempt/4` derives text/pinyin/task: words `simplified`/`pinyin` + `"isolated_word"`; sentences `zh_text`/`pinyin` + `"connected_speech"`; fresh UUID idempotency key unless provided.
- `finish_attempt/4` transaction updates attempt scores/provider/etc. and inserts syllable results, preloads ordered syllables.

### Concurrency gate (`lib/language_app/practice/concurrency.ex`)
- GenServer, default max **2** (`@default_max 2`); `configured_max` reads `Application.get_env(:language_app, Concurrency, []) ++ Application.get_env(:language_app, Practice, [])`, keys `:max` or `:max_concurrency`.
- `acquire/1` returns `:ok` or `:busy` (fast fail), monitors caller pid and auto-releases on DOWN; `release/1` idempotent; `active_count/1`, `max/1`, `reset/1`.
- Existing controller test fills gate with two `Concurrency.acquire()` calls (same test process) then asserts 503 `practice_busy`; `on_exit(fn -> Concurrency.reset() end)`.

### Provider errors / adapter boundary
`lib/language_app/practice/assessment.ex`:
- `adapter/1` resolution: `opts[:adapter]` → `Application.get_env(:language_app, LanguageApp.Practice.Assessment, [])[:adapter]` → `TonePerfect`.
- `assess/3` → `adapter(opts).assess(audio_binary, text, opts)`.
- Result contract: `{:ok, %{provider, request_id, model_version, engine_route, assessable?, reason, warnings, duration_ms, credits, latency_ms, test?, scores: %{overall, pronunciation, initial, final, tone, fluency, integrity}, syllables, raw}}` or `{:error, {:toneperfect, reason}}` / `{:error, {:toneperfect, reason, %{status, code, message}}}`.
`lib/language_app/practice/assessment/tone_perfect.ex` error classification (`classify/2`, lines ~365-405):
- code → reason: `"invalid_api_key" -> :invalid_api_key`, `"subscription_required"`, `"subscription_past_due"`, `"insufficient_credits"`, `"idempotency_conflict"`, `"request_pending"`, `"idempotency_expired"`, `"upload_too_large"`, `"invalid_content_type"`, `"invalid_audio"`, `"invalid_reference"`, `"invalid_language"`, `"missing_audio"`, `"different_content"`, `"rate_limit"`, `"account_busy"`, `"free_capacity"`, `"engine_unavailable"`, `"gateway_busy"`, `"decoder_busy"`.
- status fallbacks: 401 `:invalid_api_key`, 402 `:payment_required`, 409 `:conflict`, 413 `:upload_too_large`, 415 `:invalid_content_type`, 422 `:invalid_request`, 429 `:rate_limit`, 504 `:timeout`, >=500 `:server_error`, else `:http_error`.
- Transport: timeout → `{:error, {:toneperfect, :timeout}}`; other → `{:error, {:toneperfect, :network_error, %{reason: ...}}}`.
- Missing key (`api_key`/env absent) → `{:error, {:toneperfect, :not_configured}}` without request.
- `Practice.log_assessment_failure` logs provider error safely (status/code/reason/attempt_id/request_id; never audio/key). Web controller maps non-listed errors to 503 `practice_unavailable`.
- Mobile spec says provider failures mapped like web (`429`, `503`, `502`, etc.) with safe JSON envelope, no secrets; disabled uses `assessment_unavailable`.

### Test adapter (`lib/language_app/practice/assessment/fake.ex`) — **not Mox**
- `mix.exs` has `{:mox, "~> 1.3", only: :test}` but there is **no `test/support/mox.ex` and no `Mox.defmock` anywhere** for practice. Adapter is a real in-memory Agent module selected by `config/test.exs`:
```elixir
config :language_app, LanguageApp.Practice.Assessment,
  adapter: LanguageApp.Practice.Assessment.Fake
```
- Start per test: `start_supervised!(Fake)`, then `Fake.reset()` (existing controller setup). `Fake.child_spec/1` id `Fake`; `start_link/1`; Agent name defaults `LanguageApp.Practice.Assessment.Fake`.
- `Fake.set(assess: ...)` accepts a list consumed in order, 3-arity fun `(audio, text, opts)`, 2-arity fun `(text, opts)`, single result/error map/tuple. `Fake.calls/0` returns oldest-first `%{audio: binary, text: string, opts: keyword}`. `Fake.reset/0` clears script/calls if running.
- Named fixtures: `Fake.fixture(:nihao | :bushi | :sentence_nihao | :uncertain | :review | :unassessable)`; `fixtures/0`; `Fake.error_fixture(:insufficient_credits | :rate_limit | :engine_unavailable | :invalid_audio | :not_configured)`. Unknown fixture raises.
- Default when no script/running: `default_result(text, opts)` maps trimmed text: `"你好"` → `:nihao`, `"不是"` → `:bushi`, `"你好，世界！"` or `"你好世界。"` → `:sentence_nihao`, anything else → deterministic generic result (one syllable per Han char, score 80, `no_correction`).
- `defaults/0` (used by `normalize_result` to fill keys missing from scripted maps): `provider: "fake"`, `request_id: "fake-request"`, `model_version: "fake-v1"`, `engine_route: "fake"`, `assessable?: true`, `credits: 0`, `test?: true`, scores all 7 keys, `raw: %{}`. Named fixtures instead go through `result/4` (`fake.ex:601-625`): `provider: "toneperfect"`, `model_version: "fake-2026-01"`, `engine_route: "primary"`, `credits: 1`, `test?: true`, `duration_ms: 1000`, `request_id: "fake-nihao"` etc. (`:unassessable` overrides `credits: 0`). `normalize_result` merges defaults with scripted map and merges scores with default keys.
- `:nihao` fixture: 你 expected 3 heard 2 score 93 (`agrees_with_prompt: false`, alternatives), 好 expected 3 heard 3 score 90. Policy yields `你` `accepted_variant` / `好` `exact`, overall 86, tone 88 (per controller test).
- `:sentence_nihao`: four Hanzi "你好，世界！" fluency 89, tone 86, 4 syllables; controller test asserts `characters` length 4 with grapheme indices `[0,1,3,4]`, token surfaces `["你好","你好","世界","世界"]`, token positions `[0,0,1,1]`.
- `:unassessable`: `assessable?: false`, `reason: "no_speech"`, nil scores.

---

## 3. Existing web serialization + controller tests

### Web LiveView usage (`lib/language_app_web/live/practice_live.ex`)
- On mount: `assessment_enabled?: Practice.assessment_enabled?()`.
- `assessment_ready` event:
```elixir
with id when is_integer(id) <- parse_int(attempt_id),
     %Attempt{} = attempt <- Practice.get_attempt(user.id, id),
     true <- attempt_matches_item?(attempt, socket.assigns.mode, socket.assigns.current_item) do
  result = Practice.result_for_attempt(attempt, tone_colors: socket.assigns.settings.tone_colors == true)
  chart_payload = chart_payload_for(result, attempt) # Map.put(:chart || %{}, :attempt_id, attempt.id)
  ...
```
- `attempt_matches_item?/3` checks word attempts `dictionary_entry_id == item.id` vs `"words"`, sentence attempts `sentence_id == item.id` vs `"sentences"`. On restore it uses `get_attempt(user.id, id)` and verifies match. This is the ownership/matching pattern for `GET /practice/attempts/:id` (mobile must also verify attempt kind/target? spec only says owned by current user; app validates result IDs itself).
- Web `PracticeLive` does not send attempt JSON directly over HTTP; the recorder hook posts multipart to `/practice/assess` (see `test/language_app_web/live/practice_live_test.exs:158`: `#practice-recorder[phx-hook='PitchRecorder'][phx-update='ignore'][data-kind='word'][data-target-id='<db id>'][data-max-duration-ms='15000'][data-assess-url='/practice/assess']`), then LiveView rebuilds via `result_for_attempt` when it receives `assessment_ready` with `attempt_id`.

### Test file: `test/language_app_web/controllers/practice_controller_test.exs`
Test setup/patterns to reuse:
```elixir
use LanguageAppWeb.ConnCase, async: false
import ExUnit.CaptureLog
alias LanguageApp.Practice
alias LanguageApp.Practice.{Assessment, Concurrency}
alias LanguageApp.Practice.Assessment.Fake
alias LanguageApp.Repo
alias LanguageApp.Storage.Local

setup %{conn: conn} do
  tmp_dir = Path.join(System.tmp_dir!(), "practice-controller-test-#{System.unique_integer([:positive])}")
  File.mkdir_p!(tmp_dir)
  on_exit(fn -> File.rm_rf(tmp_dir) end)
  start_supervised!(Fake)
  Fake.reset()
  %{conn: conn, tmp_dir: tmp_dir}
end
```
Upload helper: builds real temp file and `%Plug.Upload{}`:
```elixir
defp upload(tmp_dir, content \\ "fake-audio-bytes", filename \\ "nihao.webm", content_type \\ "audio/webm") do
  path = Path.join(tmp_dir, "upload-#{System.unique_integer([:positive])}")
  if is_binary(filename) do
    extension = Path.extname(filename)
    path = path <> extension
    File.write!(path, content)
    %Plug.Upload{path: path, filename: filename, content_type: content_type}
  else
    File.write!(path, content)
    %Plug.Upload{path: path, filename: filename, content_type: content_type}
  end
end
```
Params are passed directly as a map (`"audio" => %Plug.Upload{}`, `"kind" => "word"`, `"target_id" => Integer.to_string(entry.id)`), not via a raw multipart body. This works with Phoenix ConnTest because `post/3` passes the map to controller; no multipart parser involved in these tests. For true `/api/v1` multipart tests, either keep `%Plug.Upload{}` in params (Plug test convention) or build a multipart body with boundary; the controller only expects `params["audio"]` to be `%Plug.Upload{path, filename, content_type}` (which Phoenix multipart parser produces).
- Auth: web tests use `setup :register_and_log_in_user` (session token) or `register_and_log_in_user/1`; controller expects `conn.assigns[:current_user]`. API tests need Bearer auth plug/helper (none exists yet).
- Fixtures: `word_entry(attrs)` wraps `dictionary_entry_fixture` with `simplified: "你好", pinyin: "nǐ hǎo", definitions: ["hello"], hsk_level: 1`. `sentence_fixture_for_practice/1` creates published HSK1 story → chapter → sentence `"你好，世界！"` + 2 tokens (`"你好"` char 0-2, `"世界"` char 3-5, with positions/pinyin/ms ranges), then returns `Practice.get_practice_sentence(sentence.id)`.
- Validation tests assert: missing audio → 422 `missing_audio`; unsupported type `application/pdf` → 422 `unsupported_audio_type`; 8MiB+1 → 422 `audio_too_large`; missing target → 422 `missing_target`; unknown `"999999"` and non-integer `"abc"` → 404 `target_not_found`; draft/custom/unknown sentence → 404 `target_not_found`; kind `"paragraph"` → 422 `unsupported_kind`; no `Attempt` rows inserted on validation failure.
- Success tests assert: 200 payload `attempt_id` integer, `assessable == true`, `kind`, `text`, scores, syllables fields (`index`, `hanzi`, `citation_pinyin`, `surface_pinyin`, `policy_outcome`, `copy`), `sandhi_notes`, `test_mode == true`, no `"audio"` key, no audio bytes in inspect; attempt persisted with `provider_request_id == "fake-nihao"`, syllable results; `Fake.calls()` shows audio/text/opts (`filename: "nihao.webm"`, `content_type: "audio/webm"` after stripping `;codecs=opus`, `task: "isolated_word"`, `idempotency_key: attempt.idempotency_key`); no files added to `Local.root()` and upload temp file deleted.
- Accept header `application/json` accepted.
- Telemetry test attaches to `[:language_app, :practice, :assess]`; expects measurements `status: "assessable", credits: 1, test?: true` and metadata `provider: "toneperfect", kind: "word", engine_route: "primary"`, integer `attempt_id`; asserts telemetry contains neither audio bytes nor `"tp_test"` key.
- Provider error test: `Fake.set(assess: [Fake.error_fixture(:insufficient_credits)])` → 503 `practice_unavailable`, body does not contain `"toneperfect"`, `"insufficient_credits"`, `"tp_test"`; logs contain `"practice assessment error"` and `"status=402"` but not key. `Fake.error_fixture(:invalid_audio)` → 422 `invalid_audio`.
- Rate limit test overrides:
```elixir
original = Application.get_env(:language_app, Practice)
on_exit(fn -> Application.put_env(:language_app, Practice, original) end)
Application.put_env(:language_app, Practice, Keyword.merge(original || [], rate_limit: 1, rate_window_ms: 60_000))
```
then first request 200, second same user (recycled conn + `log_in_user(user)`) 429 `rate_limited`, integer `retry_after_ms > 0`, `retry-after` header digits.
- Busy test: `Concurrency.reset()`, two `Concurrency.acquire()` (same process), request → 503 `practice_busy`; reset → next user 200.
- Disabled test: saves `Application.get_env(:language_app, Assessment)` and `System.get_env("TONEPERFECT_API_KEY")`; sets `Assessment` config `Keyword.merge(original, adapter: Assessment.TonePerfect, api_key: nil)` and deletes env var; expects 503 `practice_unavailable` (web). For mobile expect `assessment_unavailable`.
- Sentence test: `Fake.set` not needed (default sentence fixture); `assess` returns payload with `sentence_id == sentence.id` (DB ID!), `characters`, `sandhi_notes`, no `audio`, `test_mode: true`; `Fake` call `task: "connected_speech"`, no `:pinyin` key in opts. NOTE: because web payload's `sentence_id` is DB ID, mobile API must replace with translated mobile ID.
- Sentence unassessable tests: provider `{:error, {:toneperfect, :different_content, %{status: 422, ...}}}` → 200 `assessable: false`, `reason: "different_content"`, message includes `"different text"`, all scores nil; and scripted map `%{assessable?: false, reason: "incomplete_reading", scores: ...nil}` → 200 message includes `"whole text"`.

Let me verify Fake fixture provider/credits quickly before writing final (we can read lines 260-450). Also `test/language_app/practice/practice_test.exs` perhaps useful for result_for_attempt expectations. But task asks specific evidence; add quick check.

---

## 4. Mobile contract test + mock

### `/Users/nathan/coding/language_device/app/src/lib/api.contract.test.ts:195-220`
```ts
it('practice: config + disabled assess', async () => {
  const config = await api.practiceConfig();
  expect(typeof config.enabled).toBe('boolean');
  const catalog = await api.catalog();
  const wordTargetId = catalog.stories[0].chapters[0].sentences[0].tokens
    .find((t: any) => t.dictionaryEntryId)?.dictionaryEntryId;
  expect(wordTargetId).toBeTruthy();
  const form = new FormData();
  form.append('kind', 'word');
  form.append('target_id', String(wordTargetId));
  form.append('audio', new Blob([new Uint8Array([1, 2, 3])], { type: 'audio/webm' }), 'test.webm');
  const res = await fetch(apiUrl('/api/v1/practice/assess'), {
    method: 'POST',
    headers: { Authorization: `Bearer ${token}` },
    body: form,
  });
  if (![200, 503].includes(res.status)) {
    throw new Error(`unexpected ${res.status}: ${await res.text()}`);
  }
  if (res.status === 503) {
    const body = await res.json();
    expect(body.error.code).toBe('assessment_unavailable');
  }
});
```
- Multipart field names: `kind`, `target_id`, `audio` (audio filename `test.webm`, Blob type `audio/webm`). Header only `Authorization: Bearer <token>` (no explicit Content-Type; fetch sets multipart boundary).
- `wordTargetId` comes from `catalog` token `dictionaryEntryId`, i.e. **mobile dictionary ID**, not DB ID. Requires §4 translation.
- Test accepts 200 (assessment enabled) or 503 with exact code `assessment_unavailable`. Any 401/404/422/500 fails contract. Status 503 body must be JSON with `error.code === 'assessment_unavailable'` (mock message: `"Speaking assessment is not configured."`).
- `practiceConfig()` (`api.ts:294-296`) calls `GET /api/v1/practice/config` with `{auth: false}` and expects `{enabled: boolean}`.
- `assessPractice` (`api.ts:297-306`) appends `kind`, `target_id` (`String(input.targetId)`), `audio` (`input.filename || 'recording.webm'`) to FormData and `request<{attempt_id: number; result: any}>` with Bearer auth.
- `practiceAttempt(id)` (`api.ts:307-309`) calls `GET /api/v1/practice/attempts/${id}` with default Bearer auth, expects `{attempt_id, result}`.
- `ApiError` parsing (`api.ts:118-126`): error envelope expected as `{error: {code, message, fields?}}`; `e.fields` surfaced.

### Mock `/Users/nathan/coding/language_device/api-mock/src/app.mjs:1271-1344`
- Constants: `MULTIPART_BODY_LIMIT = 16 * 1024 * 1024`, `MAX_AUDIO_BYTES = 8 * 1024 * 1024`.
- `GET /api/v1/practice/config` (no auth): `200 {"enabled": false}`.
- `POST /api/v1/practice/assess`:
  1. `requireAuth(req, res)` (Bearer) else 401.
  2. `content-type` must start with `multipart/form-data` (case-insensitive) else 422 `validation_error` `fields: {body: ['must be multipart/form-data']}`.
  3. Read raw body up to 16MiB; if too large → **413** `payload_too_large` "Multipart body is too large."
  4. Parse via `new Request(...).formData()`; parse failure → **400** `invalid_multipart` "Could not parse multipart form data."
  5. `kind = form.get('kind')` trimmed; must be `'word'` or `'sentence'` else 422 `validation_error` `{kind: ['must be word or sentence']}`.
  6. `target_id` must be strict integer string > 0 else 422 `validation_error` `{target_id: ['must be a valid target id']}`.
  7. Target exists check in mock content (`dictionaryEntryIds.has(targetId)` for word, `sentenceIndex.has(targetId)` for sentence) else 422 `validation_error` `{target_id: ['does not exist']}`.
  8. `audio` must be file-like (`size` number, `arrayBuffer` fn) else 422 `validation_error` `{audio: ['is required']}`.
  9. `audio.size > 8MiB` else 422 `validation_error` `{audio: ['must be 8 MB or smaller']}`.
  10. Then returns **503** `{"error":{"code":"assessment_unavailable","message":"Speaking assessment is not configured."}}` (mock never returns 200 for assess).
- `GET /api/v1/practice/attempts/:id`: requires Bearer auth; mock always returns **404** `attempt_not_found` "Practice attempt not found."
- Envelope helpers: `sendError(req,res,status,code,message,fields?,extraHeaders?)` → `{error: {code, message, fields?}}`; `sendValidationError` = status 422, code `validation_error`, message default `'Validation failed.'`, optional fields.
- Note mock `GET practice/config` uses `enabled: false` (so app shows disabled UI against mock); contract test only asserts boolean and then allows either 200 or 503.

---

## 5. Test support relevant to practice API tests

### `test/support/conn_case.ex`
- `use LanguageAppWeb.ConnCase` yields imports: `Plug.Conn`, `Phoenix.ConnTest`, `Phoenix.LiveViewTest`, `LanguageAppWeb.ConnCase`, `LanguageApp.Fixtures`, verified routes, Oban.Testing (`Oban.Engines.Lite`). `@endpoint LanguageAppWeb.Endpoint`.
- Setup runs `LanguageApp.DataCase.setup_sandbox(tags)` (SQLite sandbox; `async: false` required/default because SQLite doesn't support async sandbox — existing practice controller test uses `async: false`), then **resets `RateLimiter.reset()` and `RateLimiter.reset_clock()`** before each test and on exit. Returns `{:ok, conn: Phoenix.ConnTest.build_conn()}`.
- Helpers:
  - `log_in_user(conn, user)` generates session token via `Accounts.generate_user_session_token(user)` and puts `:user_token` in session.
  - `register_and_log_in_user(%{conn: conn})` creates `user_fixture()` and returns `%{conn: log_in_user(conn, user), user: user, scope: Accounts.Scope.for_user(user)}`.
- No Bearer/API auth helper exists yet; API tests will need a helper to create/insert mobile API token and set `Authorization: Bearer ...` or assign `current_user`. Existing web controller reads only `conn.assigns[:current_user]`; a mobile API pipeline must populate that from Bearer (and return 401 JSON, not redirect).

### `test/support/data_case.ex`
- `use LanguageApp.DataCase` imports `Ecto`, `Ecto.Changeset`, `Ecto.Query`, `LanguageApp.DataCase`, `LanguageApp.Fixtures`, Oban.Testing. `setup_sandbox/1` starts `Ecto.Adapters.SQL.Sandbox` owner; `errors_on/1` helper.

### Fixtures (`test/support/fixtures.ex`)
- `user_fixture(attrs \\ %{})`: `Accounts.register_user` defaults `username: "user_#{n}"`, `password: "password1234"`.
- `dictionary_entry_fixture(attrs \\ %{})`: via `Vocabulary.create_dictionary_entry`, defaults unique `simplified: "词#{n}"`, `pinyin: "ci#{n}"`, `definitions: ["word #{n}"]`, `hsk_level: 1`. Callers override simplified/pinyin/definitions/hsk_level.
- `story_fixture(attrs \\ %{})`: via `Library.system_create_story`, defaults `status: "draft", source: "seed", verification_status: "pending", hsk_level: 1`; passing `status: "published"` also calls `publish_story/1` to set `published_at`.
- `chapter_fixture(story_or_id, attrs)`: next `position`, titles.
- `sentence_fixture(chapter_or_id, attrs)`: next `position`, defaults `zh_text: "你好。", pinyin: "nǐ hǎo.", en_text: "Hello."`.
- `token_fixture(sentence_or_id, attrs)`: next `position`, defaults `surface: "你好", pinyin: "nǐ hǎo", char_start: 0, char_end: 2, start_ms: 0, end_ms: 500`; optional `:dictionary_entry_id`, `:hsk_level`.
- `story_with_content_fixture(attrs)`: published HSK1 story + chapter + sentence `"你好世界。"` + 2 tokens (first linked to new dictionary entry), returns preloaded story tree.
- `content_fixtures.ex` is separate and explicitly loaded by content pipeline tests (not relevant to HTTP practice).
- `storage_stub.ex`: `%LanguageApp.StorageStub{}` behaviour stub for `LanguageApp.Storage`; existing practice controller test asserts no files under `Local.root()` (`alias LanguageApp.Storage.Local`).

### Fake adapter setup for tests (no Mox usage)
- `config/test.exs` sets adapter Fake; practice tests must `start_supervised!(Fake)` and `Fake.reset()` in setup (or rely on default when Agent not running — `Fake.assess/3` falls back to `default_result(text, opts)` without recording calls if not running). To assert `Fake.calls/0` or script responses, start the Agent.
- Existing tests use `Application.put_env` for runtime overrides and restore in `on_exit`. Note `config/test.exs` Assessment config is a keyword list; `Keyword.merge(original, adapter: ..., api_key: nil)` requires `original` not nil (it is set in test env). `System.delete_env("TONEPERFECT_API_KEY")` needed for disabled test.
- `Concurrency.reset()` on exit when manipulating gate. RateLimiter automatically reset by ConnCase; rate-limit override tests also change `Application.get_env(:language_app, Practice)` and restore.

### Other test references
- `test/language_app/practice/practice_test.exs` (if present) likely covers `result_for_attempt/1`/attempt persistence; check if needed. `test/language_app/practice/assessment/tone_perfect_test.exs` covers adapter multipart fields/errors (ReQ stub, not Mox).
- `test/language_app_web/live/practice_live_test.exs` covers URL param `attempt` restoration and `result_for_attempt` usage (relevant for `GET /practice/attempts/:id` parity).

---

## 6. Concrete implementation risks / checklist for T5

1. **ID translation is prerequisite and not yet present.** No `LanguageApp.MobileAPI.ContentIds` or similar module exists in `lib/`; `Practice.get_practice_word/1`/`get_practice_sentence/1` take DB integer PKs. `POST /assess` must translate mobile `target_id` → DB row (unknown → **422 `validation_error` with `fields: {target_id: ["does not exist"]}`** per spec/mock, not web 404); result serialization must translate `sentence_id` (DB → mobile sentence ID; nil for words), set `dictionary_entry_id` (mobile dict ID) on word results (context payload/result_for_attempt currently has no `dictionary_entry_id` key). `GET /attempts/:id` must translate the stored attempt's DB `sentence_id`/`dictionary_entry_id` back to mobile IDs for the response (and ownership via `Practice.get_attempt(user.id, id)`).
2. **Wrap response shape:** mobile expects `{"attempt_id": <int>, "result": <result_for_attempt payload>}`, not the flat web `assess_*` payload. Use saved attempt:
   - On `{:ok, payload}` from `Practice.assess_*`, `attempt_id = payload.attempt_id`; `Practice.get_attempt(user.id, attempt_id)` then `Practice.result_for_attempt(attempt)` (includes `chart`, sentence `characters`); fall back to payload if attempt load fails. Do not return raw audio/provider details.
   - `GET /attempts/:id` → `Practice.get_attempt(user.id, id)`; nil → 404 envelope (`attempt_not_found` per mock; spec allows 404/403) — parse id as positive integer; do not leak other users' attempts.
3. **Disabled assessment ordering/code:** mobile spec §3.7/§6.9 says validate auth/basic fields first, then if `not Practice.assessment_enabled?()` return **503 `{"error":{"code":"assessment_unavailable","message":"Speaking assessment is not configured."}}`**. Web controller checks enabled first and returns `practice_unavailable`; don't copy that behavior blindly. Mock validates all fields and returns 503 `assessment_unavailable`. `assessment_enabled?/0` is true in tests because Fake adapter configured; disabled test must override adapter to TonePerfect + nil api_key + delete env var.
4. **Validation envelopes/status differ from web.** Mobile mock/spec expect `422 validation_error` with `fields` for malformed multipart / bad kind (`fields: {kind: [...]}`), invalid/missing target (`fields: {target_id: [...]}`), missing audio (`fields: {audio: ["is required"]}`), oversized audio (`fields: {audio: ["must be 8 MB or smaller"]}`), and `413 payload_too_large` for raw body >16MiB / parse failure `400 invalid_multipart`. Web controller emits codes `unsupported_kind`, `missing_target`, `target_not_found` (404), `missing_audio`, `unsupported_audio_type`, `invalid_audio`, `audio_too_large` with no `fields`. Contract test does not assert these errors, but app `ApiError` expects `e.fields`; choose envelope that satisfies spec/mock and preserves web behavior. At minimum 422/413/400 statuses and `error.code`/`error.message`.
5. **Allowed MIME set** must accept common variants same as web (web strips `;codecs=...`, case-insensitive; includes video/webm, application/ogg, video/mp4, audio/x-m4a, x-wav, wave, vnd.wave, mp3; max 8 MiB). Fake contract test sends `audio/webm` with 3-byte payload; existing test also sends `audio/webm;codecs=opus`.
6. **Rate limiting:** key `{:practice_assess, user_id}`; use `RateLimiter.hit/4` with `Practice.rate_limit()`/`rate_window_ms()`; 429 `rate_limited` with `retry_after_ms` and `retry-after` ceil-seconds header. In tests ConnCase resets limiter per test; `Practice.rate_limit` override needs `Application.put_env(:language_app, Practice, ...)` restore.
7. **Concurrency:** `Practice.assess_*` gate returns `{:error, :busy}` → map to 503 `practice_busy` (web mapping) or mobile `assessment_unavailable`? Spec §6.9 says map `:busy` → 503 with code; preserve `practice_busy` likely. Gate max 2; tests can fill with `Concurrency.acquire()` twice and reset.
8. **Provider errors:** `Practice.assess_*` returns `{:error, {:toneperfect, reason, details}}` where details must never be echoed; map as web: `:not_configured` → 503 (mobile code `assessment_unavailable` likely), `:invalid_audio/:missing_audio/:invalid_content_type` → 422 `invalid_audio`, `:invalid_reference/:invalid_language/:invalid_request/:different_content` → 422 `invalid_reference`, `:rate_limit` → 429 `rate_limited`, others → 503 (`practice_unavailable`/safe message) or 502 per spec. `different_content`/`incomplete_reading` are already converted to `{:ok, unassessable payload}` HTTP 200 by context. Log/telemetry must stay secret-free.
9. **JSON encoding/keys:** result payload atom keys → JSON strings; includes both `assessable`/`assessable?` (Jason encodes `:assessable?` as `"assessable?"`), `test?`/`is_test`; `chart` includes `tone_colors` default true; `result_for_attempt` `sentence_id` for words is `nil`; add `dictionary_entry_id` only for words (or omit per spec tolerance) — but app verifies `result.kind`, `result.text`, `result.sentence_id` (mobile), and if present `result.dictionary_entry_id`; sentence attempts must return translated `sentence_id` matching selected mobile sentence.
10. **No existing API/route infrastructure in this repo**: no `/api/v1` scope/pipeline, no Bearer token plug/helper, no mobile API tests. T5 implementation likely needs to add an API pipeline/controller (or mobile API controllers) and tests, plus ID translation dependency from another task. Do not break existing web `/practice/assess` (session pipeline, redirect on unauthenticated) or requirement tests.
11. **Test Fake vs contract test:** In tests, `Practice.assessment_enabled?/0` is true because Fake adapter configured, so `POST /assess` will return 200. Contract test only checks boolean config and accepts 200 or 503. If implementing a "disabled" test, remember both config and env key removal.
12. **`Practice.assess_*` persists an attempt before provider call**; on provider error the pending attempt remains with `assessable: nil` and no syllable results (`finish_attempt` not called). `result_for_attempt` on such attempt would produce `assessable: false`? Actually `attempt.assessable == true` false and reason nil → Policy unassessable default message; provider error responses shouldn't be reconstructed from it. `GET /attempts/:id` for incomplete/pending attempt should still return `{attempt_id, result}`; be careful if `result_for_attempt` handles nil scores/syllables (it does; scores `%{}` or nil? build_payload uses `attempt.scores || %{}`; `scores` default JSON `%{}` loads as map).
