# Pitch Trainer — Live TonePerfect Validation Report

**Status:** Live-key validation executed 2026-12-18 with a `tp_live_…` key (key stored only in untracked `.env`; value never recorded here). **Full scoring matrix completed on TTS/seed audio; native/learner human recordings, real-device browser F0/chart checks, and owner privacy/terms sign-off remain pending.** Raw `mix practice.validate` output follows the findings section below.

## 1. Executive findings (live key)

- **Matrix:** 46 entries run via `mix practice.validate` (words, sentences, minimal-pair single syllables, wrong-tone controls, task/pinyin variants, mp3/webm/m4a formats, too-short/silent, different-content probe). 44 ok, 2 errors (expected invalid-audio + a now-fixed erhua pinyin bug), 2 unassessable (`different_content`, `no_audio`), **42 credits used**.
- **Latency (wall, server→vendor):** p50 **2004 ms**, p95 **5539 ms**, min 1175 ms, max 12615 ms (21-syllable sentence; shorter sentences 2.8–8.6 s; words ~1.2–3.4 s). All under the 30 s receive timeout; engine route `primary` for all 44 successes; no fallback observed.
- **Model/version:** `mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5` and `mandarin-human-v2-85741cdf3967-fbf73d85ee88`; service `model_version: oob-serving-rc8`, `zh-CN` status `experimental`.
- **Correct-audio false alarms:** **0 / 38** on TTS/seed model audio (no `wrong` outcome/unassessable; some neutral/uncertain tones produce `unclear`, never red). Audio set is Azure TTS / seed TTS, **not** native or learner human recordings — owner still must validate native/learner clips for real false-alarm rate.
- **Wrong-tone controls:** 5 minimal-pair wrong-prompt cases; **3 marked wrong**, 4 flagged wrong/unclear, **1 missed**: `妈` audio (T1) scored against `麻` (T2) returned expected 2/heard 2 score 89 `no_correction` → policy `exact` (T1↔T2 confusion). `妈` vs `马` (T1→expected T3) returned `uncertain` (tone score 67.2) → policy `unclear` (not red); `妈` vs `骂` and `汤` vs `躺`/`烫` returned `review` tone score 10 → policy `wrong`. Caution: single-syllable T1/T2 can be missed; do not over-claim tone-error detection.
- **Sandhi / hard cases:**
  - `你好`: vendor expected 3/heard 3 `no_correction`; policy surface 2, accept [2,3] → `accepted_variant` with soft style note, green (never red).
  - `不是`: vendor expected 4/heard 4 `no_correction` (TTS audio); policy surface 2 accept [2,4] → `accepted_variant` soft style note; sentence `是不是` (A-not-A) vendor expected 2/heard 2; policy accepts A-not-A [4,2,5].
  - `一起`/`一天`/`一个`: word with pinyin override → vendor expected citation T1 一, heard T1/T1/T2 (一个 tone score 77.7 `uncertain`); policy surface T4/T4/T2 with accept [4,1]/[4,1]/[2,1] → green accepted variants. Sentences without pinyin: vendor returned expected surface T4/T2 for 一; policy now uses content citation T1 + surface T4/T2 and green outcomes with accurate notes (`一 sandhi: yī qǐ → yì qǐ`).
  - `第一`: vendor expected T1/heard T1; policy `exact` with `yi_ordinal` rule.
  - 3+ T3: `纸老虎`, `保管好`, `老保管` all vendor expected/heard T3 `no_correction`; policy accepts both groupings ([2,3], [2], [3]) with `t3_chain` and soft style notes (green, no red).
  - `妈妈`: vendor first 妈 T1; second 妈 expected T1/heard T4 score 72.7 `uncertain` → policy `unclear` (not red); warning `pinyin_sandhi_or_unknown_reading_kept` from numeric pinyin override.
  - `知道`: vendor expected 道 T4/heard T4 `no_correction` → `exact`; optional-neutral 5 remains accepted when configured.
  - `一点儿`: initial live call failed HTTP 422 (`invalid_assessment`: pinyin `yi1 dianr3` invalid — erhua is 2 syllables for 3 Hanzi, provider requires one syllable per character). Fixed by omitting the optional pinyin override when numeric syllables ≠ Hanzi count. Post-fix targeted rerun (1 credit): 3 syllables 一 T4/T4, 点 T3/T3, 儿 `er2` T2/T2; with erhua `儿` accept [2,5] all green (`exact`/`accepted_variant`).
  - `长大` polyphone: vendor expected/heard 长 zhǎng T3, 大 T4; identical with and without pinyin override (`exact`); sentences with 长 (`一起长大`) also expected zhǎng T3.
  - Task effect (`一起` isolated_word vs connected_speech vs general): identical outcomes/scores, warnings `pinyin_reading_used`; no observable task difference in this sample.
  - Pinyin parameter: warns `pinyin_reading_used` for most words, `pinyin_sandhi_or_unknown_reading_kept` for 妈妈, forces citation expectation on 一 in `一个` (vendor marks uncertain where sentence/context without pinyin accepted surface 2), and is invalid for erhua; `长大` unaffected. Keep optional pinyin only when it converts to one valid numeric syllable per Hanzi (erhua skipped).
  - Alignment: all 8 sentences matched Hanzi count and mapped every token (9/9, 10/10, 6/6, 14/14, 5/5, 14/14, 19/19, 21/21); punctuation/whitespace skipped; `different_content` (short audio vs 21-Hanzi text) returned assessable false reason `different_content`, 0 credits; silent 1 s audio returned assessable false reason `no_audio`, 0 credits; 0.08 s clip returned 422 `invalid_audio`, 0 credits.
- **Formats:** mp3 (all words/sentences), webm/opus and m4a/aac (`word_nihao_webm`, `word_nihao_m4a`) accepted and scored; post-fix wav targeted run (`word_nihao_wav`) accepted with `accepted_variant,exact` (1 credit).
- **Credits used:** 42 (full matrix) + 3 (post-fix spot checks: `word_yidianr`, `sentence_nihao_yiqi`, `word_nihao_wav`) + 1 (erhua rerun) = **46 live credits**; 4 remain of the 50 free credits. Bad/failed/unassessable requests were free. Starter plan $10/mo = 2,500 credits; at 1 credit per ≤15 s clip, ~2,500 assessments/month (~$0.004/attempt).

## 2. Policy / code changes from live findings

1. **Erhua pinyin safety** (`Practice.maybe_put_pinyin` + `mix practice.validate`): omit optional pinyin override when numeric syllables do not equal Hanzi count (fixes 422 for 一点儿/erhua); unit-tested.
2. **Sentence phrase breaks** (`Sandhi.phrase_segments/1`, `Practice.surface_for_result`, validation harness): T3 sandhi/notes no longer cross punctuation/whitespace phrase breaks; `Policy.t3_groups` uses `sandhi_group`; content-derived citation tones preferred for sentence targets so 一/不 notes/rules are accurate. Verified live post-fix on `你好，我们一起学习吧。`: notes now `Third-tone sandhi: nǐ hǎo → ní hǎo` and `一 sandhi: yī qǐ → yì qǐ` (no `wǒ` in chain), 9/9 tokens aligned.
3. **Erhua `儿` handling** (`Pinyin` maps erhua suffix 儿 to `r`/tone 2; `Sandhi` accepts `[2, 5]` with rule `erhua`): matches `er2` heard/expected in live 一点儿; unit-tested.
4. **Policy exact/style-note refinement** (`Policy`): `exact` when `heard == expected == surface` (vendor may already report surface target, e.g. 一 before T4); under-application soft style note only when `heard == citation` (not merely vendor expected); unit-tested.
5. **Rollback flag** `PRACTICE_ENABLED=false` (or missing key) disables assessment/recording safely (items browsable; controller 503 `practice_unavailable`); unit-tested and documented.

## 3. Decisions recorded

- **Provider:** keep **TonePerfect** as primary behind `Practice.Assessment`; `zh-CN` is `experimental`, no false alarms on TTS/seed correct audio, one T1/T2 single-syllable miss and T3-control only `uncertain` → do **not** trial SpeechSuper/iFlytek now; re-evaluate after native/learner validation if false alarms exceed tolerance. Provider boundary allows swap.
- **Word model audio:** lazy generation + cache (with optional Oban `PrepareWordAudio` pre-generation) is sufficient for launch; pre-generating HSK 1–3 is optional/nice-to-have, not required. Azure TTS REST generated all validation word clips successfully.
- **Plan/cost:** Starter $10/mo (2,500 credits) fits MVP; 46 validation credits used (4 free credits remain); enable vendor budget/usage alerts. Per-attempt cost ~1 credit for ≤15 s sentences/words (~$0.004 on Starter). Long 15–30 s sentences cost 2 credits.
- **Rollback:** `PRACTICE_ENABLED=false` or missing key disables Practice assessment (verified in tests); document in release checklist.

## 4. Known limitations & remaining manual validation (T4)

- **Native and learner human recordings not yet run:** false-alarm/wrong-tone numbers above are TTS-only; owner should record the mini-plan 09 native/learner clip set (including deliberately wrong tones, long ~15 s sentence, incomplete reading, webm Chrome / m4a Safari / wav, quiet/noisy phone mics) and re-run `mix practice.validate` with the existing manifest format.
- **Device/browser matrix pending:** real mic recording, playback sync ±100 ms, syllable highlight, click-to-seek, reduced-motion, empty-pitch fallback on Chrome desktop, Android Chrome, iOS Safari; Bluetooth/phone mic F0; compare client F0 vs offline `librosa.pyin` on 5 clips (librosa install not available in this environment; `scripts/README_PITCH_REFERENCE.md` documents the dev venv). Extractor synthetic self-check (`node scripts/check_f0.mjs`) passes.
- **T1/T2 single-syllable false negative** observed (妈 vs 麻); UI policy never marks accepted/unclear red, but do not promise perfect tone-error detection. `incomplete_reading`/'long ~15 s' and `content_mismatch_suspected` with real speech still need owner recordings.
- **Owner actions:** set production Fly secret `TONEPERFECT_API_KEY=tp_live_…`, verify live privacy/terms links and sign off vendor privacy/terms/DPA, complete browser/device manual checklist, and verify rollback (`PRACTICE_ENABLED=false` / key removed).

## 5. Raw generated matrix report (pre-post-fix run, 46 entries)

# Pitch Trainer — Live TonePerfect Validation Report

Generated: 2026-12-18T20:50:36.501256Z  
Manifest: `/tmp/practice_validation/manifest.json`  
Key type: **live** (key value is never recorded)  
Entries: 46 (ok: 44, errors: 2, unassessable: 2)  
Credits used (vendor-reported): **42**  
Wall latency ms: p50 **2004**, p95 **5539** (min 1175, max 12615)  
Correct-audio entries: 38; false alarms: **0**  
Wrong-tone controls: 5; flagged wrong/unclear: **4** (marked wrong: 3)  
Model versions observed: ["mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", "mandarin-human-v2-85741cdf3967-fbf73d85ee88"]  
Engine routes observed: ["primary"]  

> This report was generated by `mix practice.validate`. Audio files are referenced by local path only; no audio or API keys are stored in this report. Test-key responses are fixed fixtures and are not real scoring evidence.

## Entries overview

| id | kind | task | text | assessable | reason | overall | tone | fluency | policy outcomes | credits | latency_ms |
|---|---|---|---|---|---|---|---|---|---|---|---|
| word_nihao | word | isolated_word | 你好 | true |  | 98.4 | 99.4 | — | accepted_variant,exact | 1 | 3353 |
| word_bushi | word | isolated_word | 不是 | true |  | 99.0 | 99.4 | — | accepted_variant,exact | 1 | 2004 |
| word_yiqi | word | isolated_word | 一起 | true |  | 96.2 | 95.8 | — | accepted_variant,exact | 1 | 1892 |
| word_yitian | word | isolated_word | 一天 | true |  | 91.1 | 93.5 | — | accepted_variant,exact | 1 | 1873 |
| word_yige | word | isolated_word | 一个 | true |  | 90.1 | 88.8 | — | accepted_variant,exact | 1 | 2204 |
| word_diyi | word | isolated_word | 第一 | true |  | 97.9 | 99.0 | — | exact,exact | 1 | 2972 |
| word_henhao | word | isolated_word | 很好 | true |  | 98.9 | 98.5 | — | accepted_variant,exact | 1 | 2629 |
| word_wohenhao | word | isolated_word | 我很好 | true |  | 95.1 | 98.2 | 96.5 | accepted_variant,accepted_variant,exact | 1 | 2439 |
| word_zhilaohu | word | isolated_word | 纸老虎 | true |  | 98.5 | 97.4 | 99.4 | accepted_variant,accepted_variant,exact | 1 | 2235 |
| word_baoguanhao | word | isolated_word | 保管好 | true |  | 99.1 | 98.5 | 99.1 | accepted_variant,accepted_variant,exact | 1 | 2243 |
| word_laobaoguan | word | isolated_word | 老保管 | true |  | 96.8 | 97.7 | 99.1 | accepted_variant,accepted_variant,exact | 1 | 2307 |
| word_mama | word | isolated_word | 妈妈 | true |  | 89.8 | 90.8 | — | exact,exact | 1 | 2872 |
| word_zhidao | word | isolated_word | 知道 | true |  | 98.3 | 100.0 | — | exact,exact | 1 | 1886 |
| word_yidianr | word | isolated_word | 一点儿 |  |  | — | — | — |  | 0 | 1310 |
| word_zhangda | word | isolated_word | 长大 | true |  | 97.7 | 99.0 | — | exact,exact | 1 | 1931 |
| sentence_nihao_yiqi | sentence | connected_speech | 你好，我们一起学习吧。 | true |  | 95.4 | 94.3 | 99.2 | accepted_variant,accepted_variant,exact,exact,exact,exact,exact,exact,unclear | 1 | 3793 |
| sentence_bushi_anotA | sentence | connected_speech | 你的钱包是不是在书里？ | true |  | 99.2 | 98.4 | 99.6 | exact,exact,exact,exact,exact,accepted_variant,exact,exact,exact,exact | 1 | 3962 |
| sentence_yige | sentence | connected_speech | 我有一个姐姐。 | true |  | 98.3 | 94.8 | 99.4 | accepted_variant,exact,exact,exact,accepted_variant,unclear | 1 | 2785 |
| sentence_diyi | sentence | connected_speech | 我开始做第一个菜，可是火太大了。 | true |  | 99.1 | 96.9 | 99.2 | exact,exact,exact,exact,exact,accepted_variant,exact,exact,exact,exact,exact,exact,exact,exact | 1 | 5539 |
| sentence_mama | sentence | connected_speech | 妈妈做午饭。 | true |  | 97.7 | 94.1 | 99.3 | exact,unclear,exact,exact,exact | 1 | 4527 |
| sentence_yidianr | sentence | connected_speech | 那天以后，我每天都早一点儿回家。 | true |  | 99.1 | 97.8 | 99.4 | exact,exact,exact,exact,accepted_variant,exact,exact,exact,exact,exact,exact,unclear,exact,exact | 1 | 5353 |
| sentence_changda | sentence | connected_speech | 那些和我一起长大的书，现在都放在哪儿了呢？ | true |  | 99.0 | 96.4 | 99.2 | exact,exact,exact,exact,exact,accepted_variant,exact,exact,exact,exact,exact,exact,exact,exact,exact,exact,unclear,exact,exact | 1 | 8578 |
| sentence_zhidao | sentence | connected_speech | 老人知道我家里钱不多，所以从来没有收过我的钱。 | true |  | 98.5 | 97.9 | 99.2 | exact,exact,exact,exact,exact,exact,exact,exact,exact,exact,accepted_variant,exact,exact,unclear,exact,exact,exact,exact,exact,exact,exact | 1 | 12615 |
| clip_ma1_correct | word | isolated_word | 妈 | true |  | 100.0 | 100.0 | — | exact | 1 | 1609 |
| clip_ma2_correct | word | isolated_word | 麻 | true |  | 99.8 | 100.0 | — | exact | 1 | 1784 |
| clip_ma3_correct | word | isolated_word | 马 | true |  | 94.7 | 94.7 | — | exact | 1 | 1963 |
| clip_ma4_correct | word | isolated_word | 骂 | true |  | 99.7 | 100.0 | — | exact | 1 | 1941 |
| clip_mai3_correct | word | isolated_word | 买 | true |  | 89.0 | 89.0 | — | exact | 1 | 1576 |
| clip_mai4_correct | word | isolated_word | 卖 | true |  | 94.2 | 100.0 | — | exact | 1 | 1242 |
| clip_tang1_correct | word | isolated_word | 汤 | true |  | 89.5 | 100.0 | — | exact | 1 | 1541 |
| clip_tang2_correct | word | isolated_word | 糖 | true |  | 94.7 | 100.0 | — | exact | 1 | 1518 |
| clip_tang3_correct | word | isolated_word | 躺 | true |  | 87.5 | 87.5 | — | exact | 1 | 2337 |
| clip_tang4_correct | word | isolated_word | 烫 | true |  | 94.2 | 100.0 | — | exact | 1 | 1720 |
| clip_ma1_vs_ma2 | word | isolated_word | 麻 | true |  | 89.0 | 89.0 | — | exact | 1 | 1948 |
| clip_ma1_vs_ma3 | word | isolated_word | 马 | true |  | 67.2 | 67.2 | — | unclear | 1 | 1692 |
| clip_ma1_vs_ma4 | word | isolated_word | 骂 | true |  | 10.0 | 10.0 | — | wrong | 1 | 1517 |
| clip_tang1_vs_tang3 | word | isolated_word | 躺 | true |  | 10.0 | 10.0 | — | wrong | 1 | 1987 |
| clip_tang1_vs_tang4 | word | isolated_word | 烫 | true |  | 10.0 | 10.0 | — | wrong | 1 | 1726 |
| word_yiqi_task_connected_speech | word | connected_speech | 一起 | true |  | 96.2 | 95.8 | — | accepted_variant,exact | 1 | 1763 |
| word_yiqi_task_general | word | general | 一起 | true |  | 96.2 | 95.8 | — | accepted_variant,exact | 1 | 2038 |
| word_zhangda_no_pinyin | word | isolated_word | 长大 | true |  | 97.7 | 99.0 | — | exact,exact | 1 | 2114 |
| word_nihao_webm | word | isolated_word | 你好 | true |  | 98.3 | 98.9 | — | accepted_variant,exact | 1 | 2555 |
| word_nihao_m4a | word | isolated_word | 你好 | true |  | 98.3 | 99.2 | — | accepted_variant,exact | 1 | 2027 |
| content_different_probe | sentence | connected_speech | 老人知道我家里钱不多，所以从来没有收过我的钱。 | false | different_content | — | — | — | unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable,unassessable | 0 | 1297 |
| short_clip | word | isolated_word | 你好 |  |  | — | — | — |  | 0 | 622 |
| silent_clip | word | isolated_word | 你好 | false | no_audio | — | — | — | unassessable,unassessable | 0 | 1175 |

## Entry details


### word_nihao — word / isolated_word

- text: `你好` (pinyin: `nǐ hǎo`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_nihao.mp3` (audio/mpeg)
- ok: true, latency_ms: 3353, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_64db37a02a474f9e99a743dcc89dbc7e", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 97.6, final: 99.7, tone: 99.4, overall: 98.4, fluency: nil, pronunciation: 98.4, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 你 | ni3 | 3 | 3 | 98.8 | no_correction | 141–291 |
| 1 | 好 | hao3 | 3 | 3 | 100.0 | no_correction | 291–694 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 你 | 3→2 | 3 | accepted_variant | t3_t3 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 好 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["Third-tone sandhi: nǐ hǎo → ní hǎo"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_bushi — word / isolated_word

- text: `不是` (pinyin: `bùshì`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_bushi.mp3` (audio/mpeg)
- ok: true, latency_ms: 2004, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_b859c926f9da477fbe3fc8915bf30c75", duration_ms: 1872, test?: false
- warnings: ["pinyin_reading_used"]
- scores: %{initial: 99.5, final: 100.0, tone: 99.4, overall: 99.0, fluency: nil, pronunciation: 99.0, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 不 | bu4 | 4 | 4 | 98.8 | no_correction | 141–352 |
| 1 | 是 | shi4 | 4 | 4 | 100.0 | no_correction | 352–633 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 不 | 4→2 | 4 | accepted_variant | bu_before_t4 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 是 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
        - policy notes: ["不 sandhi: bù shì → bú shì"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_yiqi — word / isolated_word

- text: `一起` (pinyin: `yīqǐ`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_yiqi.mp3` (audio/mpeg)
- ok: true, latency_ms: 1892, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_4dcfab65c50c415a84e990db59c95623", duration_ms: 1872, test?: false
- warnings: ["pinyin_reading_used"]
- scores: %{initial: 92.2, final: 98.7, tone: 95.8, overall: 96.2, fluency: nil, pronunciation: 96.2, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 一 | yi1 | 1 | 1 | 96.2 | no_correction | 141–312 |
| 1 | 起 | qi3 | 3 | 3 | 95.5 | no_correction | 312–633 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 一 | 1→4 | 1 | accepted_variant | yi_before_non_t4 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 4. |
| 1 | 起 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["一 sandhi: yī qǐ → yì qǐ"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_yitian — word / isolated_word

- text: `一天` (pinyin: `yītiān`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_yitian.mp3` (audio/mpeg)
- ok: true, latency_ms: 1873, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_fe5cbe5eae184aeba910241022532e75", duration_ms: 1872, test?: false
- warnings: ["pinyin_reading_used"]
- scores: %{initial: 92.3, final: 98.1, tone: 93.5, overall: 91.1, fluency: nil, pronunciation: 91.1, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 一 | yi1 | 1 | 1 | 87.0 | no_correction | 141–301 |
| 1 | 天 | tian1 | 1 | 1 | 100.0 | no_correction | 301–694 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 一 | 1→4 | 1 | accepted_variant | yi_before_non_t4 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 4. |
| 1 | 天 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
        - policy notes: ["一 sandhi: yī tiān → yì tiān"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_yige — word / isolated_word

- text: `一个` (pinyin: `yīgè`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_yige.mp3` (audio/mpeg)
- ok: true, latency_ms: 2204, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_022ca92bf7924310979da543f01bd610", duration_ms: 1872, test?: false
- warnings: ["pinyin_reading_used"]
- scores: %{initial: 100.0, final: 100.0, tone: 88.8, overall: 90.1, fluency: nil, pronunciation: 90.2, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 一 | yi1 | 1 | 2 | 77.7 | uncertain | 161–322 |
| 1 | 个 | ge4 | 4 | 4 | 99.9 | no_correction | 322–553 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 一 | 1→2 | 2 | accepted_variant | yi_before_t4 | Accepted | 一 sandhi accepted: yī → yí before a 4th tone. |
| 1 | 个 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
        - policy notes: ["一 sandhi: yī gè → yí gè"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_diyi — word / isolated_word

- text: `第一` (pinyin: `dìyī`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_diyi.mp3` (audio/mpeg)
- ok: true, latency_ms: 2972, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_cb68b053a7974ba0b311f344b289f658", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 97.8, final: 99.8, tone: 99.0, overall: 97.9, fluency: nil, pronunciation: 97.9, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 第 | di4 | 4 | 4 | 100.0 | no_correction | 141–332 |
| 1 | 一 | yi1 | 1 | 1 | 97.9 | no_correction | 332–553 |
- policy outcomes: `exact, exact`; counts: %{exact: 2, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 第 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 1 | 一 | 1→1 | 1 | exact | yi_ordinal | Correct | Correct tone 1. |
        - policy notes: ["一 keeps citation yī: dì yī"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_henhao — word / isolated_word

- text: `很好` (pinyin: `hěnhǎo`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_henhao.mp3` (audio/mpeg)
- ok: true, latency_ms: 2629, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_5095d908874f4d078a452cdeb822999c", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 99.5, final: 99.0, tone: 98.5, overall: 98.9, fluency: nil, pronunciation: 98.9, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 很 | hen3 | 3 | 3 | 98.0 | no_correction | 181–392 |
| 1 | 好 | hao3 | 3 | 3 | 98.9 | no_correction | 392–754 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 很 | 3→2 | 3 | accepted_variant | t3_t3 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 好 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["Third-tone sandhi: hěn hǎo → hén hǎo"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_wohenhao — word / isolated_word

- text: `我很好` (pinyin: `wǒ hěn hǎo`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_wohenhao.mp3` (audio/mpeg)
- ok: true, latency_ms: 2439, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_304f4ea7c848430cacff9ea1278b22e8", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 98.6, tone: 98.2, overall: 95.1, fluency: 96.5, pronunciation: 95.1, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 我 | wo3 | 3 | 3 | 95.1 | no_correction | 141–281 |
| 1 | 很 | hen3 | 3 | 3 | 100.0 | no_correction | 281–523 |
| 2 | 好 | hao3 | 3 | 3 | 99.4 | no_correction | 523–875 |
- policy outcomes: `accepted_variant, accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 2}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 我 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 很 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 2 | 好 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["Third-tone sandhi: wǒ hěn hǎo → wó hén hǎo"]

        - alignment: %{count_aligned?: true, expected_hanzi: 3, result_syllables: 3, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_zhilaohu — word / isolated_word

- text: `纸老虎` (pinyin: `zhǐlǎohǔ`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_zhilaohu.mp3` (audio/mpeg)
- ok: true, latency_ms: 2235, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_27efd23916114f14ba2f5f76086dbc2e", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 97.3, final: 99.6, tone: 97.4, overall: 98.5, fluency: 99.4, pronunciation: 98.5, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 纸 | zhi3 | 3 | 3 | 100.0 | no_correction | 161–332 |
| 1 | 老 | lao3 | 3 | 3 | 98.5 | no_correction | 332–563 |
| 2 | 虎 | hu3 | 3 | 3 | 93.6 | no_correction | 563–774 |
- policy outcomes: `accepted_variant, accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 2}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 纸 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 老 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 2 | 虎 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["Third-tone sandhi: zhǐ lǎo hǔ → zhí láo hǔ"]

        - alignment: %{count_aligned?: true, expected_hanzi: 3, result_syllables: 3, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_baoguanhao — word / isolated_word

- text: `保管好` (pinyin: `bǎoguǎnhǎo`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_baoguanhao.mp3` (audio/mpeg)
- ok: true, latency_ms: 2243, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_bf338d398d8642ec811a70f43446011b", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 99.4, final: 98.5, tone: 98.5, overall: 99.1, fluency: 99.1, pronunciation: 99.1, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 保 | bao3 | 3 | 3 | 100.0 | no_correction | 141–342 |
| 1 | 管 | guan3 | 3 | 3 | 95.6 | no_correction | 342–573 |
| 2 | 好 | hao3 | 3 | 3 | 100.0 | no_correction | 573–915 |
- policy outcomes: `accepted_variant, accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 2}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 保 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 管 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 2 | 好 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["Third-tone sandhi: bǎo guǎn hǎo → báo guán hǎo"]

        - alignment: %{count_aligned?: true, expected_hanzi: 3, result_syllables: 3, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_laobaoguan — word / isolated_word

- text: `老保管` (pinyin: `lǎobǎoguǎn`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_laobaoguan.mp3` (audio/mpeg)
- ok: true, latency_ms: 2307, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_0e85cdc6523a45e592aa387150090d64", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 97.5, final: 96.9, tone: 97.7, overall: 96.8, fluency: 99.1, pronunciation: 96.8, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 老 | lao3 | 3 | 3 | 96.8 | no_correction | 161–342 |
| 1 | 保 | bao3 | 3 | 3 | 96.3 | no_correction | 342–533 |
| 2 | 管 | guan3 | 3 | 3 | 100.0 | no_correction | 533–875 |
- policy outcomes: `accepted_variant, accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 2}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 老 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 保 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 2 | 管 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["Third-tone sandhi: lǎo bǎo guǎn → láo báo guǎn"]

        - alignment: %{count_aligned?: true, expected_hanzi: 3, result_syllables: 3, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_mama — word / isolated_word

- text: `妈妈` (pinyin: `māma`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_mama.mp3` (audio/mpeg)
- ok: true, latency_ms: 2872, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_813e26a296334b33a39fdb39c415d886", duration_ms: 1872, test?: false
- warnings: ["pinyin_sandhi_or_unknown_reading_kept"]
- scores: %{initial: 93.2, final: 98.9, tone: 90.8, overall: 89.8, fluency: nil, pronunciation: 89.8, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 妈 | ma1 | 1 | 1 | 100.0 | no_correction | 161–322 |
| 1 | 妈 | ma1 | 1 | 1 | 81.5 | no_correction | 322–533 |
- policy outcomes: `exact, exact`; counts: %{exact: 2, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 妈 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 1 | 妈 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_zhidao — word / isolated_word

- text: `知道` (pinyin: `zhīdào`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_zhidao.mp3` (audio/mpeg)
- ok: true, latency_ms: 1886, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_22bff21236a749359b03723c4dc916a5", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 98.6, final: 99.2, tone: 100.0, overall: 98.3, fluency: nil, pronunciation: 98.3, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 知 | zhi1 | 1 | 1 | 100.0 | no_correction | 161–362 |
| 1 | 道 | dao4 | 4 | 4 | 100.0 | no_correction | 362–674 |
- policy outcomes: `exact, exact`; counts: %{exact: 2, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 知 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 1 | 道 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_yidianr — word / isolated_word

- text: `一点儿` (pinyin: `yīdiǎnr`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_yidianr.mp3` (audio/mpeg)
- ok: false, latency_ms: 1310, credits: 0
- error: %{code: "invalid_assessment", reason: ":invalid_request", status: 422}
        - result syllables: none


### word_zhangda — word / isolated_word

- text: `长大` (pinyin: `zhǎngdà`)
- tags: ["correct_audio", "word"]
- audio: `/tmp/practice_validation/words/word_zhangda.mp3` (audio/mpeg)
- ok: true, latency_ms: 1931, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_378ca0a3f18b4ed9b6c7cbb555199c7b", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 98.9, final: 97.2, tone: 99.0, overall: 97.7, fluency: nil, pronunciation: 97.7, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 长 | zhang3 | 3 | 3 | 100.0 | no_correction | 161–402 |
| 1 | 大 | da4 | 4 | 4 | 97.9 | no_correction | 402–573 |
- policy outcomes: `exact, exact`; counts: %{exact: 2, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 长 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 1 | 大 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### sentence_nihao_yiqi — sentence / connected_speech

- text: `你好，我们一起学习吧。` (pinyin: `Nǐ hǎo, wǒmen yìqǐ xuéxí ba.`)
- tags: ["correct_audio", "sentence", "sandhi", "t3t3", "yi_sandhi", "neutral", "punctuation"]
- audio: `priv/static/uploads/seed/audio/hsk1-5/chapter-2/sentence-3.mp3` (audio/mpeg)
- ok: true, latency_ms: 3793, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_1b8c2915487c41e9ba70b5717ec24268", duration_ms: 2928, test?: false
- warnings: []
- scores: %{initial: 98.3, final: 98.8, tone: 94.3, overall: 95.4, fluency: 99.2, pronunciation: 96.3, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 你 | ni3 | 3 | 3 | 100.0 | no_correction | 80–210 |
| 1 | 好 | hao3 | 3 | 3 | 100.0 | no_correction | 210–541 |
| 2 | 我 | wo3 | 3 | 3 | 94.5 | no_correction | 802–962 |
| 3 | 们 | men5 | 5 | 5 | 87.7 | no_correction | 962–1092 |
| 4 | 一 | yi4 | 4 | 4 | 100.0 | no_correction | 1092–1203 |
| 5 | 起 | qi3 | 3 | 3 | 100.0 | no_correction | 1203–1403 |
| 6 | 学 | xue2 | 2 | 2 | 100.0 | no_correction | 1403–1614 |
| 7 | 习 | xi2 | 2 | 2 | 100.0 | no_correction | 1614–1804 |
| 8 | 吧 | ba5 | 5 | 4 | 66.5 | uncertain | 1804–1995 |
- policy outcomes: `accepted_variant, accepted_variant, exact, exact, exact, exact, exact, exact, unclear`; counts: %{exact: 6, unassessable: 0, unclear: 1, wrong: 0, accepted_variant: 2}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 你 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 好 | 3→2 | 3 | accepted_variant | t3_chain | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 2 | 我 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 3 | 们 | 5→5 | 5 | exact |  | Correct | Correct tone 5. |
| 4 | 一 | 4→4 | 4 | exact | yi_before_non_t4 | Correct | Correct tone 4. |
| 5 | 起 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 6 | 学 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |
| 7 | 习 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |
| 8 | 吧 | 5→5 | 4 | unclear |  | Unclear | Not clear enough to judge — listen and try again. |
        - policy notes: ["Third-tone sandhi: nǐ hǎo wǒ → ní háo wǒ", "一 sandhi: yì qǐ → yì qǐ"]

        - alignment: %{count_aligned?: true, expected_hanzi: 9, result_syllables: 9, token_alignment: %{ok?: true, mapped_characters: 9, token_mapped: 9, tokens_by_position: [0, 1, 2, 3, 4, 5]}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### sentence_bushi_anotA — sentence / connected_speech

- text: `你的钱包是不是在书里？` (pinyin: `Nǐ de qiánbāo shì bu shì zài shū lǐ?`)
- tags: ["correct_audio", "sentence", "bu_sandhi", "a_not_a", "question"]
- audio: `priv/static/uploads/seed/audio/hsk2-6/chapter-2/sentence-2.mp3` (audio/mpeg)
- ok: true, latency_ms: 3962, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_4b6bdaaa86b044b48fd2f16f38b3fc8d", duration_ms: 2472, test?: false
- warnings: []
- scores: %{initial: 99.8, final: 99.6, tone: 98.4, overall: 99.2, fluency: 99.6, pronunciation: 99.2, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 你 | ni3 | 3 | 3 | 100.0 | no_correction | 120–231 |
| 1 | 的 | de5 | 5 | 5 | 100.0 | no_correction | 231–341 |
| 2 | 钱 | qian2 | 2 | 2 | 100.0 | no_correction | 341–552 |
| 3 | 包 | bao1 | 1 | 1 | 100.0 | no_correction | 552–803 |
| 4 | 是 | shi4 | 4 | 4 | 99.0 | no_correction | 964–1125 |
| 5 | 不 | bu2 | 2 | 2 | 94.1 | no_correction | 1125–1215 |
| 6 | 是 | shi4 | 4 | 4 | 92.9 | no_correction | 1215–1326 |
| 7 | 在 | zai4 | 4 | 4 | 98.3 | no_correction | 1326–1497 |
| 8 | 书 | shu1 | 1 | 1 | 100.0 | no_correction | 1497–1678 |
| 9 | 里 | li3 | 3 | 3 | 100.0 | no_correction | 1678–1858 |
- policy outcomes: `exact, exact, exact, exact, exact, accepted_variant, exact, exact, exact, exact`; counts: %{exact: 9, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 你 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 1 | 的 | 5→5 | 5 | exact |  | Correct | Correct tone 5. |
| 2 | 钱 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |
| 3 | 包 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 4 | 是 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 5 | 不 | 2→4 | 2 | accepted_variant | bu_reduplication_optional | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 4. |
| 6 | 是 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 7 | 在 | 4→4 | 4 | exact | t4_lowering | Correct | Correct tone 4. |
| 8 | 书 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 9 | 里 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["不 in A-not-A: shì bú shì (neutral or bú accepted)", "Tone 4 may flatten here: zài"]

        - alignment: %{count_aligned?: true, expected_hanzi: 10, result_syllables: 10, token_alignment: %{ok?: true, mapped_characters: 10, token_mapped: 10, tokens_by_position: [0, 1, 2, 3, 4, 5, 6]}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### sentence_yige — sentence / connected_speech

- text: `我有一个姐姐。` (pinyin: `Wǒ yǒu yí ge jiějie.`)
- tags: ["correct_audio", "sentence", "yi_sandhi"]
- audio: `priv/static/uploads/seed/audio/hsk1-1/chapter-1/sentence-2.mp3` (audio/mpeg)
- ok: true, latency_ms: 2785, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_433b8943e5ef4ef8a0f49ded02ab3174", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 99.9, final: 99.2, tone: 94.8, overall: 98.3, fluency: 99.4, pronunciation: 98.3, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 我 | wo3 | 3 | 3 | 100.0 | no_correction | 120–251 |
| 1 | 有 | you3 | 3 | 3 | 95.5 | no_correction | 251–412 |
| 2 | 一 | yi2 | 2 | 2 | 100.0 | no_correction | 412–503 |
| 3 | 个 | ge4 | 4 | 4 | 94.6 | no_correction | 503–644 |
| 4 | 姐 | jie3 | 3 | 3 | 100.0 | no_correction | 644–875 |
| 5 | 姐 | jie3 | 3 | 1 | 78.9 | uncertain | 875–1136 |
- policy outcomes: `accepted_variant, exact, exact, exact, accepted_variant, unclear`; counts: %{exact: 3, unassessable: 0, unclear: 1, wrong: 0, accepted_variant: 2}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 我 | 3→2 | 3 | accepted_variant | t3_t3 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 有 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 2 | 一 | 2→2 | 2 | exact | yi_before_t4 | Correct | Correct tone 2. |
| 3 | 个 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 4 | 姐 | 3→2 | 3 | accepted_variant | t3_t3 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 5 | 姐 | 3→3 | 1 | unclear |  | Unclear | Not clear enough to judge — listen and try again. |
        - policy notes: ["Third-tone sandhi: wǒ yǒu → wó yǒu", "一 sandhi: yí gè → yí gè", "Third-tone sandhi: jiě jiě → jié jiě"]

        - alignment: %{count_aligned?: true, expected_hanzi: 6, result_syllables: 6, token_alignment: %{ok?: true, mapped_characters: 6, token_mapped: 6, tokens_by_position: [0, 1, 2, 3, 4]}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### sentence_diyi — sentence / connected_speech

- text: `我开始做第一个菜，可是火太大了。` (pinyin: `Wǒ kāishǐ zuò dì yī gè cài, kěshì huǒ tài dà le.`)
- tags: ["correct_audio", "sentence", "yi_ordinal", "punctuation"]
- audio: `priv/static/uploads/seed/audio/hsk3-5/chapter-2/sentence-1.mp3` (audio/mpeg)
- ok: true, latency_ms: 5539, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_ecdbee33744740bdb0b82669f71824ba", duration_ms: 3504, test?: false
- warnings: []
- scores: %{initial: 97.3, final: 98.0, tone: 96.9, overall: 99.1, fluency: 99.2, pronunciation: 99.1, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 我 | wo3 | 3 | 3 | 99.4 | no_correction | 161–271 |
| 1 | 开 | kai1 | 1 | 1 | 100.0 | no_correction | 271–513 |
| 2 | 始 | shi3 | 3 | 3 | 97.6 | no_correction | 513–684 |
| 3 | 做 | zuo4 | 4 | 4 | 92.3 | no_correction | 684–896 |
| 4 | 第 | di4 | 4 | 4 | 100.0 | no_correction | 896–1067 |
| 5 | 一 | yi2 | 2 | 2 | 92.9 | no_correction | 1067–1208 |
| 6 | 个 | ge4 | 4 | 4 | 97.9 | no_correction | 1208–1329 |
| 7 | 菜 | cai4 | 4 | 4 | 100.0 | no_correction | 1329–1650 |
| 8 | 可 | ke3 | 3 | 3 | 97.4 | no_correction | 1832–2023 |
| 9 | 是 | shi4 | 4 | 4 | 94.2 | no_correction | 2023–2154 |
| 10 | 火 | huo3 | 3 | 3 | 96.4 | no_correction | 2154–2295 |
| 11 | 太 | tai4 | 4 | 4 | 100.0 | no_correction | 2295–2597 |
| 12 | 大 | da4 | 4 | 4 | 94.7 | no_correction | 2597–2779 |
| 13 | 了 | le5 | 5 | 5 | 93.3 | no_correction | 2779–2990 |
- policy outcomes: `exact, exact, exact, exact, exact, accepted_variant, exact, exact, exact, exact, exact, exact, exact, exact`; counts: %{exact: 13, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 我 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 1 | 开 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 2 | 始 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 3 | 做 | 4→4 | 4 | exact | t4_lowering | Correct | Correct tone 4. |
| 4 | 第 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 5 | 一 | 2→1 | 2 | accepted_variant | yi_ordinal | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 1. |
| 6 | 个 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 7 | 菜 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 8 | 可 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 9 | 是 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 10 | 火 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 11 | 太 | 4→4 | 4 | exact | t4_lowering | Correct | Correct tone 4. |
| 12 | 大 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 13 | 了 | 5→5 | 5 | exact |  | Correct | Correct tone 5. |
        - policy notes: ["Tone 4 may flatten here: zuò", "一 keeps citation yī: dì yí", "Tone 4 may flatten here: tài"]

        - alignment: %{count_aligned?: true, expected_hanzi: 14, result_syllables: 14, token_alignment: %{ok?: true, mapped_characters: 14, token_mapped: 14, tokens_by_position: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### sentence_mama — sentence / connected_speech

- text: `妈妈做午饭。` (pinyin: `Māma zuò wǔfàn.`)
- tags: ["correct_audio", "sentence", "neutral"]
- audio: `priv/static/uploads/seed/audio/hsk1-1/chapter-2/sentence-2.mp3` (audio/mpeg)
- ok: true, latency_ms: 4527, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_b4ef7c45febe47599cb024f92a3ad87b", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 96.7, final: 98.2, tone: 94.1, overall: 97.7, fluency: 99.3, pronunciation: 98.5, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 妈 | ma1 | 1 | 1 | 100.0 | no_correction | 100–251 |
| 1 | 妈 | ma1 | 1 | 4 | 72.7 | uncertain | 251–422 |
| 2 | 做 | zuo4 | 4 | 4 | 99.5 | no_correction | 422–644 |
| 3 | 午 | wu3 | 3 | 3 | 98.1 | no_correction | 644–825 |
| 4 | 饭 | fan4 | 4 | 4 | 100.0 | no_correction | 825–1157 |
- policy outcomes: `exact, unclear, exact, exact, exact`; counts: %{exact: 4, unassessable: 0, unclear: 1, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 妈 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 1 | 妈 | 1→1 | 4 | unclear |  | Unclear | Not clear enough to judge — listen and try again. |
| 2 | 做 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 3 | 午 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 4 | 饭 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |

        - alignment: %{count_aligned?: true, expected_hanzi: 5, result_syllables: 5, token_alignment: %{ok?: true, mapped_characters: 5, token_mapped: 5, tokens_by_position: [0, 1, 2]}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### sentence_yidianr — sentence / connected_speech

- text: `那天以后，我每天都早一点儿回家。` (pinyin: `Nà tiān yǐhòu, wǒ měitiān dōu zǎo yìdiǎnr huí jiā.`)
- tags: ["correct_audio", "sentence", "erhua"]
- audio: `priv/static/uploads/seed/audio/hsk3-2/chapter-3/sentence-4.mp3` (audio/mpeg)
- ok: true, latency_ms: 5353, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_f4f6f1f648504fbba35a815d92f0b69b", duration_ms: 3168, test?: false
- warnings: []
- scores: %{initial: 98.7, final: 98.1, tone: 97.8, overall: 99.1, fluency: 99.4, pronunciation: 99.1, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 那 | na4 | 4 | 4 | 97.2 | no_correction | 100–220 |
| 1 | 天 | tian1 | 1 | 1 | 100.0 | no_correction | 220–441 |
| 2 | 以 | yi3 | 3 | 3 | 98.4 | no_correction | 441–571 |
| 3 | 后 | hou4 | 4 | 4 | 100.0 | no_correction | 571–902 |
| 4 | 我 | wo3 | 3 | 3 | 97.6 | no_correction | 1042–1193 |
| 5 | 每 | mei3 | 3 | 3 | 100.0 | no_correction | 1193–1393 |
| 6 | 天 | tian1 | 1 | 1 | 100.0 | no_correction | 1393–1624 |
| 7 | 都 | dou1 | 1 | 1 | 92.6 | no_correction | 1624–1744 |
| 8 | 早 | zao3 | 3 | 3 | 100.0 | no_correction | 1744–1924 |
| 9 | 一 | yi4 | 4 | 4 | 91.9 | no_correction | 1924–2015 |
| 10 | 点 | dian3 | 3 | 3 | 96.9 | no_correction | 2015–2165 |
| 11 | 儿 | er2 | 2 | nil | — |  | 2165–2205 |
| 12 | 回 | hui2 | 2 | 2 | 97.4 | no_correction | 2205–2365 |
| 13 | 家 | jia1 | 1 | 1 | 100.0 | no_correction | 2365–2576 |
- policy outcomes: `exact, exact, exact, exact, accepted_variant, exact, exact, exact, exact, exact, exact, unclear, exact, exact`; counts: %{exact: 12, unassessable: 0, unclear: 1, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 那 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 1 | 天 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 2 | 以 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 3 | 后 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 4 | 我 | 3→2 | 3 | accepted_variant | t3_t3 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 5 | 每 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 6 | 天 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 7 | 都 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 8 | 早 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 9 | 一 | 4→4 | 4 | exact | yi_before_non_t4 | Correct | Correct tone 4. |
| 10 | 点 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 11 | 儿 | 2→2 | nil | unclear |  | Unclear | Not clear enough to judge — listen and try again. |
| 12 | 回 | 2→2 | 2 | exact | t2_raising | Correct | Correct tone 2. |
| 13 | 家 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
        - policy notes: ["Third-tone sandhi: wǒ měi → wó měi", "一 sandhi: yì diǎn → yì diǎn", "Tone 2 may sound like tone 1 here: huí"]

        - alignment: %{count_aligned?: true, expected_hanzi: 14, result_syllables: 14, token_alignment: %{ok?: true, mapped_characters: 14, token_mapped: 14, tokens_by_position: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### sentence_changda — sentence / connected_speech

- text: `那些和我一起长大的书，现在都放在哪儿了呢？` (pinyin: `Nàxiē hé wǒ yìqǐ zhǎngdà de shū, xiànzài dōu fàng zài nǎr le ne?`)
- tags: ["correct_audio", "sentence", "polyphone_chang", "t3t3", "neutral"]
- audio: `priv/static/uploads/seed/audio/hsk6-2/chapter-2/sentence-4.mp3` (audio/mpeg)
- ok: true, latency_ms: 8578, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_4117b7204b85489b96c1221a7009596c", duration_ms: 4272, test?: false
- warnings: []
- scores: %{initial: 97.5, final: 97.1, tone: 96.4, overall: 99.0, fluency: 99.2, pronunciation: 99.0, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 那 | na4 | 4 | 4 | 95.7 | no_correction | 100–240 |
| 1 | 些 | xie1 | 1 | 1 | 100.0 | no_correction | 240–421 |
| 2 | 和 | he2 | 2 | 2 | 100.0 | no_correction | 421–571 |
| 3 | 我 | wo3 | 3 | 3 | 99.0 | no_correction | 571–722 |
| 4 | 一 | yi4 | 4 | 4 | 100.0 | no_correction | 722–882 |
| 5 | 起 | qi3 | 3 | 3 | 99.0 | no_correction | 882–1203 |
| 6 | 长 | zhang3 | 3 | 3 | 98.9 | no_correction | 1203–1544 |
| 7 | 大 | da4 | 4 | 4 | 97.0 | no_correction | 1544–1674 |
| 8 | 的 | de5 | 5 | 5 | 97.9 | no_correction | 1674–1825 |
| 9 | 书 | shu1 | 1 | 1 | 100.0 | no_correction | 1825–2065 |
| 10 | 现 | xian4 | 4 | 4 | 91.3 | no_correction | 2366–2587 |
| 11 | 在 | zai4 | 4 | 4 | 100.0 | no_correction | 2587–2737 |
| 12 | 都 | dou1 | 1 | 1 | 100.0 | no_correction | 2737–2878 |
| 13 | 放 | fang4 | 4 | 4 | 96.2 | no_correction | 2878–3058 |
| 14 | 在 | zai4 | 4 | 4 | 100.0 | no_correction | 3058–3198 |
| 15 | 哪 | na3 | 3 | 3 | 97.0 | no_correction | 3198–3329 |
| 16 | 儿 | er2 | 2 | 3 | 79.1 | uncertain | 3329–3419 |
| 17 | 了 | le5 | 5 | 5 | 95.4 | no_correction | 3419–3519 |
| 18 | 呢 | ne5 | 5 | 5 | 85.4 | no_correction | 3519–3700 |
- policy outcomes: `exact, exact, exact, exact, exact, accepted_variant, exact, exact, exact, exact, exact, exact, exact, exact, exact, exact, unclear, exact, exact`; counts: %{exact: 17, unassessable: 0, unclear: 1, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 那 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 1 | 些 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 2 | 和 | 2→2 | 2 | exact | t2_raising | Correct | Correct tone 2. |
| 3 | 我 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 4 | 一 | 4→4 | 4 | exact | yi_before_non_t4 | Correct | Correct tone 4. |
| 5 | 起 | 3→2 | 3 | accepted_variant | t3_t3 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 6 | 长 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 7 | 大 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 8 | 的 | 5→5 | 5 | exact |  | Correct | Correct tone 5. |
| 9 | 书 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 10 | 现 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 11 | 在 | 4→4 | 4 | exact | t4_lowering | Correct | Correct tone 4. |
| 12 | 都 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 13 | 放 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 14 | 在 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 15 | 哪 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 16 | 儿 | 2→2 | 3 | unclear |  | Unclear | Not clear enough to judge — listen and try again. |
| 17 | 了 | 5→5 | 5 | exact |  | Correct | Correct tone 5. |
| 18 | 呢 | 5→5 | 5 | exact |  | Correct | Correct tone 5. |
        - policy notes: ["Tone 2 may sound like tone 1 here: hé", "一 sandhi: yì qǐ → yì qí", "Third-tone sandhi: qǐ zhǎng → qí zhǎng", "Tone 4 may flatten here: zài"]

        - alignment: %{count_aligned?: true, expected_hanzi: 19, result_syllables: 19, token_alignment: %{ok?: true, mapped_characters: 19, token_mapped: 19, tokens_by_position: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### sentence_zhidao — sentence / connected_speech

- text: `老人知道我家里钱不多，所以从来没有收过我的钱。` (pinyin: `Lǎorén zhīdào wǒ jiālǐ qián bù duō, suǒyǐ cónglái méiyǒu shōu guo wǒ de qián.`)
- tags: ["correct_audio", "sentence", "optional_neutral", "bu_sandhi"]
- audio: `priv/static/uploads/seed/audio/hsk6-2/chapter-1/sentence-4.mp3` (audio/mpeg)
- ok: true, latency_ms: 12615, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_6a437c99f42f426c9fc811a8568af9a4", duration_ms: 4416, test?: false
- warnings: []
- scores: %{initial: 99.2, final: 97.7, tone: 97.9, overall: 98.5, fluency: 99.2, pronunciation: 99.1, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 老 | lao3 | 3 | 3 | 99.5 | no_correction | 120–301 |
| 1 | 人 | ren2 | 2 | 2 | 100.0 | no_correction | 301–461 |
| 2 | 知 | zhi1 | 1 | 1 | 100.0 | no_correction | 461–602 |
| 3 | 道 | dao4 | 4 | 4 | 100.0 | no_correction | 602–772 |
| 4 | 我 | wo3 | 3 | 3 | 100.0 | no_correction | 772–873 |
| 5 | 家 | jia1 | 1 | 1 | 100.0 | no_correction | 873–1043 |
| 6 | 里 | li3 | 3 | 3 | 98.4 | no_correction | 1043–1174 |
| 7 | 钱 | qian2 | 2 | 2 | 100.0 | no_correction | 1174–1405 |
| 8 | 不 | bu4 | 4 | 4 | 100.0 | no_correction | 1405–1535 |
| 9 | 多 | duo1 | 1 | 1 | 100.0 | no_correction | 1535–1746 |
| 10 | 所 | suo3 | 3 | 3 | 98.9 | no_correction | 2107–2298 |
| 11 | 以 | yi3 | 3 | 3 | 97.1 | no_correction | 2298–2418 |
| 12 | 从 | cong2 | 2 | 2 | 100.0 | no_correction | 2418–2639 |
| 13 | 来 | lai2 | 2 | 4 | 73.5 | uncertain | 2639–2780 |
| 14 | 没 | mei2 | 2 | 2 | 94.2 | no_correction | 2780–2900 |
| 15 | 有 | you3 | 3 | 3 | 97.4 | no_correction | 2900–3010 |
| 16 | 收 | shou1 | 1 | 1 | 100.0 | no_correction | 3010–3191 |
| 17 | 过 | guo4 | 4 | 4 | 100.0 | no_correction | 3191–3322 |
| 18 | 我 | wo3 | 3 | 3 | 100.0 | no_correction | 3322–3432 |
| 19 | 的 | de5 | 5 | 5 | 96.2 | no_correction | 3432–3542 |
| 20 | 钱 | qian2 | 2 | 2 | 100.0 | no_correction | 3542–3863 |
- policy outcomes: `exact, exact, exact, exact, exact, exact, exact, exact, exact, exact, accepted_variant, exact, exact, unclear, exact, exact, exact, exact, exact, exact, exact`; counts: %{exact: 19, unassessable: 0, unclear: 1, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 老 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 1 | 人 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |
| 2 | 知 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 3 | 道 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 4 | 我 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 5 | 家 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 6 | 里 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 7 | 钱 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |
| 8 | 不 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 9 | 多 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 10 | 所 | 3→2 | 3 | accepted_variant | t3_t3 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 11 | 以 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 12 | 从 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |
| 13 | 来 | 2→2 | 4 | unclear | t2_raising | Unclear | Not clear enough to judge — listen and try again. |
| 14 | 没 | 2→2 | 2 | exact | t2_raising | Correct | Correct tone 2. |
| 15 | 有 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 16 | 收 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |
| 17 | 过 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |
| 18 | 我 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 19 | 的 | 5→5 | 5 | exact |  | Correct | Correct tone 5. |
| 20 | 钱 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |
        - policy notes: ["Third-tone sandhi: suǒ yǐ → suó yǐ", "Tone 2 may sound like tone 1 here: lái", "Tone 2 may sound like tone 1 here: méi"]

        - alignment: %{count_aligned?: true, expected_hanzi: 21, result_syllables: 21, token_alignment: %{ok?: true, mapped_characters: 21, token_mapped: 21, tokens_by_position: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14]}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_ma1_correct — word / isolated_word

- text: `妈` (pinyin: `mā`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_ma1.mp3` (audio/mpeg)
- ok: true, latency_ms: 1609, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_fcdf3b734ba346eab30aec1801511d0b", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 100.0, tone: 100.0, overall: 100.0, fluency: nil, pronunciation: 100.0, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 妈 | ma1 | 1 | 1 | 100.0 | no_correction | 161–331 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 妈 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_ma2_correct — word / isolated_word

- text: `麻` (pinyin: `má`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_ma2.mp3` (audio/mpeg)
- ok: true, latency_ms: 1784, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_e0f0e27439e54628a6ef6b21c92ce552", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 99.8, final: 100.0, tone: 100.0, overall: 99.8, fluency: nil, pronunciation: 99.8, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 麻 | ma2 | 2 | 2 | 100.0 | no_correction | 161–331 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 麻 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_ma3_correct — word / isolated_word

- text: `马` (pinyin: `mǎ`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_ma3.mp3` (audio/mpeg)
- ok: true, latency_ms: 1963, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_0817e0f283ea4d4985fe6bb4c2bf4198", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 100.0, tone: 94.7, overall: 94.7, fluency: nil, pronunciation: 94.7, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 马 | ma3 | 3 | 3 | 94.7 | no_correction | 161–331 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 马 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_ma4_correct — word / isolated_word

- text: `骂` (pinyin: `mà`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_ma4.mp3` (audio/mpeg)
- ok: true, latency_ms: 1941, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_b3cdb88326f64125b683a6bcf641c72c", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 99.7, final: 100.0, tone: 100.0, overall: 99.7, fluency: nil, pronunciation: 99.7, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 骂 | ma4 | 4 | 4 | 100.0 | no_correction | 161–351 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 骂 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_mai3_correct — word / isolated_word

- text: `买` (pinyin: `mǎi`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_mai3.mp3` (audio/mpeg)
- ok: true, latency_ms: 1576, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_06db3502d2374cf2b896a339da200d42", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 95.1, final: 99.3, tone: 89.0, overall: 89.0, fluency: nil, pronunciation: 89.0, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 买 | mai3 | 3 | 3 | 89.0 | no_correction | 161–452 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 买 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_mai4_correct — word / isolated_word

- text: `卖` (pinyin: `mài`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_mai4.mp3` (audio/mpeg)
- ok: true, latency_ms: 1242, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_5b3a2885537642998b377e5356765de3", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 94.2, final: 96.4, tone: 100.0, overall: 94.2, fluency: nil, pronunciation: 94.2, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 卖 | mai4 | 4 | 4 | 100.0 | no_correction | 161–472 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 卖 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_tang1_correct — word / isolated_word

- text: `汤` (pinyin: `tāng`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_tang1.mp3` (audio/mpeg)
- ok: true, latency_ms: 1541, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_a994aa1c6c5342d4903c7b77fa90f014", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 89.5, tone: 100.0, overall: 89.5, fluency: nil, pronunciation: 89.5, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 汤 | tang1 | 1 | 1 | 100.0 | no_correction | 141–512 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 汤 | 1→1 | 1 | exact |  | Correct | Correct tone 1. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_tang2_correct — word / isolated_word

- text: `糖` (pinyin: `táng`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_tang2.mp3` (audio/mpeg)
- ok: true, latency_ms: 1518, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_3afeba8952af4c88992f976f25520563", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 99.4, final: 94.7, tone: 100.0, overall: 94.7, fluency: nil, pronunciation: 94.7, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 糖 | tang2 | 2 | 2 | 100.0 | no_correction | 141–512 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 糖 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_tang3_correct — word / isolated_word

- text: `躺` (pinyin: `tǎng`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_tang3.mp3` (audio/mpeg)
- ok: true, latency_ms: 2337, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_5f2f2526390a4d1a825fe754d9806129", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 94.8, tone: 87.5, overall: 87.5, fluency: nil, pronunciation: 87.5, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 躺 | tang3 | 3 | 3 | 87.5 | no_correction | 141–533 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 躺 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_tang4_correct — word / isolated_word

- text: `烫` (pinyin: `tàng`)
- tags: ["correct_audio", "minimal_pair"]
- audio: `/tmp/practice_validation/words/clip_tang4.mp3` (audio/mpeg)
- ok: true, latency_ms: 1720, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_601df74706124be1af63a8dad879b381", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 94.2, tone: 100.0, overall: 94.2, fluency: nil, pronunciation: 94.2, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 烫 | tang4 | 4 | 4 | 100.0 | no_correction | 141–553 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 烫 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_ma1_vs_ma2 — word / isolated_word

- text: `麻` (pinyin: `má`)
- tags: ["wrong_tone_control", "minimal_pair_wrong_prompt"]
- audio: `/tmp/practice_validation/words/clip_ma1.mp3` (audio/mpeg)
- ok: true, latency_ms: 1948, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_31d03f0a6b164744b261cd41d600f8bd", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 100.0, tone: 89.0, overall: 89.0, fluency: nil, pronunciation: 89.0, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 麻 | ma2 | 2 | 2 | 89.0 | no_correction | 161–331 |
- policy outcomes: `exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 麻 | 2→2 | 2 | exact |  | Correct | Correct tone 2. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### clip_ma1_vs_ma3 — word / isolated_word

- text: `马` (pinyin: `mǎ`)
- tags: ["wrong_tone_control", "minimal_pair_wrong_prompt"]
- audio: `/tmp/practice_validation/words/clip_ma1.mp3` (audio/mpeg)
- ok: true, latency_ms: 1692, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_c56a7e2c23d04107951ca31a8a3f4b51", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 100.0, tone: 67.2, overall: 67.2, fluency: nil, pronunciation: 67.2, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 马 | ma3 | 3 | 1 | 67.2 | uncertain | 161–331 |
- policy outcomes: `unclear`; counts: %{exact: 0, unassessable: 0, unclear: 1, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 马 | 3→3 | 1 | unclear |  | Unclear | Not clear enough to judge — listen and try again. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: true, wrong_tone_control_marked_wrong?: false}


### clip_ma1_vs_ma4 — word / isolated_word

- text: `骂` (pinyin: `mà`)
- tags: ["wrong_tone_control", "minimal_pair_wrong_prompt"]
- audio: `/tmp/practice_validation/words/clip_ma1.mp3` (audio/mpeg)
- ok: true, latency_ms: 1517, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_cd01bc55a3894ecc9dc3c331eecddca7", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 100.0, tone: 10.0, overall: 10.0, fluency: nil, pronunciation: 10.0, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 骂 | ma4 | 4 | 1 | 10.0 | review | 161–331 |
- policy outcomes: `wrong`; counts: %{exact: 0, unassessable: 0, unclear: 0, wrong: 1, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 骂 | 4→4 | 1 | wrong |  | Try again | Expected tone 4, heard tone 1. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: true, wrong_tone_control_marked_wrong?: true}


### clip_tang1_vs_tang3 — word / isolated_word

- text: `躺` (pinyin: `tǎng`)
- tags: ["wrong_tone_control", "minimal_pair_wrong_prompt"]
- audio: `/tmp/practice_validation/words/clip_tang1.mp3` (audio/mpeg)
- ok: true, latency_ms: 1987, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_0ea99bd7556d46f69d4426b15a13951c", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 84.6, tone: 10.0, overall: 10.0, fluency: nil, pronunciation: 10.0, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 躺 | tang3 | 3 | 1 | 10.0 | review | 141–512 |
- policy outcomes: `wrong`; counts: %{exact: 0, unassessable: 0, unclear: 0, wrong: 1, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 躺 | 3→3 | 1 | wrong |  | Try again | Expected tone 3, heard tone 1. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: true, wrong_tone_control_marked_wrong?: true}


### clip_tang1_vs_tang4 — word / isolated_word

- text: `烫` (pinyin: `tàng`)
- tags: ["wrong_tone_control", "minimal_pair_wrong_prompt"]
- audio: `/tmp/practice_validation/words/clip_tang1.mp3` (audio/mpeg)
- ok: true, latency_ms: 1726, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_fd45361568a64b10bbbc56170cb93d7f", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 100.0, final: 83.1, tone: 10.0, overall: 10.0, fluency: nil, pronunciation: 10.0, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 烫 | tang4 | 4 | 1 | 10.0 | review | 141–512 |
- policy outcomes: `wrong`; counts: %{exact: 0, unassessable: 0, unclear: 0, wrong: 1, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 烫 | 4→4 | 1 | wrong |  | Try again | Expected tone 4, heard tone 1. |

        - alignment: %{count_aligned?: true, expected_hanzi: 1, result_syllables: 1, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: true, wrong_tone_control_marked_wrong?: true}


### word_yiqi_task_connected_speech — word / connected_speech

- text: `一起` (pinyin: `yīqǐ`)
- tags: ["correct_audio", "task_effect"]
- audio: `/tmp/practice_validation/words/word_yiqi.mp3` (audio/mpeg)
- ok: true, latency_ms: 1763, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_fa70428ff428493893d606e5daa29413", duration_ms: 1872, test?: false
- warnings: ["pinyin_reading_used"]
- scores: %{initial: 92.2, final: 98.7, tone: 95.8, overall: 96.2, fluency: nil, pronunciation: 96.2, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 一 | yi1 | 1 | 1 | 96.2 | no_correction | 141–312 |
| 1 | 起 | qi3 | 3 | 3 | 95.5 | no_correction | 312–633 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 一 | 1→4 | 1 | accepted_variant | yi_before_non_t4 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 4. |
| 1 | 起 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["一 sandhi: yī qǐ → yì qǐ"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_yiqi_task_general — word / general

- text: `一起` (pinyin: `yīqǐ`)
- tags: ["correct_audio", "task_effect"]
- audio: `/tmp/practice_validation/words/word_yiqi.mp3` (audio/mpeg)
- ok: true, latency_ms: 2038, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_fee1f3ee795f488d92c49815e4f54d8b", duration_ms: 1872, test?: false
- warnings: ["pinyin_reading_used"]
- scores: %{initial: 92.2, final: 98.7, tone: 95.8, overall: 96.2, fluency: nil, pronunciation: 96.2, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 一 | yi1 | 1 | 1 | 96.2 | no_correction | 141–312 |
| 1 | 起 | qi3 | 3 | 3 | 95.5 | no_correction | 312–633 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 一 | 1→4 | 1 | accepted_variant | yi_before_non_t4 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 4. |
| 1 | 起 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["一 sandhi: yī qǐ → yì qǐ"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_zhangda_no_pinyin — word / isolated_word

- text: `长大` (pinyin: `zhǎngdà`)
- tags: ["correct_audio", "pinyin_effect", "polyphone_chang"]
- audio: `/tmp/practice_validation/words/word_zhangda.mp3` (audio/mpeg)
- ok: true, latency_ms: 2114, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_921ad82cf90e47929be47632fc63e129", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 98.9, final: 97.2, tone: 99.0, overall: 97.7, fluency: nil, pronunciation: 97.7, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 长 | zhang3 | 3 | 3 | 100.0 | no_correction | 161–402 |
| 1 | 大 | da4 | 4 | 4 | 97.9 | no_correction | 402–573 |
- policy outcomes: `exact, exact`; counts: %{exact: 2, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 长 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
| 1 | 大 | 4→4 | 4 | exact |  | Correct | Correct tone 4. |

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_nihao_webm — word / isolated_word

- text: `你好` (pinyin: `nǐ hǎo`)
- tags: ["correct_audio", "format_webm"]
- audio: `/tmp/practice_validation/words/word_nihao.webm` (audio/webm)
- ok: true, latency_ms: 2555, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_9929f53c6eda4bb8a37657a9d856f2d0", duration_ms: 1872, test?: false
- warnings: []
- scores: %{initial: 97.2, final: 99.7, tone: 98.9, overall: 98.3, fluency: nil, pronunciation: 98.3, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 你 | ni3 | 3 | 3 | 98.8 | no_correction | 141–291 |
| 1 | 好 | hao3 | 3 | 3 | 99.1 | no_correction | 291–714 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 你 | 3→2 | 3 | accepted_variant | t3_t3 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 好 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["Third-tone sandhi: nǐ hǎo → ní hǎo"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### word_nihao_m4a — word / isolated_word

- text: `你好` (pinyin: `nǐ hǎo`)
- tags: ["correct_audio", "format_m4a"]
- audio: `/tmp/practice_validation/words/word_nihao.m4a` (audio/m4a)
- ok: true, latency_ms: 2027, credits: 1
- assessable: true, reason: nil, model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88+scoremap-5", engine_route: "primary"
- request_id: "req_04208594bd214d2ba1bbc20e1e6f684c", duration_ms: 1877, test?: false
- warnings: []
- scores: %{initial: 97.5, final: 99.6, tone: 99.2, overall: 98.3, fluency: nil, pronunciation: 98.3, integrity: 100.0}
- result syllables:

| idx | hanzi | pinyin | expected | heard | score | decision | span_ms |
|---|---|---|---|---|---|---|---|
| 0 | 你 | ni3 | 3 | 3 | 98.5 | no_correction | 141–292 |
| 1 | 好 | hao3 | 3 | 3 | 100.0 | no_correction | 292–695 |
- policy outcomes: `accepted_variant, exact`; counts: %{exact: 1, unassessable: 0, unclear: 0, wrong: 0, accepted_variant: 1}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 你 | 3→2 | 3 | accepted_variant | t3_t3 | Accepted | Accepted, with a soft style note: Citation tone used — the sandhi target here is tone 2. |
| 1 | 好 | 3→3 | 3 | exact |  | Correct | Correct tone 3. |
        - policy notes: ["Third-tone sandhi: nǐ hǎo → ní hǎo"]

        - alignment: %{count_aligned?: true, expected_hanzi: 2, result_syllables: 2, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### content_different_probe — sentence / connected_speech

- text: `老人知道我家里钱不多，所以从来没有收过我的钱。` (pinyin: `Lǎorén zhīdào wǒ jiālǐ qián bùduō, suǒyǐ cónglái méiyǒu shōuguò wǒ de qián.`)
- tags: ["different_content_probe"]
- audio: `priv/static/uploads/seed/audio/hsk1-7/chapter-2/sentence-3.mp3` (audio/mpeg)
- ok: true, latency_ms: 1297, credits: 0
- assessable: false, reason: "different_content", model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88", engine_route: "primary"
- request_id: "req_bd4ddf67ecf748b7b6795b184d9c496f", duration_ms: 2376, test?: false
- warnings: []
- scores: %{initial: nil, final: nil, tone: nil, overall: nil, fluency: nil, pronunciation: nil, integrity: nil}
        - result syllables: none
- policy outcomes: `unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable, unassessable`; counts: %{exact: 0, unassessable: 21, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 老 | 3→3 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 1 | 人 | 2→2 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 2 | 知 | 1→1 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 3 | 道 | 4→4 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 4 | 我 | 3→3 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 5 | 家 | 1→1 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 6 | 里 | 3→3 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 7 | 钱 | 2→2 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 8 | 不 | 4→4 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 9 | 多 | 1→1 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 10 | 所 | 3→2 | nil | unassessable | t3_t3 | Not assessable | That sounded like different text — listen once more and try again. |
| 11 | 以 | 3→3 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 12 | 从 | 2→2 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 13 | 来 | 2→2 | nil | unassessable | t2_raising | Not assessable | That sounded like different text — listen once more and try again. |
| 14 | 没 | 2→2 | nil | unassessable | t2_raising | Not assessable | That sounded like different text — listen once more and try again. |
| 15 | 有 | 3→3 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 16 | 收 | 1→1 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 17 | 过 | 4→4 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 18 | 我 | 3→3 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 19 | 的 | 5→5 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |
| 20 | 钱 | 2→2 | nil | unassessable |  | Not assessable | That sounded like different text — listen once more and try again. |

        - alignment: %{count_aligned?: false, expected_hanzi: 21, result_syllables: 0, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: false, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}


### short_clip — word / isolated_word

- text: `你好` (pinyin: `nǐ hǎo`)
- tags: ["expected_error", "invalid_audio_short"]
- audio: `/tmp/practice_validation/clips/short.wav` (audio/wav)
- ok: false, latency_ms: 622, credits: 0
- error: %{code: "invalid_audio", reason: ":invalid_audio", status: 422}
        - result syllables: none


### silent_clip — word / isolated_word

- text: `你好` (pinyin: `nǐ hǎo`)
- tags: ["expected_unassessable", "silent"]
- audio: `/tmp/practice_validation/clips/silent.wav` (audio/wav)
- ok: true, latency_ms: 1175, credits: 0
- assessable: false, reason: "no_audio", model_version: "mandarin-human-v2-85741cdf3967-fbf73d85ee88", engine_route: "primary"
- request_id: "req_6dfae14c98fd4e31be64d60288335b24", duration_ms: 1000, test?: false
- warnings: []
- scores: %{initial: nil, final: nil, tone: nil, overall: nil, fluency: nil, pronunciation: nil, integrity: nil}
        - result syllables: none
- policy outcomes: `unassessable, unassessable`; counts: %{exact: 0, unassessable: 2, unclear: 0, wrong: 0, accepted_variant: 0}

| idx | hanzi | cite→surface | heard | outcome | rule | label | copy |
|---|---|---|---|---|---|---|---|
| 0 | 你 | 3→2 | nil | unassessable | t3_t3 | Not assessable | We didn't hear anything — check your mic and try again. |
| 1 | 好 | 3→3 | nil | unassessable |  | Not assessable | We didn't hear anything — check your mic and try again. |

        - alignment: %{count_aligned?: false, expected_hanzi: 2, result_syllables: 0, token_alignment: %{ok?: nil, token_mapped: nil}}
        - flags: %{correct_audio_false_alarm?: false, expected_error?: false, expected_unassessable?: true, wrong_tone_control_flagged?: false, wrong_tone_control_marked_wrong?: false}
