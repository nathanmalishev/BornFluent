# Mini-plan 02 — Pinyin, sandhi and grading policy

**Goal:** deterministic Elixir rules that turn citation tones into surface tones + accept-sets, and turn a TonePerfect result into fair per-syllable outcomes/feedback copy.
**Depends on:** 01 (result shape). **Blocks:** 03, 04, 05, 06 (surface targets).
**Status:** COMPLETED. **Evidence:** `research/02-sandhi-grading.md`.

## Tasks

- [x] `[elixir]` Implement `LanguageApp.Practice.Pinyin`:
  - tone-mark ↔ tone-number conversion (including `ü/v`, neutral unmarked → 5, punctuation stripping) and numeric → display with marks for UI;
  - split tone-marked/numeric pinyin strings into syllables and map to Hanzi/grapheme positions using a standard Mandarin syllable inventory (greedy/DP; handles concatenated forms like `nǐhǎo`/`àihào` and tone marks placed on the correct vowel; punctuation/spaces preserved);
  - helpers `syllables_from_text_and_pinyin/2`, `citation_tones_from_tokens/1` (use `tokens[].surface`, `tokens[].pinyin`, `char_start`/`char_end`), returns `[%{hanzi, citation_pinyin, citation_tone}]`; return `{:error, reason}` rather than guessing when alignment fails.
  - Unit tests for 你好, 不是, 一起, 一天, 一个, 第一, 妈妈, 知道, 纸老虎, 保管好, 老保管, 一点儿, 留学生, 计算机, polyphone per-entry pinyin, punctuation. — `to_display/to_numeric`, `syllable_to_*`, `apply_tone/tone_of`, `strip_punctuation`; DP syllable inventory parsing (erhua `diǎnr` handled, erhua maps 点儿+儿 with 儿 → `r`/5); `syllables_from_text_and_pinyin/2` + `citation_tones_from_tokens/1` (char offset validation, polyphone per-entry pinyin); errors on mismatch/missing pinyin/invalid offsets.
- [x] `[elixir]` Implement `LanguageApp.Practice.Sandhi` (pure; no DB): `surface(hanzi_list, citation_tones, opts \\ [])` → `[%{index, hanzi, citation_tone, surface_tone, accept_set, rule_fired}]` plus notes; options `:segments` (word/phrase grouping), `:optional_neutral` (indexes), `:variety` (default `:putonghua`; `:taiwan` accepted-flag deferred), `:context` for 一 (ordinal/numbers).
  - Rules: T3+T3 → T2+T3 within segment; 3+ T3 chains grouped by provided word segments, default left-to-right heuristic + accept both 2-2-3 and 3-2-3 where ambiguous (纸老虎/保管好/老保管; use segmentation when provided); 不 before T4 → T2 else T4; 一 (yí before T4; yì before T1/T2/T3; yī final/ordinal/`第一`/number-final/before digit; neutral 看一看 optional); half-third non-final T3 accepted as low (accept-set includes low/full T3); sandhi-T2 accepts relaxed T2; T2 raising in `1-2-X`/`2-2-X` accepts T1-like; T4 lowering in `3-4-X`/`4-4-X` accepts mid-level; optional-neutral accepts 5 + citation; never apply sandhi across an explicit phrase break; do not fail on variant contours (v1 policy is tone-category only).
  - Output accept sets as tone numbers plus labels; e.g. 你好 → `你: {surface 2, accept [2,3], rule "t3_t3"}`, `好: {surface 3, accept [3]}`; 一起 → `一: surface 4, accept [4,1]`; 一个 → `一: surface 2, accept [2,1]`. — returns `%{syllables, notes}`; all rules implemented (T3 segments/chains + ambiguous accept sets, 不/A-not-A, 一 ordinal/number/final/redup/sandhi, optional neutral, T2 raising, T4 lowering, `:variety`, `:context`); `accept_labels` alongside `accept_set`.
- [x] `[elixir]` Implement `LanguageApp.Practice.Policy` (pure): `evaluate(normalized_result, surface_syllables, opts \\ [])` → `%{syllables: [...], notes: [...], summary: ...}`:
  - per-syllable outcome mapping per `research/02-sandhi-grading.md`:
    - `no_correction` + heard==expected + surface==citation → `exact`;
    - `no_correction` + heard != expected & heard ∈ accept_set (e.g. 你好 heard 2) → `accepted_variant` with rule fired;
    - `review`/`uncertain` + heard ∈ accept_set (esp. 一 where TonePerfect doesn't apply sandhi) → override `accepted_variant` (no red);
    - `no_correction` + heard ∉ accept_set and rule confident → `unclear`;
    - `review`/`uncertain` + heard ∉ accept_set → `wrong`/`unclear`; unassessable → `unassessable`;
    - null heard/expected → `unclear`/`unassessable` cautiously (never wrong).
  - Build `sandhi_notes` (e.g. "Third-tone sandhi: nǐ hǎo → ní hǎo"), per-syllable labels/copy templates (EN + optional zh), worst-dimension tip; never red for `accepted_variant`/`unclear`; under-application = soft style note; over-application = coach hint.
  - Map sentence/word dimension scores & decisions; helper for UI colour class based on decision band (80/65 thresholds).
  - Optionally add `explain_tone_error` MCP later; do not block on it. — outcomes exact/accepted_variant/unclear/wrong/unassessable; overrides for accepted variants; pinyin sandhi notes; EN+zh labels/copy; style_note/coach_hint; `summary` scores/dimensions/outcome_counts/worst_dimension/worst_tip/overall_outcome; `decision_for_score`, `color_class`, `color_class_for_score`, `decision_color_class`, `unassessable_copy`; handles null/missing tone and surface fallback.
- [x] `[elixir]` Unit tests `test/language_app/practice/pinyin_test.exs`, `sandhi_test.exs`, `policy_test.exs`: — 59 tests pass covering all worked examples, chains/segments, optional neutral, over/under-application, uncertain band, 一 override, null/unassessable, summary/helpers. worked examples 你好, 不是, 一起/一天/一个大意/第一, 纸老虎/保管好/老保管, 妈妈/知道, 3+ chain ambiguous accept, optional neutral, wrong tone review, uncertain band, 一 override, null/unassessable fields; assert no red outcome on accepted variants.

## Code pattern
```elixir
%{index: 0, hanzi: "你", citation_tone: 3, surface_tone: 2,
  accept_set: [2, 3], rule_fired: "t3_t3"}
```

## Acceptance / verification
- `mix compile --warnings-as-errors`
- `mix format --check-formatted`
- `mix test test/language_app/practice/pinyin_test.exs test/language_app/practice/sandhi_test.exs test/language_app/practice/policy_test.exs`

## Notes / risks
- TonePerfect's `expected` is citation tone; `heard` is estimate. Use TonePerfect's per-character numeric `pinyin` in `words[]` for runtime per-syllable citation tones; use content pinyin/`Practice.Pinyin` for pre-call targets.
- 3+ T3 policy is heuristic in v1; mark rule outputs so live-key validation (mini-plan 09) can refine without rewriting UI.
