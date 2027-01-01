# Review summary — delete-api

Initial specialist reviews:

- `elixir.md` — PASS WITH WARNINGS
- `security.md` — PASS (no Critical/High)
- `testing.md` — REQUIRES CHANGES (missing viewer-level/blocked tests + smaller test gaps)

## Fixes applied

- `Accounts.delete_account/1` logs unexpected deletion exceptions while still rolling back and returning a generic 500.
- `Moderation.block_author/2` treats a concurrent unique-constraint race as idempotent success instead of 422.
- Privacy local-only analytics wording no longer claims server-side account deletion clears device storage.
- Added `test/language_app/moderation_test.exs` covering report validation/trimming, block normalization/idempotency/unknown users, and blocked filtering for stories/liked/levels/counts (guest/other unaffected).
- Added `CommunityLiveTest` coverage that a blocked author's stories and HSK filter levels disappear only for the viewer.
- Added `DELETE /me` tombstone cascade assertions (`vocab_tag_tombstones`, `user_listening_miss_tombstones`).
- Added block-before-signup, 30-character boundary, and OPTIONS preflight tests for new endpoints.
- Strengthened legal tests for identity-verification / moderation-retention copy and sitemap priority/changefreq plus explicit robots Allow entries.

## Updated verdict

PASS WITH WARNINGS — remaining warnings are acceptable for this scope (no rate limit on report/block, bounded
moderation records retention documented, bare bearer token replay semantics unchanged). Full `mix precommit`
is green.
