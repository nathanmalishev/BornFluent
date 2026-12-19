# T5 — Testing & verification conventions

- `mix precommit` = `compile --warnings-as-errors`, `deps.unlock --unused`, `format`, `test`. Use it before finishing code changes (AGENTS.md).
- No Credo dependency in `mix.exs` currently → do not put `mix credo` in acceptance commands; verification is compile/format/test + `mix assets.build` for JS changes. (`mix credo` can be added later if desired.)
- Test DB is SQLite: DB tests must be synchronous (`async: false` default in DataCase/ConnCase; SQLite sandbox). Reset `LanguageApp.RateLimiter` in tests that touch rate limits (ConnCase resets globally).
- `LanguageAppWeb.ConnCase`: provides `register_and_log_in_user/1` setup helper, `log_in_user/2`, imports `Phoenix.LiveViewTest`, `LazyHTML`, `Oban.Testing`; fixtures `LanguageApp.Fixtures`, `LanguageApp.ContentFixtures`. Use these for controller/LiveView tests.
- Fake adapter pattern: `LanguageApp.Content.Speech.Fake` (Agent + scripted responses + `calls/0`, started via `start_supervised!`). Mirror for `Practice.Assessment.Fake`; never hit TonePerfect network in tests.
- LiveView tests: prefer element IDs/`has_element?` selectors, use `render_submit`/`render_change`/`render_click`; don't assert raw HTML; use `LazyHTML` for debug. Server-rendered result components should carry stable IDs (`#practice-result`, `#practice-syllable-0`, etc.).
- Controller tests: user auth redirect, CSRF (`protect_from_forgery`), multipart uploads via `Plug.Upload` or `file:` in `post`; assert JSON + DB side effects.
- Manual verification: append steps to `docs/MANUAL_VERIFICATION.md` for browser audio/mic events (LiveView tests can't exercise real MediaRecorder/F0). Document desktop + mobile checks.
- `mix test test/path_test.exs` for targeted runs; `mix test --failed` for previously failed.
- Security/privacy test: assert API key not logged/exposed in JSON; assert audio binary not persisted; assert rate limit returns 429; assert unknown/inaccessible target rejected.
- Secrets: never commit `tp_test_`/`tp_live_` keys; docs/env placeholders only. `.env` is gitignored; use `TONEPERFECT_API_KEY` in env and Fly secrets in prod.
- Existing docs conventions: flat files in `docs/`; update `docs/DEPLOYMENT.md` / `docs/OWNER_TASKS.md` for new secret; keep `docs/PITCH_TRAINER_RESEARCH.md` and `docs/PITCH_TRAINER_PLAN.md` as design references (this plan implements the latter).
