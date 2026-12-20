# PR #40 review fixes — progress

## Session completed 2026-12-20
- Plan: `.claude/plans/pr40-review-fixes/plan.md`
- Implemented all phases 1–6 tasks (20/20), with verification.
- Verification:
  - `mix precommit` — 909 tests, 0 failures (1 excluded)
  - `mix assets.build` — Tailwind + esbuild passed
  - `python3 -m unittest discover -s scripts -p 'test_*.py'` — 3 passed
  - Focused LiveView/context tests for practice, setup, tone guesser, word audio, library, release, sentence rounds, settings, tone pools
- Changed files: practice/tone-guess LiveViews + hooks, practice setup LiveView, tone chart/practice JS, word audio/library/storage/release/worker, sentence rounds, tone pool generator + JSON, migration, tests + test StorageStub.
- GitHub phase 7: evidence prepared; no commit/push/reply/resolve performed (requires explicit approval for branch update and PR review gates).

## Task evidence
- P1-T1..T6: JS reliability, mic lifecycle, target-change discard, attempt pairing — `assets/js/practice.js`, `assets/js/tone_chart.js`, `lib/language_app_web/live/practice_setup_live.ex`, `lib/language_app_web/live/practice_live.ex`, `practice_components.ex`, tests.
- P2-T1..T3: navigation bounds, empty summary, scrollable feedback — `practice_live.ex`, `practice_live_test.exs`.
- P3-T1..T3: hook prompt reset, stable My-Words snapshot, deterministic restart test — `tone_guess_live.ex`, `tone_guess_live_test.exs`.
- P4-T1..T4: conditional word-audio link, R2 release sync ordering + playback fallback + worker repair, contextual sentence pinyin, migration preservation — Elixir modules + tests.
- P5-T1..T2: generator lowercase/syllable checks + regenerated `tone_pools.json` + Python/Elixir tests.
