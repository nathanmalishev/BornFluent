# PR #40 review fixes — scratchpad

## Source
- PR: https://github.com/nathanmalishev/BornFluent/pull/40
- 17 unresolved inline review threads (all `coderabbitai`, all current/not outdated, no truncation).
- 1 review summary (`COMMENTED`) with 2 architecture findings: release seed-audio link safety, and continuous-reading migration overwriting opt-outs (duplicate of inline thread 14).

## Research state
Planning from review findings; per `phx-plan` Iron Law #7, findings are the research and no separate discovery tracks are required.

- [x] Import all 17 unresolved thread IDs, locations, severities, and bodies from GitHub API.
- [x] Verify findings against current `fixes` worktree source.
- [x] Map every inline finding and both architecture findings to a plan task.
- [x] Identify targeted verification commands and browser-only manual checks.

## Decisions
- Keep `/practice` one-screen goal; fix clipped controls by making the feedback region scroll internally in both collapsed and expanded states, not by allowing page scroll.
- Keep URL-driven LiveView state; new session/attempt/list identifiers must round-trip through `handle_params/3` and `push_patch/2`.
- Prefer minimal, testable fixes over broad redesigns, except thread 11 where a stable session fingerprint/identity is required.
- Do not post GitHub replies or resolve threads during implementation without the separate `phx-pr-review` approvals.
- Regenerate `priv/data/tone_pools.json` from the Python generator after generator fixes; do not hand-edit the JSON.

## Dead ends / cautions
- No existing JS test runner; JS hook fixes need either a tiny exported-helper Node test or focused browser/manual verification in addition to `mix assets.build`.
- Thread 11 (unstable My-Words session list) is the largest scope; fallback is to detect a changed rebuilt list and present an explicit restart state instead of silently resuming a different session.
- Release/audio finding needs a clear contract: either verify object availability before persisting standalone references or guarantee playback fallback when the object is missing.

## Verification baseline
- `mix precommit` currently passes (901 tests, 0 failures, 1 excluded) before review fixes.
