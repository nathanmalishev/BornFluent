# Codebase patterns

- Authenticated LiveViews live in `live_session :require_authenticated_user` in `lib/language_app_web/router.ex` under `/vocab/*` (`/vocab/tone-guess` is the closest game analogue).
- `LanguageAppWeb.ToneGuessLive` (`lib/language_app_web/live/tone_guess_live.ex`) is the reference for a URL/seed-driven game:
  - `@url_param_keys ~w(set level seed q picked ans c words)`
  - `handle_params/3` rebuilds deterministic rounds from `seed` + selection, validates/clamps `q` and answered state, and `push_patch(..., replace: true)` canonicalizes invalid/unknown params.
  - Answer/next/restart/change-selection events only `push_patch`; state is re-derived from URL params.
  - A colocated `.SentenceAudio` hook handles sentence autoplay/replay, error fallback to browser speech synthesis, and cleanup; it uses `data-question-id`, `data-answered`, `data-audio-url`, `data-audio-text`.
- `/vocab` (`lib/language_app_web/live/vocab_live.ex`) already has a `#tone-guess-link` card; the new listening game can sit beside it with the same card/link pattern.
- Bottom navigation lives in `lib/language_app_web/components/layouts.ex` (`active_nav` supports `:library | :vocab | :practice | :settings | :account`). A game under `/vocab/listen` should use `active_nav={:vocab}`.
- Style conventions: Tailwind v4 utility classes, rounded-3xl cards, primary-tinted gradients, min 44–48px touch targets, unique DOM ids for tests, `gettext` labels, `<.icon name="hero-...">`.
- Existing URL-state tests use `live(path)` reloads, `assert_patch`, `render_hook` for stale/duplicate events, and assert DOM ids/content rather than raw HTML.
- `test/language_app_web/hook_lifecycle_test.exs` guards against JS hook instance flags overwriting LiveView lifecycle method names.
