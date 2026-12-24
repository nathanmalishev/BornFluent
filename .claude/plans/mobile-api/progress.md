# Mobile API Progress

- Started: P1-T1 ContentIds implementation

- Completed P1-T1 ContentIds: `lib/language_app/mobile_api/content_ids.ex`, `test/language_app/mobile_api/content_ids_test.exs` (14 tests). Verified compile warnings-as-errors + tests.
- Completed P1-T2 MobileJSON: `lib/language_app_web/mobile_json.ex`, `test/language_app_web/mobile_json_test.exs` (28 tests).
- Completed P1-T3 mobile plumbing: CORS/Fetch/Require/parser plugs, endpoint parser wrapper, router fallback/OPTIONS + `FallbackController`, `plumbing_test.exs` (13 tests).
- Completed P2-T1 mobile tokens: UserToken/Accounts mobile token functions, `accounts_mobile_token_test.exs` (8 tests).
- Completed P2-T2 auth controller: `lib/language_app_web/controllers/mobile/auth_controller.ex`, `auth_controller_test.exs` (16 tests).
- Completed P2-T3 me controller: `me_controller.ex`, `me_controller_test.exs` (6 tests).
- Completed P3-T1 catalog/dictionary: `CatalogCache`, `CatalogController`, catalog_controller_test (10 tests).
- Completed P3-T2 media: `MediaController` Range/HEAD/allowlist/CORS + stub adapter redirect, media_controller_test (11 tests).
- Completed P3-T3 media manifest: `MediaManifest`, boot warm hook, catalog media_manifest action, media_manifest_test (5 tests).
- Completed P4-T1 GET sync: SyncController show + sync_controller_test GET cases (5 tests).
- Completed P4-T2 POST sync: `LanguageApp.MobileAPI.Sync` transactional upserts, LWW, category mapping, authoritative listening misses, 422 validation; sync_controller_test POST cases (7 tests).
- Completed P5-T1 community: `CommunityController` + `community_controller_test.exs` (9 tests).
- Completed P5-T2 custom options/validate: `WordListValidation`, controller actions + `custom_story_controller_test.exs` (8 tests).
- Completed P5-T3 custom requests create/list/show: controller + tests extended to 22 passing tests.
- Completed P6-T1 listening: `ListeningController`, `ContentIds.seed_sentence_mobile_id_by_db_id/1`, `listening_controller_test.exs` (10 tests).
- Completed P6-T2 mobile practice: `lib/language_app_web/controllers/mobile/practice_controller.ex`, `practice_controller_test.exs` (14 tests).
- Completed P7-T1 seed parity: `DevSeed` dev/test guard, demo/demo_writer, mobile demo state, published community story; `dev_seed_test.exs` (8 tests), README updated.
- Completed P7-T2 contract parity: ConnCase helpers + `contract_parity_test.exs` (6 tests mirroring 11 contract checks); full suite 1331 tests, 0 failures.
- Completed P7-T3 verification: `mix dev.seed`, server on 4010 with PRACTICE_ENABLED=false, contract suite 11 passed, CORS/Range/community curl smoke, `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix test`, `mix precommit` all pass.
