# Ship Report — vocab-tags

- PR: https://github.com/nathanmalishev/BornFluent/pull/58
- Branch: `categories` (base `main`)
- Commits:
  - `b39a4c89` feat: migrate vocabulary categories to multi-tag system
  - `a1314d44` fix: address CodeRabbit round 1 findings
- Rounds used: 1 review round + round 1 fixes pushed. Round 2 re-trigger watched
  for >13 minutes in two bounded watch segments (CodeRabbit check remained
  pending) and stopped per bounded-autonomy watch timeout.

## Changed areas

- Schema/migration: `vocab_tags`, `vocab_word_tags`, `vocab_tag_tombstones`
  copied from legacy categories/assignments/tombstones with SQLite sequence
  high-water carry-over; old `user_word_progress.category_id` and category
  tables removed.
- Context: tag CRUD + tombstones, multi-tag word assignment, ANY/ALL/untagged
  filtering for due words/counts/levels, multi-tag import with
  `add_to_existing`.
- UI: `/vocab/tags` manager (legacy `/vocab/categories` redirects), tag chips
  and URL-driven multi-tag filters/search/import/per-word editor on `/vocab`,
  combined ANY/ALL/untagged tag picker + session filter on `/vocab/review`
  (desktop and mobile), route-prefix-safe patches for `/zh` sessions.
- Mobile API: `tags`/`tagIds` canonical plus legacy `categories`/`categoryId`
  compatibility, tombstone reconciliation, malformed row skipping, legacy echo
  preserving other tags.

## Verification

- `mix precommit` passed: compile --warnings-as-errors, format, 1546 tests,
  0 failures (1 excluded).
- Migration copy verified on throwaway test DBs: populated legacy categories/
  assignments/tombstones copied; deleted high-water mark 9002 preserved so new
  tag received id 9003.
- Round 1 CodeRabbit findings: 1 major + 6 minor all fixed, replied to, and
  resolved. Action checks on `a1314d44` passed (Format/compile/assets and Tests).
- Known pending external check: CodeRabbit re-review check remained pending on
  `a1314d44` when watch timeouts fired; no new review comments were posted.

## Deferred follow-ups

- None functionally; mobile clients should migrate to `tagIds`/`tags` to avoid
  legacy `categoryId` primary-only mutations.

## Round 2 / Round 3 update

- Round 2 CodeRabbit findings (1 major + 3 minor) fixed in `5321c07a`:
  - `/zh` route prefix for `ToneGuessLive` and `ListeningGameLive` patch targets
    plus `/zh` start-game tests.
  - `tagIds: null` is a documented no-op; legacy fallback only when omitted.
  - Deleted/unresolved legacy `categoryId` preserves surviving tags.
  - Legacy category change is idempotent across identical retries.
- `mix precommit` re-run on `5321c07a` content: 1550 tests, 0 failures.
- Round 3 CodeRabbit reply confirmed the code/tests address the finding and
  resolved its thread; no new actionable threads. All PR checks green.
