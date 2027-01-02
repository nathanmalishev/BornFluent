# Plan: Custom story selected-word coverage + resilient generation

## Phase 1 — Persist and surface category/tag selection
- [x] [P1-T1][ecto] Add `tag_ids` JSON column + schema changeset validation/normalization on custom story requests; migration.
- [x] [P1-T2][context] Resolve tag ids against owned tags; add tagged-word queries (`tagged_words/3`, `tag_options/2`) and tag-aware `known_words/4`; ensure availability checks use selected tags; cap feasible target words.
- [x] [P1-T3][liveview] Add resumable category/tag picker to the known-words wizard step (URL query param `tag_ids`, counts, selected state, reload restoration); include selected tags on request card.
- [x] [P1-T4][mobile] Accept `tag_ids`/`tagIds` in mobile custom create, serialize `tagIds`, update API docs and tests.

## Phase 2 — Primary target-word generation + best-of-N
- [x] [P2-T1][prompt] Strengthen target-word prompt to a PRIMARY MANDATE for custom stories across zh/es/ru; soften level rules for custom stories and pass target-word mode through pipeline/verifier.
- [x] [P2-T2][pipeline] Add target-word validation stats for ranking; implement configurable candidate generation (`candidate_count`, best-of-N picked by highest selected-word coverage) with rescue pass when zero selected words are used.
- [x] [P2-T3][workers] Wire custom requests to relaxed level/unknown checks, tag-scoped word pool, target mode, candidate count; keep custom stories from failing on hard/out-of-level/unknown vocabulary; retry transient generation failures; propagate options to verifier/regeneration.

## Phase 3 — Verification
- [x] [P3-T1][tests] Unit/context tests for tag filtering, prompt mandate, best-of-N ranking, relaxed validation (out-of-level/unknown), transient retry, UI URL state, mobile API.
- [x] [P3-T2][verify] Run mix format, compile --warnings-as-errors, scoped tests, full suite, mix precommit.
- [x] [P3-T3][review] Run parallel review specialists, fix required findings, open PR.
