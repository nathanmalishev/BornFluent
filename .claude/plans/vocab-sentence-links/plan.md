# Plan: Fix vocab words linked to unrelated story sentences

## Root cause
Story mobile/chapter/sentence IDs are positional manifest indexes. Commit
`6db69ffc` added 33 Chinese (and 10 Russian) seed stories in the middle of the
manifest via `SeedManifest.save!/2` sorting by level/slug, renumbering existing
IDs. The backend translated DB sentences with the new order while the shipped
mobile app decoded IDs with its older bundled catalog, so `过` and `回来` showed
another story's sentence.

## Phase 1: Manifest order contract [DONE]
- [x] [P1-T1][direct] Remove sorting from `SeedManifest.save!/2`; preserve order.
- [x] [P1-T2][direct] Add `SeedManifest.upsert_story/3` (replace in place, append new)
      and use it in `SeedGenerator` / `AuthoredImporter`.
- [x] [P1-T3][direct] Restore legacy prefix order in Chinese (123 legacy + 33 new)
      and Russian (9 legacy + 10 new) manifests.
- [x] [P1-T4][direct] Document append-only mobile content-ID contract in
      `docs/MOBILE_API.md`, `docs/CONTENT.md`, and `ContentIds` moduledoc.
- [x] [P1-T5][test] Pin legacy story order fixture + anchors (`3701001`,
      `4101001`, `10202004`, `12102004`), save/upsert order tests, generation
      append test, StoryLinker -> MobileJSON end-to-end test.
- [x] [P1-T6][docs] Mobile app follow-up research doc
      `.claude/research/vocab-sentence-mobile-ids.md`.
- [x] [P1-T7][verify] `mix precommit` (1579 tests, 0 failures).

## Deferred
- Mobile app bundled content snapshot refresh (`language_device` repo has
  unrelated uncommitted work); documented in research doc.
