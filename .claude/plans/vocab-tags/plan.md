# Migrate Vocabulary Categories → Tags

Depth: high (schema migration + context + LiveView UI + mobile sync compat)
Branch: `categories`
Outcome: Words can have zero or more tags. Tags can be created/renamed/deleted,
attached at import or per word, and combined (ANY / ALL) when filtering `/vocab`
and reviewing `/vocab/review`. Existing category data migrates into tags.

## Findings / Risks

- `vocab_categories` (one category per word via `user_word_progress.category_id`)
  is referenced by Vocabulary context, CategoriesLive, VocabLive, FlashcardsLive,
  MobileAPI.Sync, MobileJSON, SyncRevision, Admin preloads.
- Mobile API has extensive category + tombstone reconciliation tests; preserve
  compatibility by exposing tags as the canonical model while keeping
  `categories` / `categoryId` payload aliases and adding `tags` / `tagIds`.
- Every interactive state (filters, tag editor, import panel, review session)
  must round-trip through URL params and `handle_params/3`.

## Phase 1 — Schema & Migration

- [x] P1-T1 Migration: create `vocab_tags`, `vocab_word_tags`,
  `vocab_tag_tombstones`; copy existing categories/assignments/tombstones;
  drop `user_word_progress.category_id` and old tables. `[ecto]`
- [x] P1-T2 Add `Tag`, `WordTag`, `TagTombstone` schemas and update
  `UserWordProgress` associations + Admin preload. `[ecto]`

## Phase 2 — Vocabulary Context

- [x] P2-T1 Tag CRUD + tombstones (`list_tags`, `get_tag`, `create_tag`,
  `update_tag`, `delete_tag`, `get_or_create_tag`, `resolve_tag_tombstone`,
  `put_tag_tombstone`) with SyncRevision bumps. `[ecto]`
- [x] P2-T2 Multi-tag word assignment helpers (`set_word_tags`, `add_word_tag`,
  `remove_word_tag`, `toggle_word_tag`, `matches_tags?`) and preload tags. `[ecto]`
- [x] P2-T3 Tag filtering on `due_words`, `count_due_words`, `due_tag_counts`,
  `due_level_counts` (ANY/ALL/untagged), `has_untagged_words?`. `[ecto]`
- [x] P2-T4 Import with `tag_ids`, `tag_names`, `add_to_existing`; report
  includes `tags`, `updated`. `[ecto]`

## Phase 3 — Mobile API compatibility

- [x] P3-T1 MobileJSON serializes tags + legacy categories/categoryId/tagIds.
- [x] P3-T2 Sync accepts tags/categories and tagIds/categoryId, applies tags,
  preserves tombstone reconciliation, bumps revisions. `[mobile]`

## Phase 4 — Web UI

- [x] P4-T1 Tags manager page `/vocab/tags` (legacy `/vocab/categories`
  canonicalized), pretty tag cards with word/due counts, URL-driven rename. `[liveview]`
- [x] P4-T2 VocabLive: URL-driven status/tag search filters, multi-tag
  ANY/ALL + untagged, tag chips on cards, per-word tag editor + new tag,
  multi-tag import UI. `[liveview]`
- [x] P4-T3 FlashcardsLive: multi-tag picker (ANY/ALL/untagged) on desktop and
  mobile, URL canonicalization/reload restore, scoped queue, empty state,
  filters reset, tag chips in header/card. `[liveview]`
- [x] P4-T4 Shared tag styles in VocabComponents; update copy/docs. `[ui]`

## Phase 5 — Tests & Verification

- [x] P5-T1 Update/extend vocabulary_test, tags_live_test, vocab_live_test,
  flashcards_live_test, sync_controller_test, mobile_json_test, language
  switching test. `[test]`
- [x] P5-T2 `mix format`, `mix compile --warnings-as-errors`, full `mix test`,
  `mix precommit`. `[verify]`
