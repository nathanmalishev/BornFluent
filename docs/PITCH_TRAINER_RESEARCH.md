# Pitch Trainer Feasibility Research

**Question:** Can we build a "good" Mandarin pitch trainer — learners speak words/sentences, we grade pronunciation *and* tones, with natural-speech rules (tone sandhi, e.g. two 3rd tones in a row) handled correctly — using only existing third-party tools/APIs, with no training or customisation of our own?

**Date:** 2026-12-18 · **Context:** this app (Elixir/Phoenix, HSK vocabulary + stories, Azure TTS already integrated, `instructions.md` already flags Azure Pronunciation Assessment `zh-CN` as worth evaluating).

**Method:** direct fetches of official vendor docs/pricing/pages, public API docs, app-store metadata, GitHub/issue evidence, and peer-reviewed literature. Every specific claim below is either:
- **[V]** verified from a fetched primary source (linked),
- **[X]** vendor-published/self-reported (not independently verified), or
- **[C]** community/unofficial evidence (useful signal, not authoritative),
- **[I]** our inference/engineering estimate.

Search engines were largely blocked; discovery came from official URLs, GitHub/PyPI/OpenAlex APIs, and direct fetches.

---

## 1. Executive summary

**Short answer: yes, a good — genuinely useful, not exam-grade — pitch trainer is realistic with existing tools, but "purely plug in an API and show a number" will not be good enough.** Three things are true at once:

1. **Mainstream Western speech APIs cannot grade Mandarin tones at all.** Google Cloud STT, AWS Transcribe, AssemblyAI, Deepgram, Speechmatics, Rev AI, OpenAI Whisper/Realtime, and the browser Web Speech API return transcript + word confidence/timings only; none exposes phonemes, pinyin, tones or F0. Word confidence is *not* a tone signal (ASR language models happily recover the intended word even when the tone is wrong). Speechace/ELSA are English-only. **[V]**

2. **A small set of Mandarin-specialist APIs already returns per-syllable tone scores and expected-vs-heard tones**, and two are cheap and easy to test this month:
   - **SpeechSuper** (Suzhou): per-character `scores.tone` separate from pronunciation, `tone_sound_like` (the tone heard), `tone_confidence[5]`, a documented **`tone_sandhi`** field ("actual pronounced tone after applying tone sandhi rules"), and reference-pinyin overrides (`refPinyin`, inline `{pinyin}`, `customized_lexicon`). Sentence **$0.006/request**, word $0.004, **$20/mo minimum**, **14-day free trial** via a sales form, English docs, USD pricing, no Chinese real-name documented. **[V]**
   - **TonePerfect API** (`toneperfect.app`): per-syllable **initial / final / tone** separately, **expected vs heard tone** with `decision` (`review`/`uncertain`/`no_correction`), and documented **sandhi accept-sets**. REST multipart, **$10/mo** Starter (2,500 credits, 1 credit per started 15 s), **50 free credits**, no card. Vendor is new; benchmarks are self-published. **[V]/[X]**
   - **Lingolix** (Berlin): per-syllable `prosody {kind:"tone", expected, heard, is_error}`, pinyin, sandhi in 你好 not counted as an error; hosted in Germany or self-host; **free 15 min/month**, from €5/mo. Tones explicitly **experimental**. **[V]**
   - China exam-grade options (**iFlytek ISE**, **Chivox**, **Tencent SOE**) have excellent tone scoring (iFlytek `tone_score` + per-phone `perr_msg` tone-error flag; Chivox `tonescore` + 5-way tone confidence + erhua + adult/child resources) but bring procurement friction, WebSocket-only APIs, and China data residency. **[V]**
   - **Azure Pronunciation Assessment** — already in our stack — supports `zh-CN`, but for Mandarin it returns **one "phoneme" per character** (e.g. `"ni 3"`, `"hao 3"`) with a single combined `AccuracyScore` and timings, **no separate tone score and no heard tone**; the tone digit is the reference dictionary tone *before* sandhi. Evaluation is done against our phrase examples only. **[V]/[C]**

3. **Tone sandhi is not something an API can fully own for us — but it is a text-processing problem, not an ML problem.** A correct grader must derive **surface tones** and compare against an **accept-set** (e.g. 你好 → accept `ní hǎo`; 不是 → accept `bú shì`; 3-3-3 chains accept both 2-2-3 and 3-2-3). Naive citation-tone grading flags correct speech as wrong precisely on high-frequency material (你好, 不是, 一起, 一个, all-3rd-tone phrases). We can own this with a small deterministic rules module + content overrides (~1–2 weeks), or lean on a vendor that documents sandhi handling and still supply our own accept-sets for the hard cases. Off-the-shelf pypinyin is a starting point but verified-buggy without pre-segmentation. **[V]/[I]**

**Bottom line recommendation:** **Yes — pursue it, but as a 2-week validation spike followed by a build on a Mandarin-specialist API + our own sandhi/accept-set layer + a strong pitch-visualisation UI.** Realistic quality target: per-syllable tone feedback with ~80–90% agreement on clear cases, abstaining ("unclear, try again") on ambiguous ones; **never** a hard gate on progression, and never a single opaque sentence percentage. Budget roughly **6–8 weeks to a good MVP**, most of it UX, content integration and calibration rather than ML.

**What we would have to own (non-negotiable, non-ML):**
- Expected surface-tone/accept-set computation per content item (sandhi, 一/不, neutral, optional variants, 3+ chains).
- Grading policy (surface tones for sentences; citation only for isolated drills; tolerate variants; T3 is the least reliable dimension).
- UI/UX: model audio → one-take record → overlay pitch curve → expected vs heard per syllable → one actionable tip → retry; weak-spot review queue.
- Calibration against real native + learner recordings, not TTS.

**What would make us walk away:** if the spike shows all affordable vendors produce frequent false positives on native/correct audio (the #1 complaint in this category), or data-residency rules forbid the only good options, or unit economics at our expected attempt volume don't work (see §9).

---

## 2. What we are actually grading (and the constraint)

Product shape: a learner sees/hears a word or sentence (from HSK vocab or stories), records themselves, and receives feedback on:
- **Segmental pronunciation** (initials/finals/whole-syllable accuracy),
- **Tone correctness**, per syllable, and
- **Fluency/rhythm** (secondary).

Hard requirements from the brief:
1. **No model training, no in-house ML customisation** — use pre-built APIs/tools.
2. **Handle real speech rules**: two 3rd tones in a row → 2nd + 3rd; 一/不 sandhi; half-third; 3+ third-tone chains; neutral tone; (erhua, regional variation later).
3. Must work for **words and sentences**, not just isolated syllables.

What "correct tone" can mean (five distinct things — pick deliberately): **[V]** citation-tone accuracy; **surface-tone accuracy (recommended primary)**; contour-shape similarity; relative pitch/register; native-listener identification. They disagree — e.g. a learner who says 你好 as `ní hǎo` is *correct* by surface accuracy and *wrong* by citation accuracy.

Relevant app context: `instructions.md` already commits to `jieba` segmentation and a pinyin layer behind a module, and plans tone colours. Both are exactly what a sandhi/accept-set engine needs. Azure TTS already generates reference audio with word timings — usable as the model voice, though competitor research suggests **native recordings are preferable for tone models** where affordable. **[C]**

---

## 3. The options at a glance

| Option | Separate tone score? | Heard tone / expected-vs-heard? | Sandhi handled? | Access & price (as published, Dec 2026) | Verdict |
|---|---|---|---|---|---|
| **SpeechSuper** | ✅ sentence + per-character `tone`; pronunciation excludes tone; `tone_weight` (default 0.2) | ✅ `tone_sound_like`, `tone_confidence[5]` (promax/word endpoints) | ✅ documented `tone_sandhi` field; `refPinyin`/inline pinyin overrides | $0.004 word / **$0.006 sentence**/request; $20/mo min; 14-day trial via sales form | **Best tone depth + lowest friction** |
| **TonePerfect API** | ✅ per-syllable initial/final/tone | ✅ `expected`, `heard`, `decision`, `alternatives` | ✅ documented accept-sets {3,2} for 3+3, {4,2} for 不+4 | **$10/mo** (2,500 credits), 50 free credits; REST multipart | **Cheapest to trial; new vendor, self-published benchmarks** |
| **Lingolix** | ✅ (tone hint, experimental) | ✅ `expected`/`heard`/`is_error` per syllable | ✅ 你好 accepted | Free 15 min/mo; from €5/mo; DE-hosted or self-host | **Best EU/privacy story** |
| **iFlytek ISE** | ✅ `tone_score` + per-phone `perr_msg` (tone error) | ✅ error flag, `mono_tone` | ❌ you send surface pinyin yourself | Global: 100k calls free/3 mo, then $150/100k; CN much cheaper; WebSocket only; real-name ToS | Cheapest at volume; China procurement |
| **Chivox** | ✅ `tonescore` + 5-way confidence | ✅ confidence vector | ❌ docs; has erhua param; adult/child resources | No public price; sales-gated | Best Mandarin-native features; hardest to buy |
| **Tencent SOE** | ⚠️ detection only (`RefTone` vs `HypothesisTone`) | ✅ detection | ❌ docs | ¥0.005/call; mainland real-name | Not worth it unless already on Tencent |
| **Azure PA (`zh-CN`)** | ❌ combined syllable `AccuracyScore` only | ❌ reference digit only, **no heard tone** | ❌ not handled by API (labels are pre-sandhi dictionary tones) | **Billed as STT: $1/audio-hour**, 5 hr free/mo; prosody add-on en-US only | **Already ours, but insufficient for tone feedback alone** |
| **Google / AWS / AssemblyAI / Deepgram / Speechmatics / Rev / OpenAI / Web Speech** | ❌ | ❌ | n/a | $0.003–$0.016/min | **Cannot grade Mandarin tones** |
| **Speechace / ELSA / SoapBox / Amira / Moby.Read** | English-only | — | — | — | Not applicable |
| **Open-source (no training)** | contour heuristic only | nearest-tone detection | ✅ rules we write | ~free (compute + ops) | Useful for visualisation/second opinion; not exam-grade |

---

## 4. What each path actually gives us

### 4.1 Azure Pronunciation Assessment (`zh-CN`) — the incumbent, honestly assessed

What Azure offers **[V]**:
- `zh-CN`, `zh-TW`, `zh-HK` are among 33 pronunciation-assessment locales; all STT regions.
- Assessment modes: scripted (reference text supplied) and unscripted; continuous streaming unlimited via SDK; short-audio files over 30 s require continuous mode; **Go SDK unsupported**.
- Scores: Accuracy (phoneme-match), Fluency, Completeness, PronScore; prosody (`ProsodyScore`, monotone detection) **is en-US only**. Syllable groups are en-US only. Spoken-phoneme (NBest) is en-US only.
- For `zh-CN`, the only working `PhonemeAlphabet` is **SAPI**. `IPA` returns empty `Phonemes`.
- **Pricing:** "usage of pronunciation assessment costs the same as speech to text for Standard or commitment tier pricing" → $1.00/audio-hour, 5 audio hours free/month (prosody add-on $0.30/hr, irrelevant for zh-CN). So a 3-second attempt is ~$0.0008.

What `zh-CN` actually returns (verified from a live REST response recorded by another team in a public GitHub issue, 2026-11-30) **[C]**:
```json
"Words": [{
  "Word": "你好",
  "AccuracyScore": 95.0,
  "ErrorType": "None",
  "Syllables": [{ "Syllable": "", "Grapheme": "你好", "AccuracyScore": 91.0 }],
  "Phonemes": [
    { "Phoneme": "ni 3",  "Offset": 500000,  "Duration": 2500000, "AccuracyScore": 90.0 },
    { "Phoneme": "hao 3", "Offset": 3100000, "Duration": 4700000, "AccuracyScore": 92.0 }
  ]
}]
```
Notes:
- **One "phoneme" per character**, and it is a full syllable with its tone digit (`ni 3`, `hao 3`; `5` = neutral). A word like 你好 is two phonemes; a two-character word may be one word node.
- The tone digit is the **reference dictionary tone** — not the tone heard. In 你好 the labels are `ni 3`, `hao 3` (citation tones, *before* sandhi). There is **no field for the heard tone and no separate tone score**. A wrong tone only reduces the combined `AccuracyScore`. **[C]**
- `Syllables[]` for Chinese is a single blank-labelled entry per word (grouping is en-US only), so per-character detail comes from `Phonemes[]`.
- There is no `Pinyin` field.

How well does Azure discriminate wrong tones? A community benchmark of 316 live `zh-CN` replies on TTS audio (not peer-reviewed; TTS not learners) found **[C]**:

| Azure result | Right-tone single syllables | Wrong-tone single syllables |
|---|---|---|
| Median syllable score | 82 | 61 |
| Marked word `Mispronunciation` | 1.6% | 28.6% |
| Score < 40 | 0% | 10.9% |
| Score < 60 | 0% | 48% |
| Score < 70 | 11% | 69% |

In phrases, right-reference median score was 100 and Azure alone missed most wrong-tone syllables. Their conclusion matches ours: **"A high Azure score is not evidence of a right tone" and "Azure does not report a tone it heard."**

Azure verdict: **keep it for segmental accuracy, fluency, omission/completeness and word timings** — it is cheap and already integrated — but it **cannot deliver per-tone feedback or expected-vs-heard diagnosis**, and it does not address sandhi. It is not sufficient on its own for a pitch trainer. (Prosody assessment we can't use for Chinese: en-US only.)

### 4.2 SpeechSuper — the best documented tone fit

**[V]** (docs.speechsuper.com, speechsuper.com/pricing.html)
- **Mandarin endpoints**: word (`word.eval.cn`), sentence (`sent.eval.cn`), paragraph, plus `promax` diagnostic variants, semi-scripted and unscripted Mandarin. Non-native leniency via `accent_dialect: non_native`; `slack`, `scale`, `precision`, `tone_weight` knobs. No documented child model, no erhua.
- **Tone is first-class:** sentence `result.tone` (0–100) separate from `result.pronunciation` (tone excluded), `rhythm`, `overall`; per-character `scores.tone`, `scores.pronunciation`, `words[].tone` (`"tone3"`), `rawpinyin` (`"cao3"`), `symbolpinyin` (`"cǎo"`), per-phoneme `tone_index`.
- **Diagnosis (`promax`)**: `tone_sound_like` = "the tone actually recognized from the user's pronunciation of this character. May differ from `tone` if the tone was mispronounced"; `tone_confidence[5]` on character endpoints; pronunciation visualisation data (`scores.svg`).
- **Sandhi**: `tone_sandhi` — "the syllable's actual pronounced tone after applying tone sandhi rules (e.g. third-tone sandhi); may differ from `tone`" (documented on promax/character endpoints; not in the plain sentence sample). **Which rules it covers is not enumerated** — verify empirically (3+3, 3-3-3, 一, 不, neutral).
- **We can override expected tones**: `refPinyin: "ni2 hao3"` or diacritics, inline `{kuai4}` in `refText`, and `customized_lexicon` for polyphones. This means **our sandhi engine can feed the exact expected surface tones** — we are not at the vendor's mercy.
- **Protocol/price**: plain HTTP multipart REST and WebSocket (streaming/intermediate results via `realtime_feedback:1`); wav/mp3/opus/ogg/amr, 16 kHz mono recommended; **$0.004/word, $0.006/sentence, $0.008/paragraph per request**, $20/mo minimum; prepay tiers $500+ reduce to $0.0051/sentence; **14-day free trial**, sales form + business email (~1 business day); no Chinese real-name documented; Suzhou-based (data residency).
- **Also**: offline iOS/Android SDK at ~$1/device/year (not needed for us).

Verdict: **strongest documented fit for a tone-first trainer, easiest of the Chinese vendors to buy, priced per attempt.**

### 4.3 TonePerfect API — cheapest to trial, most explicit "expected vs heard"

**[V]/[X]** (api.toneperfect.app)
- Per-syllable `phones[]` with `dimension` (initial/final/**tone**), `expected`, `heard`, `score`, `decision` (`review`/`uncertain`/`no_correction`), `alternatives` probabilities; sentence/word/syllable scores; word `start_ms`/`end_ms`; fluency. Mandarin example shows `expected: 4, heard: 3, score: 60, reason: heard_as_other`.
- Thresholds documented: **<65 show expected/heard for review; 65–79 gentle hint; ≥80 no correction** — a sensible calibrated UX we can copy.
- **Sandhi**: vendor blog reports the most concrete sandhi measurement found: scoring 3+3 contexts against the canonical tone gave **tone-error AUC 0.50 (chance)** on their expert-labelled set; relabelling training data to 2-3 failed because learners apply sandhi only ~10% of the time; the fix is **score-time accept-sets** — accept `{3,2}` for 3+3, `{4,2}` for 不+4 — and report the heard tone without marking correct sandhi an error. 一 is not solved by accept-sets because its sandhi is lexically conditioned. **[X]** (not independently verified).
- **API**: `POST /v1/assess` multipart, 120 s / 8 MB max, SDKs for Python/Node/Dart/Flutter/Ruby/PHP/Go. **$10/mo Starter = 2,500 credits** (1 credit per started 15 s), Builder $50/15k, Scale $150/50k; **50 free credits, no card**; 10 languages.
- **Caveat:** new vendor (app released Jan 2026), benchmarks self-published, app FAQ says it may use "an external speech-scoring provider"; vendor reports the app stores may mark native speakers wrong — test before trusting. **[X]/[C]**

Verdict: **excellent trial candidate ($0, 50 clips); field shape is exactly what a good UI needs; maturity/independence unproven.**

### 4.4 Lingolix — the EU-hosted option

**[V]** (lingolix.com)
- Mandarin (with tones) among 22 languages; tones labelled **experimental**; per character (=word) pinyin plus per-syllable `prosody {kind:"tone", expected:"3", heard:"2", is_error:true}`; overall/accuracy/fluency/completeness; silence/noise flags; timestamps.
- Blog: sandhi in 你好 is not counted as a mistake; advises treating tones "as a helpful hint rather than a final verdict"; new model cut English false alarms 3.7%→1.5% (their benchmark). **[X]**
- **Hosting**: cloud in Germany (Hetzner) or **self-host/on-premise**; Python & TS SDKs. **Pricing:** free 15 min/mo (non-commercial), Starter **€5/180 min**, Learner €19/720 min, Pro €89/3,600 min, Scale €299/13,200 min; overage €0.02–0.05/min.

Verdict: **best privacy/residency story if self-host or EU matters; tone model is the least mature of the three.**

### 4.5 The China exam-grade vendors (iFlytek, Chivox, Tencent)

- **iFlytek ISE** **[V]**: `tone_score` (调型分) at sentence/word level, per-phone `mono_tone` and `perr_msg` (**2 = tone error, 3 = vowel+tone error**) and `perr_level_msg` confidence, optional F0 pitch. Adult/child via `group`. **No sandhi** — reference pinyin is literal, so send surface tones (`ni2|hao3`). WebSocket-only (`wss://ise-api.xfyun.cn/v2/open-ise`), ≤5 min. CN: 500 calls/day free, ¥840/200k (→ ¥10.5/万 at 100M). Global site: English UI/USD, **100k calls free for 3 months**, then **$150/100k**, $1,300/1M; real-name required by ToS (accepted docs for a non-Chinese entity **unverified**); machine-translated docs.
- **Chivox 驰声** **[V]**: `tonescore` + `tone` + `confidence[5]` (neutral/T1–T4) + toneless `phn`, **erhua param**, adult (`A7`) / child (`A2`) resources, per-char `见(xian4)` override, offline SDKs, HTTP 4-step + WebSocket. **No sandhi docs; no public pricing; sales-only** (appKey + private serverAddress).
- **Tencent SOE** **[V]**: `Words[].Tone{RefTone, HypothesisTone}` (detection, not a graded tone score), sentence `PronAccuracy`; ¥0.005/call; mainland real-name; no sandhi/erhua/neutral docs.
- **Alibaba Cloud / Baidu** exposed no public Mandarin pronunciation-assessment product in this pass. **[V-abs]**

Verdict: iFlytek is credible if cost at volume dominates and procurement can be solved; Chivox is the Mandarin specialist to get a quote from if erhua/child/offline become requirements. Both mean **learner audio leaving to China-hosted endpoints** — a legal/privacy review item.

### 4.6 Global STT and Western edtech: not viable for tones

**[V]** No tone scores/flags/pinyin/phonemes/F0 in Google, AWS, AssemblyAI, Deepgram, Speechmatics, Rev AI, OpenAI (Whisper/gpt-transcribe/Realtime), or Web Speech API. Word confidence is a recognition probability compounded with an LM probability; a wrong tone on the right word usually keeps confidence high, and an accent on correct tones lowers it. Speechace/ELSA/SoapBox/Amira/Moby.Read do not support Mandarin. Forced-alignment APIs give timings only. "Ask an LLM to grade the tone from audio" is unbenchmarked and non-deterministic — not a production grading path. **[I]**

### 4.7 The "no training" open-source route (fallback / visualisation layer)

**[V]** A useful tone-feedback pipeline is buildable with zero model training, but should be framed as **contour feedback**, not an exam gate:
- **Text side:** pypinyin 0.55 (MIT) `contrib.tone_sandhi`, or pinyin-pro (MIT). Both are text pre-processors, not scorers, and they have verified defects: pypinyin left-to-right converts *all but the last* of a T3 run; without pre-segmentation `很好`→`hen3 hao3`, `老鼠`→`lao3 shu3`, `老保管`→`lao3 bao3 guan3`; even pre-segmented, `老保管` → `lao2 bao2 guan3` (wrong per its own docstring: should be 3-2-3); neutral tone is not derived (`看看` → `kan4 kan4`). → **Always feed it the app's word segmentation and treat 3+ T3 as a heuristic.**
- **Alignment:** Azure TTS word timings are word-level only (no sub-word type); MFA Mandarin model (CC BY 4.0, conda/Kaldi heavy), WhisperX + wav2vec2 zh aligner (Apache-2.0), or simple energy/VAD split for 1–2 syllable words.
- **Pitch:** librosa.pyin (ISC), pyworld (MIT), torchcrepe (MIT), Parselmouth/Praat (**GPLv3** — legal review needed if distributed in an image). Speaker-normalise to semitones relative to median (or Chao T-value); never compare raw Hz. T3 in connected speech is half-third/creaky; T2 before another full tone can become T1-like; T4 can lower.
- **Effort:** ~1–2 weeks for a single-word v1 (F0 + templates/reference contour + simple segmentation); ~3–5 weeks for robust sentences (alignment is the expensive part). A Python microservice called from Phoenix via `Req`, or browser Pyodide for F0.
- **Realistic accuracy:** isolated-syllable tone classification is nearly solved with trained models (95–99%); **L2 continuous-speech tone-error detection is the hard, relevant task**. Human-expert agreement on tone quality is r≈0.68 (human ceiling on overall pronunciation r≈0.78); a strong expert-labelled decision-tree classifier reached 85–94% per tone (T3 worst ≈85%); commercial-API tonal diagnosis on L2 reading was ≈80%; a 2025 Siamese model agreed with experts at RMSE 1.5 on a 5-point scale. Reported false-flag rates ~5–7% even in adapted research systems.
- **Community benchmark of a local zero-training F0 scorer** (TTS clips only, 4 voices, thresholds held out by voice) **[C]**: caught **57.8%** of intentionally wrong single-syllable tones with **1.6%** false alarms; **46.5%** of wrong phrase tones with **1.2%** false alarms; the merged local+Azure result caught 55.7% of wrong-tone singles. T3↔T2 and T3↔T4 are the near-uncatchable pairs by design.
- **Existing end-to-end zero-training packages:** none mature; demos exist (ToneViz, tone-coach-demo/Pyodide); trained research models exist but violate "no training". Open-source `Pronunciada` (Apache-2.0, Mandarin tone/aspiration/per-char, 52 MB model, on-device) is worth a look as a self-hosted pre-trained model — it is *someone else's* training, so it fits the constraint in spirit. **[V]**

Verdict: **a great second signal and the only way to draw an honest pitch curve without vendor SVG; too weak alone for authoritative tone verdicts.**

### 4.8 What existing products do (market sanity check)

**[V]/[C]** A real, active category exists and got busier in 2025–26:
- **TonePerfect app** (4.65★, 83 US ratings): per-syllable initial/final/tone separately, sandhi FAQ ("say them the way they are actually spoken — ní hǎo"), tone-pair drills, HSK path.
- **Zhen** (on-device, free): per-syllable pitch vs target, all sandhi rules (3+3, half-third, 不 before 4th, 一), "你好 correctly as ní hǎo is marked correct", separate fluency score, mistake-driven review queue.
- **Chinese Tone Trainer Pro** ($5.99, on-device): live pitch chart, supported sandhi, adjustable syllable boundaries, candid disclaimer "scores are experimental and assess pitch shape".
- **Chinese Tone Checker / Talova / Tim Budong / NativeTrainer / CPAIT / Ka / Cantone**: contour overlays, per-syllable tips, tone-pair drills.
- **Mainstream course apps are shallow**: Duolingo's own blog says its Chinese speaking grading is forgiving phonetic matching; HelloChinese has ASR + a *perception* "Tone Master" course; Pimsleur/Rosetta/Mango/Memrise/Glossika are generic/record-and-compare; Laoshi shows separate sound/tone score per character; SuperChinese has a tone score but reviews complain it gives no "why" and marks natives wrong.
- **Failure modes are well documented:** the 2019 Show HN Mandarin Tone Trainer was widely criticised for misclassifying native speakers and marking almost everything T3; Hacking Chinese's tests found phone ASR ~80% on single syllables (dipping T3s bad) and *too lenient* on sentences; a 2026 indie 9M-parameter model (trained, not our path) reports 98.29% tone accuracy but its author admits native speakers "had to over-enunciate to get marked correct" and children do poorly.
- **UX patterns users reward:** model audio + own recording replay; pitch curve overlaid on target; per-syllable tone separated from initial/final; **expected vs heard**; one concrete tip ("rise too shallow", "turning point too late"); tone-pair/minimal-pair drills; weak-spot review queue; "unclear — try again" instead of a false red mark.

Market implication: **our differentiator would not be raw scoring (several apps do it) but explanation + sandhi correctness + integration with the HSK vocab/story content we already have.** None of the HSK reader-style competitors does per-syllable tone scoring well. **[I]**

---

## 5. The tone sandhi problem — what a grader must actually implement

This is the part the brief rightly flagged. The good news: it is **deterministic text logic**, not model training.

### 5.1 Rules that matter **[V]** (Wikipedia *Standard Chinese phonology*, *Tone sandhi*; peer-reviewed sources cited in §12)

| Rule | Surface realisation | Grading consequence |
|---|---|---|
| **T3 + T3 → T2 + T3** | 你好 `nǐ hǎo` → **ní hǎo**; 老鼠 `lǎoshǔ` → láoshǔ | Accept a T2-like first syllable in any T3T3; **never** flag as wrong tone |
| **3+ T3 chains group by morpho-syntactic/prosodic feet, not a flat scan** | 保管好 → **báo guán hǎo** (2-2-3); 老保管 → **lǎo báo guǎn** (3-2-3); 纸老虎 → zhǐ láo hǔ; 领导者 → líng dǎo zhě; 6-syllable phrases split into feet (T3 T2 T3)(T3 T2 T3) | Cannot be solved by one string rule; needs word boundaries/phrase bracketing. **Accept both 2-2-3 and 3-2-3 where ambiguous**; natives themselves are only ~83% on trisyllables |
| **Half-third** | non-phrase-final T3 = low-falling [21], no final rise (你好 second syllable may rise) | Do **not** demand a full 214 dip on non-final T3 |
| **Sandhi-T2 ≠ full lexical T2** | acoustically distinguishable in large corpora; often perceptually identical | Grade sandhi T3 against a **relaxed T2** (lower/shorter rise); never require a full 35 rise |
| **T2 raising** (tonetic) | T2 between T1/T2 and another tone → high-falling, heard as T1: 留学生, 国民党 | A T2 in `1-2-X`/`2-2-X` may look like T1; don't require a rise |
| **T4 lowering** (tonetic) | T4 between T3/T4 and T1/T4 becomes lower/flatter: 计算机, 感兴趣 | Don't require a full 51 fall on every T4 |
| **不 bù** | T2 (`bú`) before T4: 不是 búshì; T4 elsewhere; may neutralise in A-not-A 是不是 | Accept bú before T4; accept neutral in A-not-A |
| **一 yī** | yí before T4 (一定, 一次, 一半); yì before T1/T2/T3 (一天, 一年, 一起); yī when final, end of number, ordinal, or before a digit (十一, 第一, 一一); may neutralise (看一看) | Accept sandhi in cardinal contexts; accept citation in ordinals/number-final. 七/八 usually keep T1 now |
| **Neutral tone** | pitch conditioned by preceding tone; short/weak: 妈妈, 你的, 兔子, 玻璃; ~15–20% of written syllables unstressed; some words "optionally neutral" (知道, 朋友) | Grade on duration/height relative to previous tone, not as a missing lexical tone; accept either realisation for optional-neutral words |
| **Erhua** | 儿 fuses into preceding rime (花儿 huār, 一点儿 yìdiǎnr); carries no tone and is not a separate syllable | Don't expect a separate syllable/tone for 儿; rare in Taiwan; don't make it mandatory |
| **Taiwanese Mandarin (Guóyǔ)** | T2 often dipping (323), T3 31(2), narrower range, rare erhua, less neutral tone | Offer a variety switch; never grade Guóyǔ against a Beijing template |
| **Variable/gradient** | optional neutral; careful speech may under-apply; sandhi blocked across some syntactic boundaries; T2/T3 are gradient | Build an **accept-set per syllable**, not one target |

### 5.2 Why citation-tone grading produces false errors **[V]/[I]**

Pinyin spelling does not mark sandhi. A naive grader comparing learner F0 to dictionary tones will mark all of these *correct* productions wrong:

| Learner says (correct) | Naive citation target | Naive verdict |
|---|---|---|
| ní hǎo (你好) | nǐ hǎo | "你: T2, expected T3 — wrong" |
| bú shì (不是) | bù shì | "不: T2, expected T4 — wrong" |
| yì tiān (一天) | yī tiān | "一: T4, expected T1 — wrong" |
| 纸老虎 as zhǐ láo hǔ | flat rule gives zhí láo hú | grouping marked wrong |
| T3 as low-falling 21 before another tone | T3 214 | "no dip — wrong" |
| T4 in 计算机 as mid-level 3 | T4 51 | "no fall — wrong" |
| T2 in 留学生 as high-fall ~T1 | T2 35 | "should rise — wrong" |
| Taiwanese T2 dipping | Beijing T2 35 | "wrong contour" |
| 知道 with full tone | neutral target | wrong in one direction |

Because the triggers are concentrated in **high-frequency, pedagogically central material** (你好, 不是, 一起, 一个, all-T3 idioms), false errors land exactly on the sentences we most want to teach — and penalise learners for correctly applying the rule they were taught. This is a representation bug no F0 quality can fix.

Evidence: a vendor building Mandarin scoring reports **tone-error AUC 0.50 (chance)** when 3+3 is scored against canonical tones, and that retraining with 2-3 labels failed because learners only apply sandhi ~10% of the time; their fix is score-time accept-sets (`{3,2}` for 3+3, `{4,2}` for 不+4). **[X]** One community scorer explicitly applies connected-speech rules before relabelling test tones, so `你 as ní before 好` is not counted wrong. **[C]** In the literature, studies either hand-adjust labels for sandhi or fold sandhi-T3 and citation-T3 into the same "T3" class (so they cannot tell whether sandhi was applied at all). **[V]** No study was found that compares a sandhi-aware vs citation-tone scorer head-to-head on L2 data — a real gap. **[V-abs]**

### 5.3 Recommended grading policy **[V]/[I]**

1. **Two task modes.**
   - *Isolated word / pinyin-reading drill* → citation-tone target; still accept inside-word T3+T3 sandhi (你好 as a word) and a low T3 variant.
   - *Word in phrase / sentence / dialogue* → **surface-tone target** from the sandhi engine.
2. **Never compare sentence F0 to citation tones.**
3. **Accept-set per syllable**, e.g.:
   - final T3 → {T3[214], T3[21]}; non-final T3 → {T3[21]};
   - sandhi'd T3 → {relaxed T2, T3-low};
   - 一/不 → {sandhi tone, citation tone (softer for slower/emphatic speech)};
   - 3-3-3 → {2-2-3, 3-2-3};
   - optional neutral → {neutral, full};
   - T2 in `1-2-X`/`2-2-X` → {T2 rise, T1-like high-fall};
   - T4 in `3-4-X`/`4-4-X` → {T4 full fall, mid-level};
   - Taiwan set separately.
4. **Sandhi is a soft sub-score, not a hard error.** "Sandhi applied: 3/3 ✓" or "Note: 你好 is pronounced ní hǎo". Under-application = style note; **over-application is the main learner error to coach** (learners over-apply 13–30% vs under-apply 3–8% in trisyllabic studies **[V]**).
5. **Show the surface form** non-punitively (`nǐ + hǎo → ní hǎo (third-tone sandhi)`), with an optional "spoken pinyin" display.
6. **Store citation tones in the lexicon; compute surface tones at grading time** (or authoring time) and log which rule fired.
7. **Abstain when uncertain** — "unclear — try again" instead of a false red mark (matches expert practice and the "good enough feedback" evidence below).
8. **Report per-syllable category matches** and a weighted sentence accuracy, not one opaque percentage; weight T2↔T3 / T1↔T4 errors highest and neutral-tone lapses lowest.
9. **Do not grade what we cannot reliably measure:** absolute pitch height, full T3 dip on non-finals, full T4 fall in derived contexts, the T2/T3 distinction in sandhi positions.

### 5.4 Worked example — 你好

| Stage | Value |
|---|---|
| Citation | nǐ hǎo (T3 T3) |
| Surface target | **ní hǎo (T2 T3)** |
| Accept-set | syllable 1: {relaxed T2 rise, T3 low}; syllable 2 (phrase-final): {T3 full 214, T3 low 21} |
| Learner A [ni˧˥ xau˨˩˦] | exact match — correct (sandhi applied) |
| Learner B [ni˨˩ xau˨˩˦] | accepted variant; soft note "in natural speech 你好 is usually ní hǎo", not an error |
| Learner C [ni˥ xau˨˩˦] | wrong/unclear — coach the T2 rise |
| Learner D [ni˧˥ xau˧˥] | syllable 2 wrong — final T3 must be low, not rising |

### 5.5 Implementation notes for our stack

- The app already plans `jieba` segmentation + a pinyin layer. **Feed pypinyin (or our own) the known word segmentation**, never raw sentences. Verified pypinyin pitfalls: `很好` → `hen3 hao3` unsegmented; `老保管` → `lao2 bao2 guan3` even segmented (should be 3-2-3); `看看` → `kan4 kan4` (no neutralisation); A-not-A neutral not implemented. Use it as a baseline + **curated overrides for content** and treat 3+ T3 groups as accept-sets, not single answers.
- Content pipeline: at authoring time, store per-sentence/per-word `{hanzi, citation_pinyin, surface_pinyin, accept_set, rule_fired}` alongside the existing audio/timings. That is a small schema addition, not model customisation.
- If vendor supports pinyin override (SpeechSuper `refPinyin`/inline, iFlytek pinyin input), we send **surface** tones so the vendor's grader agrees with our policy. If the vendor has its own accept-sets (TonePerfect, Lingolix, SpeechSuper `tone_sandhi`), verify it against our hard cases; our accept-set layer should still be the source of truth for feedback text.
- Keep the rule table data-driven (a list of contexts → accept-sets) so we can add 一/不/neutral/erhua/Taiwan variants without touching model code.

---

## 6. How good can "good" be? (accuracy and calibration)

### 6.1 The human ceiling is lower than people assume **[V]**
- Expert–expert correlation on tone quality: **r ≈ 0.68** (6 native experts, 59,399 syllables; pairwise 0.53–0.80); experts were told to mark only "serious" tonal errors.
- Machine–human correlation on overall Mandarin pronunciation: **0.69 → 0.76** with adaptation, approaching the human–expert ceiling of **0.78**.
- Experts disagree most about **T3** (SD ±2.10 on a 5-point scale) and least about T2 (±0.30).
- Best published expert-labelled good/bad tone classifier: **T1 94%, T2 90%, T3 85%, T4 91%** (decision tree on normalised F0; sandhi handled by manual transcription; neutral excluded).
- Advanced learners can produce real acoustic T2/T3 distinctions that natives cannot hear ("covert contrast") — a native-calibrated threshold is more tolerant than an acoustic classifier.
- Commercial API evaluation on L2 oral reading (Speech Prosody 2024): **tonal diagnosis accuracy ≈ 80%**; pause/fluency-boundary scores correlated ~0.6 with human raters. **[V]**
- Trained research systems can beat this (EER 5.83% with a BLSTM-GOP model; 98.29% tone accuracy for a 9M-param production model) but they require training and still get "native speakers over-enunciating to be marked correct" complaints. **[V]/[C]**

### 6.2 "Good enough" is a real finding **[V]**
In a Wizard-of-Oz CAPT study (English contrasts), training with **66%-accurate feedback produced gains not significantly different from 100%-accurate feedback**, while 33%-accurate was significantly worse. Combined with the "flag only serious errors" human practice, this argues for: **accurate on clear cases, abstain on uncertain ones, never fail on noise or acceptable variants.**

### 6.3 Realistic targets for our product **[I]**
- **Isolated words / tone pairs:** reliable category feedback on clear productions; can be fairly confident (T2/T3 still the weak spot).
- **Sentences:** focus on per-syllable *feedback* and visual contour comparison; expect ~80–90% agreement with native raters on clear cases; tolerate a slip per N syllables; don't gate progression.
- **Feedback accuracy is more important than catch rate:** false alarms on correct speech destroy trust ("a learner told a right tone was wrong stops believing the marks"). When in doubt, say "unclear — try again".
- Product metrics to track from day one: false-positive rate on native/correct audio (target low single digits), false-negative rate on deliberately wrong tones, retry/abandonment after a red mark, and improvement in repeated attempts.

### 6.4 What makes the feedback "good" beyond the score **[V]/[C]**
- Visual: learner pitch curve overlaid on a reference contour (self-overlay yields larger gains than static feedback; strongest for T2/T3); turning-point timing and local range more diagnostic than height.
- Parameter-aligned tips: "turning point too late", "rise too shallow", "not low enough at the valley", "T4 too flat".
- Decompose: tone separate from initials/finals; expected vs heard; name the character.
- Drills: minimal pairs (mǎ/má/mǎ/mà, 买/卖, 汤/糖/躺/烫), tone pairs, HVPT (multiple talkers/tokens), sandhi-focused sentences (3-3-3 in both bracketings, 一/不 contexts — beginners are weakest there: 一 ~31%, 不 ~33%, T3 sandhi ~54% accuracy in one study).
- Sequence: isolated syllables → disyllables → sandhi phrases → sentences (advanced learners still fail tone in connected speech despite passing isolated tones).
- Confidence-aware UI: "stay quiet when uncertain"; no red for unsure; show the model + replay button.

---

## 7. Recommended architecture

```
Browser (LiveView + JS hook)
  ├─ plays reference audio (existing Azure TTS clip or native recording)
  ├─ records via MediaRecorder → 16 kHz mono WAV/Opus (trim silence, cap e.g. 15 s)
  └─ renders result: per-syllable expected vs heard, model/learner pitch overlay, one tip
            │ POST /api/pitch/assess (Phoenix, Req)
            ▼
Phoenix context LanguageApp.Pitch (behaviour + adapters)
  ├─ Task/ToneSandhi: citation → surface + accept-sets (content precomputed, overrides)
  ├─ Provider adapter (primary + fallback):
  │     SpeechSuper  |  TonePerfect  |  Lingolix  |  Azure PA (segmental/fluency/timing)
  ├─ Normaliser: every vendor → one internal `Result` shape
  ├─ Grading policy: accept-set matching, weights, abstain rules, feedback text
  └─ Persistence: attempts (offsets, scores, heard/expected, provider, model_version)
            │ async (Oban) for slower/streaming providers or retries
            ▼
UI: weak-spot review queue, tone-pair drills, "spoken pinyin" toggle, HSK vocab/story integration
```

### 7.1 Provider strategy — build behind a behaviour, test several

Following the existing `Speech` adapter pattern (`LanguageApp.Content.Speech`), put pronunciation assessment behind `LanguageApp.Pitch` with a behaviour and one adapter per vendor. Normalise to a single internal shape:

```json
{
  "provider": "speechsuper",
  "text": "你好",
  "scores": {"overall": 86, "pronunciation": 96, "tone": 69, "fluency": 96},
  "syllables": [
    {"index": 0, "hanzi": "你", "citation": "ni3", "surface": "ni2",
     "accept_set": ["tone2_relaxed", "tone3_low"],
     "heard": "tone2", "tone_score": 87, "segmental_score": 96,
     "match": "exact", "start_ms": 120, "end_ms": 400},
    {"index": 1, "hanzi": "好", "citation": "hao3", "surface": "hao3",
     "accept_set": ["tone3_full", "tone3_low"],
     "heard": "tone3", "tone_score": 91, "segmental_score": 98,
     "match": "exact", "start_ms": 460, "end_ms": 820}
  ],
  "sandhi": {"rules_fired": ["t3_t3"], "sub_score": "1/1"},
  "abstain": false,
  "confidence": "high"
}
```

Keep Azure in the stack as a cheap **secondary** signal for segmental/fluency/omission and for reference word timings; its `zh-CN` result can populate `segmental_score` but never `heard`/`tone_score`.

### 7.2 Which provider to start with

- **Primary trial candidates:** **SpeechSuper** (deepest tone data + sandhi field + pinyin override + trial) and **TonePerfect API** ($0 to start, exactly the expected/heard/decision shape we want). **Lingolix** if EU data residency or self-hosting is a hard requirement.
- **Do not commit before the spike in §8.** Vendor docs and self-published benchmarks are not enough; all three have unverified weak spots (SpeechSuper rule coverage/latency; TonePerfect maturity/engine provenance; Lingolix "experimental" tones).
- **Fallback:** open-source F0 contour service (librosa/pyin or pyworld, no training) for visualisation + a second opinion, with Azure for segmental. Keep the F0 service even if a vendor wins, because an honest pitch curve over time is the best-loved UX feature and most vendors only return scores/SVG.

### 7.3 Frontend notes

- Recording: `MediaRecorder` → decode/resample to 16 kHz mono WAV/Opus; show level meter, cap duration (10–15 s for sentences), auto-trim silence; always allow replay; no recording without explicit press.
- Render: model audio button; learner recording playback; pitch curve (from our F0 service or vendor) over reference; per-syllable chips coloured by `match` (exact / accepted variant / wrong / unclear); expected-vs-heard text; one actionable tip; "try again".
- Never: a single red percentage for a whole sentence; red marks on "unclear"; red marks on correct sandhi; a score alone with no "why".
- Copy: "In natural speech 你好 is pronounced ní hǎo (3rd-tone sandhi)" — check mark, not X. "Unclear — try again" for noisy/ambiguous.

---

## 8. Two-week validation spike (concrete, decide after it)

**Goal:** pick a provider and confirm feasibility on our content, or learn we should not build this.

1. **Build a 50–80 clip evaluation set** (do this once, reuse forever):
   - 20+ native speakers (mixed genders/ages; at least some Taiwan Mandarin), saying HSK 1–3 words/sentences that include our hard cases: 你好, 不是, 一起, 一个, 很好, 我很好, 纸老虎, 保管好, 老保管, 妈妈, 知道, 一点儿, 四个声调 minimal pairs.
   - 15 learner recordings (known errors; from colleagues/community, or recorded by us deliberately wrong tones — label them).
   - 10 “wrong-tone” controls made by recording the same syllable with a different tone word (妈 vs 马 vs 骂), each assessed against the original text.
   - 10 TTS clips (Azure Xiaoxiao) as a clean baseline.
   - Label ground truth: native-speaker rater (ideally 2) marks "correct / wrong / unclear" per syllable and whether sandhi was applied; record device/noise conditions.
2. **Implement a thin harness** (one script; no UI): call **SpeechSuper** (trial), **TonePerfect API** (50 free credits), **Lingolix** (free 15 min), and **Azure PA** (baseline) on the same clips, with the same surface-tone reference input. Save raw JSON.
3. **Measure:**
   - False alarms on correct/native audio per provider (the existential metric; target low single digits),
   - Catch rate on wrong-tone controls,
   - Sandhi behaviour on 你好/不是/一起/一个/3-3-3 (does it accept surface tones? does it report heard tone?),
   - Per-syllable alignment + whether tone is separated from segments,
   - Latency (p50/p95), failures/retries, audio format quirks,
   - Cost per attempt at our expected volume.
4. **Decide:** primary provider + fallback; whether our own sandhi/accept-set layer is needed (almost certainly yes for 3+ chains and policy); whether the F0 visualisation service is in MVP.
5. **Kill criteria:** if no affordable provider gets false alarms acceptably low on native/correct audio, or sandhi cannot be handled without constant wrong marks, stop and reconsider scope (e.g. tone *perception* + visual contour coaching only, which is the low-risk fallback — many successful products, e.g. Ka, are perception-first).

Estimated effort: **3–5 engineering days** for the harness + labeling, ~1–2 weeks elapsed with trial key lead time.

---

## 9. Cost & effort

### 9.1 Unit economics (list prices, Dec 2026; illustrative volume of 1.5M attempts/month = 10k DAU × 5 attempts/day)

| Provider | Billed unit | Cost per short attempt | 1.5M attempts/month |
|---|---|---|---|
| Azure PA | $1.00/audio-hour | ~$0.0008 (3 s) | ~$1,250 |
| iFlytek global | $150/100k calls | $0.0015 | ~$2,250 (CN rate ≈ $0.0006 → ~$900) |
| Lingolix | €5/180 min (Starter) | ~€0.0019 (4 s) | ~€2,800 (~$3,000) (self-host changes this) |
| TonePerfect | $10 / 2,500 credits (Starter) | $0.004 | ~$6,000 (Scale $150/50k → $4,500) |
| SpeechSuper | $0.006/sentence, $0.004/word | $0.004–0.006 | ~$6,000–$9,000 (prepay tiers ~15% less) |

Tone grading is **4–20× the cost of Azure STT per attempt**. At consumer scale this is a real product decision: free tier caps, per-feature pricing, choosing a cheaper provider for drill words vs sentences, or caching/limiting attempts. A hybrid (Azure for segmental/fluency + a cheaper tone provider for word drills) may be worth modelling after the spike. All prices are list prices and several vendors run promos; verify at purchase. **[I] from [V] pricing**

### 9.2 Engineering effort (order of magnitude) **[I]**
- Sandhi/accept-set module + content overrides + tests: **2–4 days** (rules table; pypinyin verification; hard-case fixtures).
- Provider adapter + normaliser behind a behaviour: **2–3 days** per provider.
- Recording hook + upload + result UI (pitch overlay, per-syllable chips, tips): **1.5–2.5 weeks**.
- Content pipeline change (store surface forms/accept-sets) + integration into vocab/story views: **3–5 days**.
- Calibration set + evaluation harness + tuning thresholds: **3–5 days**.
- Total to a good MVP: **~6–8 weeks** for one experienced dev, no ML training. Add ~1–2 weeks if we build the F0 visualisation service ourselves.

---

## 10. Risks and open questions

| Risk | Why it matters | Mitigation / next step |
|---|---|---|
| **False positives on correct/native speech** (category's #1 complaint: SuperChinese reviews, 2019 Show HN, 2026 indie model) | Destroys trust; learners stop believing marks | Spike measures native false-alarm rate; accept-sets; abstain ("unclear"); never gate progression; calibrate on real audio |
| **Sandhi not fully handled by vendors** | Correct speech flagged on 你好/不是/3-3-3; TonePerfect reports citation-tone AUC 0.50 in 3+3 | Own the sandhi/accept-set layer; send surface pinyin where possible; verify rule coverage empirically |
| **Azure alone is insufficient** (no heard tone, no separate tone score; dictionary-tone labels) | We already have it; easy to mistake its `AccuracyScore` for tone grading | Use Azure for segmental/fluency/timing only; add specialist provider |
| **T3 is the least reliable dimension** (experts disagree most; T2/T3 near-uncatchable; half-third/creaky) | Most learner errors are T2/T3; harshest frustration risk | Explicit accept-sets for T3/half-third; softer feedback for T3; visual contour rather than pass/fail |
| **Vendor maturity / claims** (TonePerfect new & self-published; Lingolix tones experimental; SpeechSuper rule coverage unspecified; iFlytek docs machine-translated) | Scores may not generalise to real learners/accents | Head-to-head spike on our clips; keep provider behind behaviour; fallback options |
| **Procurement / keys** (SpeechSuper sales form ~1 business day; Chivox sales-only; iFlytek real-name) | Schedule risk | Start trial requests week 1; TonePerfect/Lingolix self-serve for day-one testing |
| **Data residency / privacy** (learner audio to China-hosted SpeechSuper/iFlytek/Chivox; TonePerfect location unclear; Lingolix DE/self-host; Azure global) | GDPR/UK GDPR, children's audio, privacy policy/terms we publish; our storage is private/R2 | Privacy review before launch; prefer Lingolix self-host or EU region if required; explicit consent; retention policy; don't log audio |
| **Unit economics at scale** ($0.004–0.006/attempt vs Azure $0.0008) | Consumer pricing/limits | Model post-spike; free-tier caps; per-feature pricing; cheaper provider for word drills; self-host F0 for visualisation |
| **Latency** (not published by any vendor) | UX: recording → score should feel instant (<1–2 s) | Measure p50/p95 in spike; streaming where offered; async Oban with optimistic UI if needed |
| **Variety mismatch** (Taiwan Mandarin T2 dipping/T3 31; erhua rare; less neutral) | False errors for Taiwanese speakers/learners | Variety setting; accept-sets per variety; don't require erhua |
| **Audio quality** (room echo, noise; Azure span drift; learner audio differs from TTS) | Benchmarks on TTS overstate accuracy | Evaluate on real mic/phone recordings including noisy/echoey conditions; ask for retry when no pitch |
| **Existing content gaps** (Azure TTS audio only; no native recordings; TTS models sometimes mispronounce tones themselves) | Model audio quality affects learning and reference contour | Prefer native recordings for tone-critical items where budget allows; at minimum validate TTS tones on the hard set (one community test found a TTS voice's T1 falling 14 semitones) |

**Open questions the research could not settle (verify in spike):**
1. Does SpeechSuper's `tone_sandhi` cover 3-3-3 chain groupings, 一, 不, neutral tone, and does its `tone_sound_like` accurate report heard tones for real learners?
2. Does TonePerfect API's Mandarin engine perform as documented on our content, and what is its underlying provider/data-residency?
3. What latency do SpeechSuper / TonePerfect / Lingolix actually deliver (including from our Fly.io region)?
4. Which provider (if any) accepts our surface pinyin reference cleanly for 3+ T3 chains and polyphones?
5. How do all providers behave on learner audio (not TTS) and on non-native/Taiwanese accents, in noisy rooms?
6. What does Azure alone score on a real 你好 with surface (ní hǎo) vs citation (nǐ hǎo) realisation, and on genuinely wrong tones (we have the community benchmark; confirm on our audio)?
7. Exact data-processing terms for each vendor (retention, training use, region) — needed for the privacy policy.
8. Are native recordings required, or is Azure TTS acceptable as model audio for tone teaching?

---

## 11. Verdict against the brief

| Brief requirement | Realistic verdict |
|---|---|
| Use existing third-party tools/APIs, no ML training | **Yes.** Specialists (SpeechSuper, TonePerfect API, Lingolix, iFlytek/Chivox) are pre-trained, pay-per-use and are testable for $0–$20. No training needed. |
| Grade basic pronunciation | **Yes.** SpeechSuper/TonePerfect/Lingolix/Azure all give segmental scores; Azure is cheap and already integrated. |
| Grade tones (correct or not) | **Yes — with a specialist API.** Azure alone cannot report heard tone; SpeechSuper/TonePerfect/Lingolix return per-syllable tone scores/expected-vs-heard. Expect ~80–90% agreement on clear cases, not exam-grade; abstain on unclear. |
| Handle sandhi (two 3rd tones etc.) | **Yes — but not by pure plug-in.** Vendor sandhi support exists (SpeechSuper `tone_sandhi`, TonePerfect accept-sets, Lingolix 你好 accepted), but we must own the expected surface tones/accept-sets for 3+ chains, 一/不 and policy. ~1–2 weeks of deterministic rules, not ML. |
| "No customisation ourselves" | Mostly true for the *model*; not true for the *grading policy*. The remaining 20% (surface-tone text layer, accept-sets, feedback wording, UX) is where the product quality actually lives and is small. |
| Good product / happy learners | **Possible**, if we copy the proven UX (pitch overlay + expected vs heard + one tip + tone-pair drills), avoid false red marks, integrate with existing HSK vocab/stories, and validate on real audio before launch. |

**Recommendation:** run the §8 spike now. If it confirms the provider behaviour (likely, based on docs), build the MVP with **SpeechSuper or TonePerfect as primary tone engine, our own sandhi/accept-set layer, Azure for segmental/timings, and an F0 visualisation service**. Keep a provider behaviour so switching is cheap. Frame the feature honestly as a *practice and feedback coach*, not an exam scorer.

---

## 12. Sources

**Azure (fetched 2026-12-18)**
- How to use pronunciation assessment: https://learn.microsoft.com/en-us/azure/ai-services/speech-service/how-to-pronunciation-assessment
- Language support (33 PA locales; zh-CN/zh-TW/zh-HK): https://learn.microsoft.com/en-us/azure/ai-services/speech-service/language-support?tabs=pronunciation-assessment
- Speech services quotas/limits: https://learn.microsoft.com/en-us/azure/ai-services/speech-service/speech-services-quotas-and-limits
- Characteristics & limitations: https://learn.microsoft.com/en-us/azure/foundry/responsible-ai/speech-service/pronunciation-assessment/characteristics-and-limitations-pronunciation-assessment
- Transparency note: https://learn.microsoft.com/en-us/azure/foundry/responsible-ai/speech-service/pronunciation-assessment/transparency-note-pronunciation-assessment
- Interactive language learning page: https://learn.microsoft.com/en-us/azure/ai-services/speech-service/language-learning-with-pronunciation-assessment
- Azure Speech pricing page (STT $1/hr, 5 hr free; PA prosody add-on $0.30/hr): https://azure.microsoft.com/en-us/pricing/details/cognitive-services/speech-services/
- Live zh-CN REST response/fixture & findings (public GitHub issue, 2026-11-30): https://github.com/EngramTools/amosblomqvist-learnharness/issues/34
- Community Azure-vs-local tone benchmark (316 live replies, TTS clips): https://github.com/scalefreegan/lingo-dojo/pull/31 and https://github.com/scalefreegan/lingo-dojo/blob/main/docs/pronunciation-proof.md

**Mandarin specialist APIs**
- SpeechSuper docs: https://docs.speechsuper.com/ · pricing: https://www.speechsuper.com/pricing.html · trial: https://www.speechsuper.com/free-trial.html · samples: https://github.com/speechsuper/speechsuper-api-samples
- SpeechSuper Mandarin params/response (`sent.eval.cn`, `word.eval.cn`, `promax`, `validate-text`): https://docs.speechsuper.com/Languages/Mandarin%20Chinese/sent.eval.cn.md
- TonePerfect API: https://api.toneperfect.app/ · Mandarin scoring: https://api.toneperfect.app/mandarin-tone-scoring-api/ · how scoring works: https://api.toneperfect.app/blog/how-pronunciation-scoring-works/ · tone sandhi: https://api.toneperfect.app/blog/tone-sandhi-in-pronunciation-scoring/ · pricing: https://api.toneperfect.app/ · app: https://toneperfect.app/

**China vendors**
- iFlytek ISE API (CN docs): https://www.xfyun.cn/doc/Ise/IseAPI.html · product: https://www.xfyun.cn/services/ise · global: https://global.xfyun.cn/products/ise
- Chivox: https://www.chivox.com/
- Tencent SOE: https://cloud.tencent.com/product/soe · pricing doc: https://cloud.tencent.com/document/product/884/44468

**Global APIs / edtech**
- Google Cloud STT pricing: https://cloud.google.com/speech-to-text/pricing · AWS Transcribe pricing: https://aws.amazon.com/transcribe/pricing/ · AssemblyAI: https://www.assemblyai.com/pricing · Deepgram: https://deepgram.com/pricing · Speechmatics: https://www.speechmatics.com/pricing · Rev AI: https://www.rev.ai/pricing · OpenAI pricing: https://developers.openai.com/api/docs/pricing · Speechace: https://www.speechace.com/ · ELSA API: https://elsaspeak.com/en/elsa-api/ · Web Speech API: https://developer.mozilla.org/en-US/docs/Web/API/Web_Speech_API

**Open-source / tools**
- pypinyin (MIT, v0.55.0): https://pypi.org/project/pypinyin/ · `tone_sandhi.py`: https://github.com/mozillazg/python-pinyin/blob/master/pypinyin/contrib/tone_sandhi.py · limitations verified by running v0.55.0
- pinyin-pro (MIT, v3.29.5): https://www.npmjs.com/package/pinyin-pro
- MFA Mandarin model (CC BY 4.0): https://mfa-models.readthedocs.io/ · WhisperX: https://github.com/m-bain/whisperX · librosa: https://librosa.org/ · pyworld: https://pypi.org/project/pyworld/ · torchcrepe: https://github.com/maxrmorrison/torchcrepe · Parselmouth (GPLv3): https://github.com/YannickJadoul/Parselmouth
- Pronunciada (Apache-2.0): https://github.com/moglearn/pronunciada · SpeakGoodChinese 3: https://github.com/robvanson/sgc3

**Competitors / market**
- TonePerfect app: https://apps.apple.com/us/app/toneperfect-ai-pronunciation/id6757938528 · Zhen: https://apps.apple.com/us/app/zhen-mandarin-tone-coach/id6795368417 · Chinese Tone Trainer Pro: https://chinesetonetrainer.com/ · Chinese Tone Checker: https://chinesetonechecker.com/ · Laoshi: https://laoshi.io/ · SuperChinese: https://www.superchinese.com/ · HelloChinese: https://www.hellochinese.cc/ · Duolingo blog (how it teaches/grades Chinese): https://blog.duolingo.com/improving-how-duolingo-teaches-chinese-and-other-languages/
- Show HN 2019 Mandarin Tone Trainer failure thread: https://news.ycombinator.com/item?id=21851495 · 2026 9M-param tutor write-up: https://simedw.com/2026/01/31/ear-pronunication-via-ctc/ · HN discussion: https://news.ycombinator.com/item?id=46832074
- Hacking Chinese speech-recognition tests: https://www.hackingchinese.com/using-speech-recognition-to-improve-chinese-pronunciation-part-1/ and https://www.hackingchinese.com/using-speech-recognition-to-improve-chinese-pronunciation-part-2/
- Apple US App Store reviews/metadata via iTunes Lookup/Search & review RSS (fetched 2026-12-18)

**Tone sandhi / linguistics**
- Wikipedia *Standard Chinese phonology*: https://en.wikipedia.org/wiki/Standard_Chinese_phonology · *Tone sandhi*: https://en.wikipedia.org/wiki/Tone_sandhi · *Pinyin*: https://en.wikipedia.org/wiki/Pinyin · *Erhua*: https://en.wikipedia.org/wiki/Erhua · *Taiwanese Mandarin*: https://en.wikipedia.org/wiki/Taiwanese_Mandarin
- Tu, Wong, Cha (2017) trisyllabic T3 sandhi by Cantonese speakers: https://www.isca-archive.org/interspeech_2017/tu17c_interspeech.pdf · Tu & Cha (2022) trisyllabic sandhi by L2 learners: https://www.isca-archive.org/speechprosody_2022/tu22_speechprosody.pdf
- Tian et al. (2022) tone sandhi in large corpora: https://www.isca-archive.org/interspeech_2022/tian22e_interspeech.pdf
- Pinyin tone sandhi productivity L1/L2 (PLSA 2025): https://journals.linguisticsociety.org/proceedings/index.php/PLSA/article/download/5886/5737
- HSKK scoring description: https://www.chinesetest.cn/userfiles/file/HSKK-pingfen.pdf
- Surendran & Niyogi (2004) functional load of tone: https://www.isca-archive.org/speechprosody_2004/surendran04_speechprosody.pdf

**Accuracy / CAPT research**
- Liao et al. (2010) decision-tree tone assessment: https://www.isca-archive.org/interspeech_2010/liao10b_interspeech.pdf
- Huang et al. (2008) speaker-adaptive Mandarin pronunciation evaluation: https://www.isca-archive.org/iscslp_2008/huang08_iscslp.pdf
- Hussein et al. (2010) CALL system tone recognition/error detection: https://www.isca-archive.org/speechprosody_2010/hussein10_speechprosody.pdf · SLaTE 2011: https://www.isca-archive.org/slate_2011/hussein11_slate.pdf
- Jia et al. (2008) prosody evaluation: https://www.isca-archive.org/speechprosody_2008/jia08_speechprosody.pdf
- Speech Prosody 2024 commercial API evaluation: https://doi.org/10.21437/speechprosody.2024-51
- Scientific Reports (2025) Siamese tone evaluation: https://www.nature.com/articles/s41598-025-08544-8
- Mathematics (2025/26) L2 Mandarin tone review: https://www.mdpi.com/2227-7390/14/1/145
- LLT (2024) "feedback that is good enough": https://doi.org/10.64152/10125/73582
- Chun, Jiang, Kenstowicz (2015) learner-created tone visualisations: https://doi.org/10.1075/jslp.1.1.04chu
- Wang, Spence, Jongman (1999) tone perception training: https://doi.org/10.1121/1.428217 · Wang, Jongman, Sereno (2003): https://doi.org/10.1121/1.1531176
- Tu, Hsiung, Wu, Sung (2014) Japanese learners' disyllabic tone errors: https://www.isca-archive.org/interspeech_2014/tu14b_interspeech.pdf
- Ding et al. (2012) German learners' tone perception/production: https://www.isca-archive.org/speechprosody_2012/ding12b_speechprosody.pdf
- Covert contrast (UWM 2016): https://dc.uwm.edu/cgi/viewcontent.cgi?article=2180&context=etd
- Sandhi rule application mechanisms (Speech Communication 2019): https://doi.org/10.1016/j.specom.2019.10.008
