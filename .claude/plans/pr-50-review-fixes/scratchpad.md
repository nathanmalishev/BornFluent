# PR #50 Review Fixes — Scratchpad

Input: `/skill:phx-pr-review` triage of https://github.com/nathanmalishev/BornFluent/pull/50
(17 unresolved inline threads + 3 actionable review-summary architecture findings).
Planning from review: findings ARE the research (no separate research tracks).

## Findings → task coverage checklist

Inline threads:
- [x] 1 `PRRT_kwDOWW0Hzs7IZgAt` numeric validation → P1-T1
- [x] 2 `PRRT_kwDOWW0Hzs7IZgAv` bounded IDs/community level → P1-T1 + P1-T2
- [x] 3 `PRRT_kwDOWW0Hzs7IZgAy` atomic listening miss writes → P3-T1
- [x] 4 `PRRT_kwDOWW0Hzs7IZgA2` redirect cache policy → P2-T1
- [x] 5 `PRRT_kwDOWW0Hzs7IZgA7` monotonic revision across deletes → P3-T2
- [x] 6 `PRRT_kwDOWW0Hzs7IZgA_` query decoding errors → P1-T2
- [x] 7 `PRRT_kwDOWW0Hzs7IZgBD` cache reset on partial restore failure → P2-T2
- [x] 8 `PRRT_kwDOWW0Hzs7IZgBI` community seed transaction → P4-T1
- [x] 9 `PRRT_kwDOWW0Hzs7IZgBL` matching seeded audio/text → P4-T2
- [x] 10 `PRRT_kwDOWW0Hzs7IZgBM` token update catalog invalidation → P2-T3
- [x] 11 `PRRT_kwDOWW0Hzs7IZgBU` ContentIds count consistency → P2-T4
- [x] 12 `PRRT_kwDOWW0Hzs7IZgBW` omitted/null listeningMisses clears misses → P3-T3
- [x] 13 `PRRT_kwDOWW0Hzs7IZgBd` null percentComplete rollback → P3-T4
- [x] 14 `PRRT_kwDOWW0Hzs7IZgBe` invalid miss update deletes miss → P3-T3
- [x] 15 `PRRT_kwDOWW0Hzs7IZgBh` client LWW timestamp retention → P3-T5
- [x] 16 `PRRT_kwDOWW0Hzs7IZgBi` dev seed skipped vs present status → P4-T1
- [x] 17 `PRRT_kwDOWW0Hzs7IZgBl` MOBILE_PUBLIC_BASE_URL test isolation → P4-T3

Review-summary architecture findings:
- [x] S1 rejected listening-miss row deletes existing miss / omitted/null clears queue → P3-T3
- [x] S2 sync + listening grading shared queue ordering race / baseRevision ignored → P3-T3 (with P3-T1/P3-T2)
- [x] S3 media manifest advertises packaged keys before R2 seed uploads ready → P2-T5

## Key decisions / design notes

- No findings deferred; all 17 inline + 3 summary findings are covered.
- Sync ordering: durable per-user revision table + listening tombstones/clear watermark; destructive
  listening-miss deletions require a current `baseRevision`; grade writes and sync share the same
  revision/ordering rule. Omitted/null `listeningMisses` is a no-op; explicit `[]` clears only when
  destructive snapshot is authorized/current.
- LWW client timestamps: add `client_updated_at` to word/story progress tables so server receipt
  time no longer causes newer delayed offline snapshots to be rejected.
- Media manifest readiness: gate advertised R2 inventory on seed-asset sync completion; Local
  storage remains immediately ready; warm manifest after uploads finish.
- DevSeed community story audio must match displayed text/tokens: use committed seed clips and the
  matching manifest sentence/tokens (or provide matching clips) rather than mismatched “Hello!” clips.
- All behavioral changes ship with regression tests; final gate `mix precommit` + full `mix test`.
