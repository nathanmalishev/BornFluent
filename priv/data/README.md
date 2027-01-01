# HSK vocabulary data

`priv/data/hsk_words.json` contains the HSK 3.0 vocabulary list (11,092 terms)
with discrete HSK levels **1–9** (no HSK 0 and no grouped bands), CC-CEDICT
English definitions, and frequency ranks.

- File: `priv/data/hsk_words.json`
- Format: UTF-8, minified JSON array (one object per HSK 3.0 term)
- Size: 2,307,752 bytes (~2.3 MB)
- SHA-256: `edb2e344c422579a86c55afeff86349acf841635f7c968e71b9eb54ed1b5670d`
- Ordering: sorted by `(hsk_level, source_id)` ascending

## Full CC-CEDICT lookup dataset

`priv/data/cedict_1_0_ts_utf-8_mdbg.txt.gz` is the full CC-CEDICT export
(125,680 entries), imported into the separate `cedict_entries` table and used
as a free local fallback before any DeepSeek definition lookup. Import or
refresh it with `mix content.import_cedict`; production imports it on boot only
when `cedict_entries` is empty. See [`ATTRIBUTION.md`](ATTRIBUTION.md) for
licenses and required notices.

## Chinese character components and etymology

`priv/data/hanzi_components.json` is a compact dataset of ~9,574 single
characters derived from makemeahanzi `dictionary.txt` (commit
`00a40192cc20ebf7d44fcd2978fba3a72cee798a`). It provides the IDS decomposition
string, Kangxi radical, and etymology hint/type used by the reader's hover
dictionary to break words into characters and components. Regenerate it with
`python3 scripts/generate_hanzi_components.py` (the script verifies the source
SHA-256 against the pinned snapshot and applies a small hint-override map for
known upstream errors such as 鸟/麦); see
[`ATTRIBUTION.md`](ATTRIBUTION.md) and
[`licenses/makemeahanzi-LICENSE.txt`](licenses/makemeahanzi-LICENSE.txt) plus
[`licenses/GPL-3.0.txt`](licenses/GPL-3.0.txt) for the LGPL-3.0-or-later, GPLv3,
and Unihan notices.

## Spanish starter dictionary

`priv/data/es/words.json` is a curated 549-entry Spanish CEFR A1–C2 starter
vocabulary fixture with stress-marked readings, English glosses, POS, frequency
ranks, and 3,971 inflected forms (including verb conjugations and gender/number
variants). It is imported with `mix content.import_spanish` and documented in
[`es/ATTRIBUTION.md`](es/ATTRIBUTION.md). The matching curated seed stories live
in `priv/repo/seed_data/es/stories.json` (19 stories across A1–C2 with committed
covers and audio under `priv/static/uploads/es/seed/`).

## French starter dictionary

`priv/data/fr/words.json` is a curated 520-entry French CEFR A1–C2 starter
vocabulary fixture with French orthographic readings, English glosses, POS,
frequency ranks, and 4,685 inflected forms (including verb conjugations and
elided clitic forms). Per-level counts: A1 271, A2 71, B1 54, B2 33, C1 47,
C2 44. It is imported with `mix content.import_french` and documented in
[`fr/ATTRIBUTION.md`](fr/ATTRIBUTION.md). The matching curated seed stories live
in `priv/repo/seed_data/fr/stories.json` (19 stories across A1–C2, 57 chapters,
285 sentences, 2,975 tokens, with committed covers and audio under
`priv/static/uploads/fr/seed/`).

## Tone guesser word pools

`priv/data/tone_pools.json` is a generated derivative of
`hsk_words.json` containing four disjoint 100-word difficulty pools
(`easy`, `medium`, `hard`, `expert`) used by the tone guesser. Regenerate it
with `python3 scripts/generate_tone_pools.py`; see
`docs/TONE_GUESSER_LEVELS.md` for the research basis and selection rules.


## Sources and versions

| Data | Source | Version / snapshot | License |
|---|---|---|---|
| HSK 3.0 terms, pinyin, POS, traditional forms, variants | [ivankra/hsk30](https://github.com/ivankra/hsk30) `hsk30.csv` | commit `4ff9e3915ce87baaecd7ebe263085573a4ea3192`; `hsk30.csv` SHA-256 `8c2b73f74776240bcf154624730fc6fb2c42c254d5c5d0f88943878b8e575b9b` | MIT |
| English definitions | [CC-CEDICT](https://www.mdbg.net/chinese/dictionary?page=cc-cedict) export `cedict_1_0_ts_utf-8_mdbg.txt.gz` | header date `2026-12-15T21:47:50Z`, 125,591 entries; plain-text SHA-256 `030a8e3537dd3e6e30645ac0940aa354a6ecbca37541af9ae9eb4621c27bb765` | CC BY-SA 4.0 |
| Full local lookup dictionary (`cedict_entries`) | [CC-CEDICT](https://www.mdbg.net/chinese/dictionary?page=cc-cedict) export `cedict_1_0_ts_utf-8_mdbg.txt.gz` | header date `2026-12-29T05:38:59Z`, 125,680 entries; packaged gzip SHA-256 `5a0248e6068f347aa9c74c9ca12f83b1b89dc32b1e4c23eca57d3c5aec69acdb` | CC BY-SA 4.0 |
| Frequency ranks | [drkameleon/complete-hsk-vocabulary](https://github.com/drkameleon/complete-hsk-vocabulary) `complete.min.json` (`q` field) | commit `7ac65bf1a6387d35f1ade478906172a19311c7f9`; SHA-256 `52d8e64ba65a6db4a38ea34302c6de5df53cdb5145254b25edcbf93b80676434` | MIT |
| Character decomposition, radicals, etymology hints | [makemeahanzi](https://github.com/skishore/makemeahanzi) `dictionary.txt` | commit `00a40192cc20ebf7d44fcd2978fba3a72cee798a`; source SHA-256 `744bb05d5b0742e9ee35c37791f94d56a173349b3367569e7ca11e510364d203`; generated file SHA-256 `b5055fcaeb4d71e8d25c588afdbfbafea546ada441bf8d9a6fc393ee60bad7d8` | LGPL-3.0-or-later + Unihan notice |

## Record schema

Required fields on every object:

```json
{
  "source_id": "L1-0004",
  "simplified": "爸爸",
  "traditional": "爸爸",
  "pinyin": "bàba",
  "definitions": ["(coll.) father; dad (CL:位[wei4])"],
  "hsk_level": 1,
  "pos": "N",
  "frequency_rank": 908
}
```

| Field | Type | Notes |
|---|---|---|
| `source_id` | string | Original `ID` from `hsk30.csv`; unique across all 11,092 records. `L1-`…`L6-` prefixes match levels 1–6; `L7-` is the official 7–9 source list (split into levels 7/8/9, see below). Useful for traceability. |
| `simplified` | string | Primary simplified form. Multi-entry HSK cells such as `爸爸\|爸` are resolved to the primary form (`爸爸`). |
| `traditional` | string | Primary traditional form. When HSK lists several (`裡\|裏`), this is the first one; see `traditional_variants`. |
| `pinyin` | string | Primary pinyin with tone diacritics, first/primary reading (e.g. `shéi` for 谁). |
| `definitions` | array of strings | English glosses from CC-CEDICT. Empty list `[]` if no CC-CEDICT entry matched (27 compositional phrases). |
| `hsk_level` | integer 1–9 | Always an integer 1–9. Never null, never 0, never a band. |
| `pos` | string | Part-of-speech code(s) from `hsk30.csv`, `/`-separated (e.g. `V/N`). Empty string `""` where HSK provides none (1,358 rows). |
| `frequency_rank` | integer or `null` | Relative frequency rank from drkameleon/complete-hsk-vocabulary: lower = more common. `null` when missing (upstream sentinel `1000000` mapped to `null`; 84 rows). |

Optional fields:

| Field | Type | Notes |
|---|---|---|
| `traditional_variants` | array of strings | Additional traditional forms when the HSK `Traditional` cell contained `\|`-separated alternatives (e.g. 里: `traditional: "裡"`, `traditional_variants: ["裏"]`). Present on 34 rows. |
| `variants` | array of objects | Alternative entries from hsk30's `Variants` column after the primary one. Each object has `simplified`, `traditional`, `pinyin`, `definitions`, `pos`, and optional `example: true`. Present on 39 rows (39 alternative entries total). |

### Multi-entry cells and variants

- `hsk30.csv` provides a `Variants` JSON list on 45 rows. The first sub-entry is
  used as the primary record. This also cleans single-entry oddities such as
  `称1`, `面1`, `面2`, `…极了` (→ `极了`), and `…分之…` (→ `分之`).
- Sibling forms like `爸爸|爸` and `有时候|有时`: primary is `爸爸` /
  `有时候`; the alternative (`爸`, `有时`) is stored in `variants` with its own
  pinyin, traditional form, POS, and definitions.
- Pinyin alternatives like `谁 shéi/shuí` and `熟 shú/shóu`: primary uses the
  first reading (`shéi`, `shú`); the alternative reading is stored in
  `variants` as a second entry with the same `simplified`.
- Prefix/suffix examples like `第（第二）` and `子（桌子）`: primary is the
  bound form (`第`, `子`); the example form (`第二`, `桌子`) is in `variants`
  with `"example": true`.
- `traditional` with multiple forms (e.g. `表|錶`, `里` → `裡|裏`): first form
  is `traditional`; the rest are in `traditional_variants`.
- **Duplicate `simplified` values exist and are expected**: 138 simplified
  strings appear on more than one row (e.g. `面1`/`面2` → 面 `miàn` with
  traditional 面/麵, or polyphonic readings). Distinguish entries by
  `source_id` (or `simplified` + `pinyin` + `traditional`), not `simplified`
  alone.

### Definition matching

1. Exact match against the CC-CEDICT key(s) listed in hsk30's `CEDICT` column
   (e.g. `愛|爱[ai4]`). Matched 11,039 primary rows.
2. Fallback for changed/updated CC-CEDICT entries: match entries by `simplified`
   plus tone-insensitive pinyin comparison. Recovered 26 rows (e.g. 中医,
   是不是, 美金, 搜集, 泄露, 嘱咐).
3. No CC-CEDICT entry: `definitions: []` (27 rows, mostly compositional phrases
   such as 车上, 不太, 送到, 这时候, 能不能, 着眼). Variant entries of those
   rows can still carry definitions (e.g. 这时候 has empty definitions while
   its variant 这时 has definitions).

CC-CEDICT glosses are kept as separate strings split on `/` from the dictionary
line, deduplicated in original order. Classifier notes such as `CL:位[wei4]` are
preserved inside the gloss text.

## HSK levels 7–9 split (approximation)

The official HSK 3.0 list labels levels 1–6 individually but groups levels 7–9
into a single `7-9` list (5,636 terms), and `hsk30.csv` does not split it either.
Because the app requires discrete levels 7, 8, and 9, the 7–9 list was split
deterministically using the frequency ranks:

1. Select all 5,636 rows with official level `7-9` (`source_id` prefix `L7-`).
   For 7–9 rows, `frequency_rank` is the drkameleon frequency rank for the
   primary `simplified` form (5,636/5,636 matched).
2. Sort ascending by `(frequency_rank, simplified, source_id)`, with missing
   ranks (upstream sentinel `1000000`, stored as `null`) sorted **last** as
   `1000000`. `simplified` is compared by Unicode code point; `source_id`
   breaks any remaining tie. No randomness or hash.
3. Assign the first 1,879 rows to **HSK 7**, the next 1,879 to **HSK 8**, and
   the remaining 1,878 to **HSK 9**.

Result: 5,636 → 1,879 / 1,879 / 1,878.

| Boundary | Source ID | Simplified | Level | Frequency rank |
|---|---|---|---|---|
| First row of level 7 | `L7-1233` | 该 | 7 | 116 |
| Last row of level 7 | `L7-1174` | 逢 | 7 | 9,707 |
| First row of level 8 | `L7-1593` | 好说 | 8 | 9,718 |
| Last row of level 8 | `L7-4479` | 先天 | 8 | 16,558 |
| First row of level 9 | `L7-1908` | 记号 | 9 | 16,561 |
| Last row of level 9 | `L7-2666` | 领军 | 9 | `null` (missing rank) |

Frequency rank ranges (non-null): level 7 = 116–9,707, level 8 = 9,718–16,558,
level 9 = 16,561–379,791, followed by the 55 missing-rank rows at the end of
level 9.

**This split is an approximation, not an official HSK classification.** The
HSK 7–9 list is officially undifferentiated. The split treats more frequent
words as lower difficulty (HSK 7) and rarer words as higher difficulty (HSK 9).
It can be recomputed from the output by selecting `source_id` starting with
`L7-` and re-sorting by `(frequency_rank is null, frequency_rank, simplified,
source_id)`.

Note on frequency provenance: drkameleon/complete-hsk-vocabulary is MIT-licensed
and lists `krmanik/HSK-3.0-words-list` as its frequency source. We use only its
`q` rank from the MIT-licensed compilation; re-verify upstream terms if strict
standalone provenance is required.

## Counts per level

| HSK level | Official 1–6 / output 7–9 | Source |
|---|---|---|
| 1 | 500 | exact official count |
| 2 | 772 | exact official count |
| 3 | 973 | exact official count |
| 4 | 1,000 | exact official count |
| 5 | 1,071 | exact official count |
| 6 | 1,140 | exact official count |
| 7 | 1,879 | deterministic split of official 7–9 list |
| 8 | 1,879 | deterministic split of official 7–9 list |
| 9 | 1,878 | deterministic split of official 7–9 list |
| **Total** | **11,092** | matches `hsk30.csv` row count |

## Data quality notes

- 11,092 entries; 11,092 unique `source_id`; all `hsk_level` values are
  integers in 1–9; levels 1–9 all present.
- 11,065 entries have non-empty CC-CEDICT definitions; 27 are empty.
- 11,008 entries have a `frequency_rank`; 84 are `null` (3 in L1, 10 in L2,
  1 in L3, 5 in L4, 4 in L5, 6 in L6, 55 in level 9 from the 7–9 split).
- 10,944 unique `simplified` forms across 11,092 rows; 138 simplified strings
  have multiple entries (polyphones/multi-sense).
- `pos` is empty for 1,358 rows where hsk30 has no POS value.
- Sample entries verified: 爱 (level 1, `ài`), 爱好 (level 1, `àihào`),
  爸爸 (level 1, variant 爸), 谁 (`shéi`, variant reading `shuí`), 第
  (variant 第二 example), 面/麵 (two level 2 entries), 里 (`裡` +
  `traditional_variants: ["裏"]`), 中医 (fallback defs), 该 (`L7-1233` level
  7), 好说 (level 8), 记号 and 领军 (level 9).

## Validation

Validated with a Python 3 script (JSON parse, schema/type checks, unique
`source_id`, required fields, no nil levels, levels 1–9 present, per-level
counts, sample words, and monotonic 7/8/9 frequency bands). All assertions
passed. Quick check:

```bash
python3 - <<'PY'
import json, collections
data = json.load(open("priv/data/hsk_words.json", encoding="utf-8"))
assert len(data) == 11092
assert all(isinstance(w["hsk_level"], int) and 1 <= w["hsk_level"] <= 9 for w in data)
print(dict(sorted(collections.Counter(w["hsk_level"] for w in data).items())))
PY
```
