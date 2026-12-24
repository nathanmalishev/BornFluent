# Mobile API Review Fixes — Scratchpad

Input: review findings from `/skill:phx-review` (current worktree, mobile API).
Research tracks: skipped — review findings are the research per phx-plan Iron Law #7.

## Findings to cover (all must appear as tasks)
1. WARNING: Community `level` query param list/map causes 500 (`community_controller.ex` / `CustomStories.filter_hsk_level`).
2. WARNING: Malformed custom create / word-list validation JSON field types cause 500 or silent defaults (`custom_story_controller.ex`, `word_list_validation.ex`, `custom_stories.ex` normalization).
3. WARNING: `ContentIds` per-miss DB count queries cause N+1 during custom story serialization and extra queries on invalid IDs.
4. WARNING: Production R2 media `HEAD` redirects to a GET-presigned URL (method-specific SigV4; HEAD fails).
5. SUGGESTION: Community `created_at` fallback can query per entry in serializer when a published custom story lacks `published_at`/linked request.

## Decisions
- Keep contract behavior unchanged: malformed non-binary `level` returns empty lists (200), not 500.
- Custom create rejects non-string field types with 422 `validation_error`; word-list preview safely ignores non-string list elements (200) instead of crashing.
- Preserve ContentIds refresh-on-miss contract for inbound translation, but avoid per-object aggregate queries (share refresh check per request/generation, short-circuit outbound custom content).
- Remote media: GET stays presigned redirect; HEAD uses remote metadata (R2.head/optional adapter head) with explicit headers, no GET-signed redirect for HEAD.
- Keep no new deps; read-only review findings only.
