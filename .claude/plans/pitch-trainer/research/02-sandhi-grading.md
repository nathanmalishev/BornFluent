# T2 — Sandhi, pinyin & grading policy evidence

Source docs: `docs/PITCH_TRAINER_RESEARCH.md` §5, `docs/PITCH_TRAINER_PLAN.md` §4.4, §8; Vendor sandhi blog `api.toneperfect.app/blog/tone-sandhi-in-pronunciation-scoring/`.

## Rules a grader must model
- **T3 + T3 → T2 + T3**: 你好 `nǐ hǎo` → `ní hǎo`; 老鼠 → láoshǔ.
- **3+ T3 chains group by morpho-syntactic/prosodic feet, not a flat scan**: 保管好 → báo guán hǎo (2-2-3); 老保管 → lǎo báo guǎn (3-2-3); 纸老虎 → zhǐ láo hǔ; 领导者 → líng dǎo zhě; 6-syllable run → feet. Ambiguous groupings accepted (2-2-3 and 3-2-3); natives ~83% on trisyllables; learners' dominant error is **over-application** (13–30%) vs under-application (3–8%).
- **Half-third**: non-phrase-final T3 = low-falling (21), no full 214 rise. Don't demand full dip.
- **Sandhi-T2** is slightly distinguishable from lexical T2 → accept relaxed rise.
- **T2 raising**: T2 between T1/T2 and another full tone may be high-falling (T1-like): 留学生, 国民党.
- **T4 lowering**: T4 between T3/T4 and T1/T4 becomes lower/flatter: 计算机, 感兴趣.
- **不 bù**: T2 before T4 (不是 búshì); T4 elsewhere; may neutralise in A-not-A (是不是).
- **一 yī**: yí before T4; yì before T1/T2/T3; yī when final / ordinal (第一) / number-final (十一) / before digit (一一); neutral in redup verbs (看一看) optional. 七/八 usually T1.
- **Neutral tone**: conditioned pitch after previous tone, short; optional-neutral words (知道, 朋友) accept both; ~15–20% of written syllables unstressed.
- **Erhua**: 儿 fuses into preceding rime; carries no tone; not a separate syllable; rare in Taiwan → don't require.
- **Taiwan Mandarin**: T2 often dipping 323, T3 31(2), narrower range, rare erhua/neutral → variety setting deferred, accept variants where possible.
- **Accept-set model** per syllable: e.g. final T3 `{T3 full 214, T3 low 21}`; non-final T3 `{T3 low}`; sandhi'd T3 `{relaxed T2, T3 low}`; 一/不 `{sandhi tone, citation tone}`; 3-3-3 `{2-2-3, 3-2-3}`; optional-neutral `{neutral, full}`; T2 in 1-2-X/2-2-X `{T2, T1-like}`; T4 in 3-4-X/4-4-X `{T4 full, mid-level}`.

## TonePerfect behaviour (vendor docs / blog)
- Handles **3+3** and **不 before T4** with accept sets; response example 你好: expected 3, heard 2, score 93, `no_correction`. Still reports heard tone.
- Does **not** apply 一 (deliberate).
- `pinyin` param with sandhi spelling does not override expected (dictionary reading kept); pinyin only picks polyphone readings. Send characters (`text`) recommended.
- 3+ chain handling must be verified with live key.
- `expected` in response is the dictionary/citation tone; `heard` is estimate; `decision` is authoritative band; `alternatives` probabilities per tone.

## Policy mapping (our layer)
- Pre-call/precompute: `Practice.Sandhi.surface(hanzi, citation_tones, opts)` produces per-syllable `{index, hanzi, citation_tone, surface_tone, accept_set, rule_fired}`.
- Post-call: map TonePerfect `words[]/phones[tone]/syllables[]` to per-syllable outcomes:
  - TonePerfect `no_correction` + heard == expected & no sandhi → `exact`.
  - TonePerfect `no_correction` + heard != expected but heard ∈ accept_set (e.g. 你好 heard 2) → `accepted_variant` with sandhi rule; UI shows "expected citation 3 → spoken 2 ✓ (third-tone sandhi)".
  - TonePerfect `review`/`uncertain` but heard ∈ accept_set (esp. 一) → override to `accepted_variant` (no red).
  - TonePerfect `no_correction` but heard ∉ accept_set and our rule confident (e.g. blind 一 misfire) → `unclear` (do not claim exact/wrong).
  - TonePerfect `review`/`uncertain` and heard ∉ accept_set → `wrong` / `unclear` respectively.
  - `assessable:false` → friendly reason; no score.
- Never red for `accepted_variant`/`unclear`; under-application of sandhi = soft style note; over-application = coach hint.
- Terminal UI: per-syllable chip (hanzi + surface pinyin + expected/heard tone), sandhi note list, sentence-level weighted feedback, per-dimension scores (no single opaque percentage).

## Pinyin needs (content)
- `dictionary_entries.pinyin` has tone marks (e.g. `àihào` concatenated, `bā`), `sentences.pinyin` is word-spaced with tone marks, `tokens[].pinyin` word-level with char offsets.
- Need `Practice.Pinyin`: tone-mark ↔ numeric conversion; split pinyin syllable strings into per-syllable/per-character tones for precomputed targets and reference assets (syllable inventory/trie or precompute via Python script). Runtime policy can use TonePerfect's per-character numeric pinyin, but pre-call canonical targets and reference contours need content-derived per-char citation tones.
- Pinyin/sandhi accept-sets can be computed in Elixir and cached in reference-contour/item metadata; do not depend on Python at runtime.

## Worked expectations (tests)
- 你好: citation `ni3 hao3`, surface `ni2 hao3`; accepted ─ heard 2 for 你 accepted with note.
- 不是: citation `bu4 shi4`, surface `bu2 shi4`; accepted.
- 一起: `yi4 qi3` (T4 before T3); 一天: `yi4 tian1`; 一个: `yi2 ge4` (before T4); 第一: `di4 yi1` (ordinal) → override TonePerfect (which doesn't apply 一).
- 纸老虎/保管好/老保管: accept both documented groupings where ambiguous; verify TonePerfect live.
- Unassessable reasons: no_speech/no_audio, too_short, different_content (≥10 Hanzi), incomplete_reading, etc.
