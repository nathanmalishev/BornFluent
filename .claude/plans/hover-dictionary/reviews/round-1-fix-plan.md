# Fix plan — internal review round 1

All BLOCKER and REQUIRED findings addressed (see round-1-triage.md):
- P2-R1: convert hidden card store from `<template>` to `<div>` (LiveView patchable)
- P2-R2: include surface in `card_key/2`
- P2-R3: multi-chapter `?word=` deep link resolution + navigation URL clearing
- P1-R4: chunk dictionary-entry character query
- P2-R5: gate card building behind terms acceptance; cache visible cards; preload components dataset
- P2-R6: JS hook scroll preservation, focus/keyboard handling, hybrid pointer query
- P1-R7: WordBreakdown/Cedict tests for shared entries, polyphones, chunking, single-char dict precedence
- P2-R8: reader tests for multi-chapter reload, navigation URL clearing, card filtering, broadcast refresh, terms gate patch/accept

Verification: mix format, mix compile --warnings-as-errors, mix assets.build, scoped tests, full mix precommit.
