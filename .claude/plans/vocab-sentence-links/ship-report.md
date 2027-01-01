# Ship Report: vocab-sentence-links

- **PR:** https://github.com/nathanmalishev/BornFluent/pull/60
- **Branch:** feature/vocab-sentence-links
- **Commit:** 04fda18500d7f34fae3c2db26abc5ebad75e1323fcc376e353d66d5d7e45dd93
- **Status:** COMPLETE (clean AI review, checks green)

## Root cause
Seed story mobile IDs are positional indexes into the manifest. Adding 33
Chinese / 10 Russian stories in the middle of the manifest (via `save!/2`
sorting by level/slug) renumbered existing IDs; the backend and the shipped
mobile app's bundled catalog then disagreed about which sentence an ID meant
(`过` showed `今天天气真热！`, `回来` showed an HSK 9 story sentence).

## Changes
- `SeedManifest.save!/2` preserves story order; `upsert_story/3` replaces in
  place (removing duplicates) and appends new stories.
- `SeedGenerator` and `AuthoredImporter` use `upsert_story/3`.
- Restored legacy prefix order in `priv/repo/seed_data/stories.json`
  (123 legacy + 33 appended) and `ru/stories.json` (9 legacy + 10 appended).
- Documented append-only mobile content-ID contract in docs and `ContentIds`.
- Regression tests: legacy order fixture + anchors (`3701001`, `4101001`,
  `10202004`, `12102004`), DB→mobile sentence mapping, save/upsert order,
  generation append order, StoryLinker→MobileJSON end-to-end, Russian order.
- Mobile app follow-up research:
  `.claude/research/vocab-sentence-mobile-ids.md` (refresh bundled
  `language_device/content/stories.json` + regenerate catalog in a clean mobile
  branch; add contract anchors test).

## Verification
- `mix precommit` → 1579 tests, 0 failures (1 excluded `live_r2`)
- CI: Format/compile/assets pass, Tests pass, CodeRabbit pass.

## PR rounds
- Round 1: no actionable threads/reviews; CodeRabbit informational walkthrough;
  checks green. No fixes needed.

## Deferred
- Mobile repo bundled snapshot rebuild (separate repo `language_device` has
  unrelated uncommitted work; backend append-only ordering keeps old app IDs
  correct and hides sentences from new stories until the app snapshot updates).
