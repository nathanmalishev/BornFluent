# T3 — Repo surface evidence

## Stack / deps
- Phoenix 1.8.19, LiveView 1.2, Ecto SQLite3 0.27 (SQLite, WAL, foreign keys on), Bandit, Oban 2.24 (Lite engine), Req 0.7.5, Jason, Swoosh, Gettext, Mox (test), LazyHTML (test), no Credo dep currently, no package.json; assets built by esbuild `0.25.4` from `assets/js/app.js` + Tailwind v4.
- `mix precommit` alias = `compile --warnings-as-errors`, `deps.unlock --unused`, `format`, `test`. `mix test` alias creates/migrates DB then tests.
- JSON fields stored in SQLite via `LanguageApp.Ecto.JSON` (cast/load/dump JSON text, e.g. `dictionary_entries.definitions`).

## Existing contexts/schemas
- `LanguageApp.Vocabulary`: `dictionary_entries` (`simplified, traditional, pinyin, definitions JSON, hsk_level, pos, frequency_rank`; unique `(simplified, pinyin)`), `user_word_progress`, categories, SRS (`mark_word`, `due_words`, `review_word`).
- `LanguageApp.Library`: `stories` (`title_zh, title_en, hsk_level, status, source, ...`), `chapters` (`story_id, position, audio_url, audio_duration_ms`), `sentences` (`chapter_id, position, zh_text, pinyin, en_text, speaker, audio_url, audio_start_ms, audio_end_ms`), `tokens` (`sentence_id, position, surface, dictionary_entry_id, pinyin, hsk_level, char_start, char_end, start_ms, end_ms`; char offsets are grapheme indexes), `user_story_progress`.
  - `Library.list_published_stories/1` filters `status=="published" and source != "custom"`; `get_published_story_with_content/1`; `get_story_with_content/1`; library has ordered preloads; story content includes sentence audio keys to resolve with `Storage.signed_get_url/2`.
  - `Sentence.audio_url` is a storage object key, not URL; `audio_start_ms`/`audio_end_ms` offsets.
  - `Token` char_start/end relative to sentence `zh_text` graphemes; start/end ms relative to sentence clip.
- `LanguageApp.Content.Speech` behaviour + `Speech.Azure` (shells out `scripts/azure_tts_timing.py` through `System.cmd`, reads normalized timings, returns `%{audio, audio_duration_ms, words: [%{text, char_start, char_end, start_ms, end_ms}], voice, audio_format, text}`) + `Speech.Fake` (Agent with scripted responses + `calls/0`). Adapter selection via opts → config → Azure. Voices: `Speech.voice/1`, `story_voice/1`, curated Mandarin voices; default `zh-CN-XiaoxiaoNeural`.
- `LanguageApp.Content.Timing` normalizes word boundaries by grapheme ranges, proportional sub-interval mapping, gap filling; reusable approach for syllable spans.
- `LanguageApp.Storage`: behaviour; `Local` (dev/test, signed `/uploads/...` GET/PUT) and `R2` (prod, presigned URLs); `signed_get_url/2`, `signed_put_url/2`, `put/3`, `delete/1`; generated audio stored via `Storage.put`.
- `LanguageApp.RateLimiter`: ETS fixed-window GenServer; `hit(key, limit, window_ms)` → `:ok | {:limited, retry_after_ms}`; injectable clock; `reset/0`. Used for auth limits.

## Web layer / auth
- Router: browser pipeline (`fetch_session`, `fetch_live_flash`, `put_root_layout`, `protect_from_forgery`, `put_secure_browser_headers` with `"permissions-policy" => "camera=(), microphone=(), geolocation=()"`, `fetch_current_scope_for_user`); JSON pipeline `:api`; public live_session `:current_user` (on_mount `mount_current_scope`) has `/`, `/stories/:id`, `/community`; authenticated scope pipes `:browser, :require_authenticated_user` with live_session `:require_authenticated_user` (on_mount `ensure_authenticated`) for `/vocab`, `/vocab/review`, `/settings`, `/account`, `/custom`; upload endpoints outside browser pipeline; admin scope; API? (check full router before adding controller route).
- **Router permissions-policy blocks microphone** → must change to `microphone=(self)` for practice page.
- `UserAuth` assigns `current_scope` + `current_user`; `ensure_authenticated` redirects to `/users/log-in`; controller `require_authenticated_user` plug available.
- Layout: `LanguageAppWeb.Layouts.app` wraps all LiveViews; bottom nav in `layouts.ex` (`#bottom-nav`, `nav_link` with `id`, `href`, `icon`, `label`, `active`; currently Library `/`, Vocab `/vocab`, Settings `/settings`, Account). Active nav is passed via layout attrs (check `<Layouts.app ... active_nav=...>` pattern in other LVs). Root layout has `<meta name="csrf-token" content={get_csrf_token()} />`.
- Reader: `ReaderLive` + `reader_components.ex` with sticky audio player; colocated hook `.ReaderAudio` (inline `<script :type={Phoenix.LiveView.ColocatedHook} name=".ReaderAudio">`) managing `<audio>` playback, token timeline, rAF, seeks; storage keys resolved in LiveView to signed URLs. Follow this pattern for playback/state.
- Settings: `LanguageApp.Settings` / `UserSettings` (`pinyin_mode` off/smart/full, `show_english`, `tone_colors`, `theme`, `font_size`, `playback_speed`, `auto_scroll`, etc.); reader assigns settings via `settings_for(user)`.
- `ReaderHelpers` has tone-mark → tone-class helper (ā/á/ǎ/à) and Tailwind literal tone colour classes; reusable for tone color consistency.

## JS / assets
- `assets/js/app.js`: imports phoenix, phoenix_live_view, `phoenix-colocated/language_app` hooks, vendored topbar; creates `LiveSocket("/live", Socket, {hooks: {...colocatedHooks}, params: {_csrf_token: csrfToken}})`. No package.json; npm deps come via `NODE_PATH` from deps; arbitrary vendor JS goes in `assets/vendor/` and is imported by relative path (per AGENTS.md).
- Colocated hooks require `phx-hook=".Name"` + unique DOM id; DOM-managing hooks need `phx-update="ignore"`; external hooks in `assets/js/` must be added to LiveSocket hooks. No chart/pitch library present.
- `assets/vendor/`: `heroicons.js`, `topbar.js`. `pitchy` 4.1.0 available on npm, license MIT (verified via registry).
- Tailwind v4 import syntax in `assets/css/app.css`; custom classes required when overriding default input styles; use `<.icon name="hero-...">`.

## Docker / deployment
- Dockerfile runner image (`debian:trixie-slim` + libstdc++6/openssl/libncurses6/locales/ca-certificates/libsqlite3-0) has **no Python**; builder installs build-essential/git only. Existing Azure TTS script runs in dev/content tasks, not available in prod runner. → runtime word audio should use Azure REST via `Req` (or pre-generate assets); no Python at request time for F0.
- Runtime env config in `config/runtime.exs` reads env `.env` in dev via dotenvy? (`.env.example` lists `AZURE_SPEECH_KEY` etc.). `.env` gitignored. Fly secrets for production.
- Oban queues configured: `[default: 10, content: 5, audio: 5, verification: 3]`, Lite engine; test `testing: :manual`.
- Privacy/terms pages exist at `lib/language_app_web/controllers/legal_html/{privacy,terms}.html.heex`; terms acceptance flows exist.

## Test conventions
- `test/support/conn_case.ex`: `register_and_log_in_user/1`, `log_in_user/2`, `Phoenix.LiveViewTest`, `LazyHTML`, `Oban.Testing`; DB sync (`async: false` for SQLite sandbox); resets RateLimiter; fixtures in `test/support/fixtures.ex`, `content_fixtures.ex`.
- `test/support/fake_oban_sonar.ex` exists; Fake adapter pattern in `LanguageApp.Content.Speech.Fake` uses Agent + scripted responses + `calls/0`; tests avoid network.
- Existing LiveView tests under `test/language_app_web/live/`; manual verification steps in `docs/MANUAL_VERIFICATION.md`.
- `docs/` naming: flat docs (`PITCH_TRAINER_RESEARCH.md`, `PITCH_TRAINER_PLAN.md`, `MANUAL_VERIFICATION.md`, `DEPLOYMENT.md`, `OWNER_TASKS.md`).
