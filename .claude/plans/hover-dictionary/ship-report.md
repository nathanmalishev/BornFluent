# Ship report — hover dictionary

- PR: https://github.com/nathanmalishev/BornFluent/pull/61
- Branch: `hover_dict` → `main`
- Head at completion: `18965ed5a3bbe6b47b369b5311b9e2a21fedd094f65f4adaab974fabfef5dbd1`
- Feature commit: `3f56f2c5` — instant hover dictionary with character breakdown
- Review fix commits: `a122de78`, `342e9ae2`, `08994b43`, `6dc6249c`, `2bea49a6`, `f4af9228`, `0910f790`, `20c0a9f6`, `18965ed5`

## What shipped

- Desktop hover popover in the story reader: pinyin, HSK, definitions, saved
  status, character breakdown with IDS components, radicals, component meanings,
  and etymology hints. Server pre-renders hidden card nodes; `hover_dictionary.js`
  clones them into a single fixed popover (zero hover network roundtrip).
- Character data generated from makemeahanzi `dictionary.txt` into
  `priv/data/hanzi_components.json` with pinned checksum verification, hint
  overrides for 鸟/麦, LGPL/GPLv3/Unihan notices, and generator Python tests.
- Reading-aware pinyin/definition selection: concatenated pinyin segmentation
  guided by dictionary/CC-CEDICT character readings, erhua display vs lookup
  handling, tone-exact CC-CEDICT/dictionary selection, per-reading cards, and
  batched lookups (no N+1).
- URL-driven word selection (`?word=<token_id>`) via `handle_params/3` with
  reload/reconnect/multi-chapter restoration, invalid-param canonicalization,
  back/forward patching, `/zh` & `/ru` prefix preservation, language redirect
  query preservation, and navigation clearing. Custom-story terms gate protects
  cards/sheets and lazily builds cards on inline acceptance.
- Word sheet kept existing actions and gained a scrollable body, fixed close
  button, and breakdown.
- Accessibility: keyboard focus handling, Escape, visible component meanings,
  aria-describedby refresh, popover focus retention.

## Verification

- `mix compile --warnings-as-errors`
- `mix assets.build`
- `mix precommit` — **1587 tests, 0 failures (1 excluded)**
- `node --test scripts/test_hover_dictionary.mjs` — 5 tests passing
- `cd scripts && python3 -m unittest test_generate_hanzi_components.py` — 2 passing
- PR checks on `18965ed5`: Format/compile/assets pass, Tests pass, CodeRabbit pass.

## AI review rounds

CodeRabbit reviewed on `ai-review-now` + auto-review; every thread was replied to
and resolved. Rounds 1–9 findings were fixed (see `reviews/pr-round-*-triage.md`
and `*-fix-plan.md`): LiveView-patchable card store, reading-aware card keys,
multi-chapter URL restore, CC-CEDICT/dictionary reading selection, concatenated
pinyin ambiguity (可能/西南/别人), erhua handling, component dependency
broadcasts, `/zh` route prefix, word-sheet scroll, generator/license/check-sum,
focus/scroll/popover positioning and accessibility.

### Remaining follow-ups (deferred at bounded review-loop limit)

The loop exceeded the default 5-round cap (9 fix rounds completed) and was
stopped. The final round (`18965ed5`) had 3 remaining minor findings, replied to
and resolved as follow-ups:

1. **Preserve active chapter in word-history URLs** — `reader_path/2` records
   `?word=` but not the chapter; adding chapter state to reader URLs/handle_params
   should be done as a broader reader URL-routing change.
2. **Reject conflicting explicit tones when borrowing CC-CEDICT definitions** —
   in `WordBreakdown.choose_definitions/3`, allow base-pinyin borrowing only when
   tone signatures match or one side has no explicit tone (neutral tone).
3. **Deduplicate candidate base readings during alignment backtracking** — map
   candidate readings to `TonePairs.base_pinyin/1` and `Enum.uniq/1` in
   `do_align_candidates/6` before recursing.

Also deferred from round 1: full simplified-IDS remap for upstream makemeahanzi
artifacts (e.g. 扬/汤 listing 昜); the breakdown still shows upstream IDS structure
for those chars.
