# Plan — Hover dictionary for story reader

## P1 — Fast word breakdown data layer
- [x] [P1-T1] Add `priv/data/hanzi_components.json` generated from
  makemeahanzi `dictionary.txt`; add generator script, LGPL/Unihan license file,
  and attribution updates (`priv/data/ATTRIBUTION.md`, `priv/data/README.md`,
  `/attribution` page).
- [x] [P1-T2] Add `LanguageApp.Content.HanziComponents` lazy loader
  (`:persistent_term`) with decomposition/radical/etymology lookup and component
  character extraction.
- [x] [P1-T3] Extend `LanguageApp.Content.Cedict` with batched
  `lookup_many/1` (single query per chunk, deterministic `choose/3` reuse).
- [x] [P1-T4] Add `LanguageApp.Content.WordBreakdown` that builds card maps
  for token words: effective pinyin/definitions (token entry → CC-CEDICT
  fallback), aligned per-character pinyin, char definitions, radical,
  components, etymology. Batched, no N+1.
- [x] [P1-T5] Tests: `hanzi_components_test.exs`, `word_breakdown_test.exs`,
  `cedict_test` additions if needed.

## P2 — Reader integration + hover UI + URL state
- [x] [P2-T1] Attach `card_key` to token views; build `:dictionary_cards` once
  at story mount; update cards in `word_definitions_updated` broadcast.
- [x] [P2-T2] Make selected word URL-driven: `?word=<token_id>`,
  `handle_params/3` restore/canonicalize (`replace: true`), token click/close
  use `push_patch`, clear `?word=` on chapter/sentence navigation.
- [x] [P2-T3] Reader components: shared `word_card` with character/components
  breakdown (sheet + hover template), `dictionary_templates/1`, token
  `data-card-key`; keep existing sheet IDs/tests working.
- [x] [P2-T4] Add `assets/js/hover_dictionary.js` `HoverDictionary` hook:
  desktop-pointer hover intent delay, clone template into fixed popover,
  edge-aware positioning, hide on leave/escape/scroll, click opens sheet,
  re-index on LiveView updates; register in `assets/js/app.js`.
- [x] [P2-T5] Tests: template/data-key markup, breakdown in sheet, `?word=`
  open/restore/close/canonicalize, catalog/no-entry fallback.

## P3 — Verify / review / ship
- [x] [P3-T1] `mix format`, `mix compile --warnings-as-errors`, scoped tests,
  `mix assets.build`, full `mix precommit`.
- [x] [P3-T2] Parallel review (elixir-reviewer, testing-reviewer,
  verification-runner) + fix cycle.
- [ ] [P3-T3] Commit, push, open PR, add `ai-review-now`, run AI review loop.
