# Attribution and licenses

`priv/data/hsk_words.json` combines data from the sources below. The combined
file is distributed under the following terms. Applications displaying or
redistributing this data must surface the CC-CEDICT attribution and license
notice (and make the CC BY-SA 4.0 share-alike terms available) as well as the
MIT notices below.

---

## CC-CEDICT — English definitions and full local lookup dictionary (CC BY-SA 4.0)

English definitions in `priv/data/hsk_words.json` (including definitions inside
`variants`) and the full local lookup dataset
`priv/data/cedict_1_0_ts_utf-8_mdbg.txt.gz` (imported into `cedict_entries`)
are derived from **CC-CEDICT**.

- CC-CEDICT: Community maintained free Chinese-English dictionary.
- Published by MDBG: https://www.mdbg.net/chinese/dictionary?page=cc-cedict
- Project home / editor: https://cc-cedict.org/
- Referenced work: CEDICT — Copyright (C) 1997, 1998 Paul Andrew Denisowski
- License: **Creative Commons Attribution-ShareAlike 4.0 International
  (CC BY-SA 4.0)** — https://creativecommons.org/licenses/by-sa/4.0/
- HSK definitions source export: `cedict_1_0_ts_utf-8_mdbg.txt.gz`, publisher
  MDBG, export header date `2026-12-15T21:47:50Z`, 125,591 entries.
- Full lookup source export: `cedict_1_0_ts_utf-8_mdbg.txt.gz`, publisher MDBG,
  export header date `2026-12-29T05:38:59Z`, 125,680 entries. Packaged gzip
  SHA-256 `5a0248e6068f347aa9c74c9ca12f83b1b89dc32b1e4c23eca57d3c5aec69acdb`.

Required attribution notice:

> Definitions and dictionary data derived from CC-CEDICT
> (https://www.mdbg.net/chinese/dictionary?page=cc-cedict), published by MDBG
> and licensed under CC BY-SA 4.0
> (https://creativecommons.org/licenses/by-sa/4.0/). CEDICT Copyright (C) 1997, 1998
> Paul Andrew Denisowski. CC-CEDICT entries were extracted, reformatted as
> JSON, and matched to HSK vocabulary entries.

Changes made: For `hsk_words.json`, CC-CEDICT entries were matched to HSK terms
(via hsk30's CEDICT key and a simplified + tone-insensitive pinyin fallback),
their `/`-delimited English glosses were extracted, deduplicated, and stored in
the `definitions` arrays. The full CC-CEDICT gzip is redistributed verbatim for
local import into `cedict_entries`, where numbered pinyin is also converted to
tone-marked display pinyin. The `definitions` field and any derivative
dictionary data are licensed under CC BY-SA 4.0. Attribution, a link to the
license, and an indication of changes are required; derivative dictionary data
must be shared under the same license.

---

## ivankra/hsk30 — HSK 3.0 vocabulary list (MIT)

HSK term ordering/IDs, simplified and traditional characters, pinyin,
part-of-speech codes, and variant/example structure come from
**`ivankra/hsk30`** (`hsk30.csv`).

- Source: https://github.com/ivankra/hsk30
- Snapshot: commit `4ff9e3915ce87baaecd7ebe263085573a4ea3192`
- License: MIT
- Upstream sources noted by hsk30: [elkmovie/hsk30](https://github.com/elkmovie/hsk30)
  and [shawkynasr/HSK-official-Query-System](https://github.com/shawkynasr/HSK-official-Query-System),
  based on the PRC Ministry of Education HSK 3.0 standards list.

MIT notice:

```
MIT License

Copyright (c) 2023 Ivan Krasilnikov
Copyright (c) 2021 Shawky
Copyright (c) 2021 Pleco Inc.

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

---

## drkameleon/complete-hsk-vocabulary — frequency ranks (MIT)

`frequency_rank` values (and the inputs used for the deterministic HSK 7/8/9
split) come from **`drkameleon/complete-hsk-vocabulary`** (`complete.min.json`,
field `q`).

- Source: https://github.com/drkameleon/complete-hsk-vocabulary
- Snapshot: commit `7ac65bf1a6387d35f1ade478906172a19311c7f9`
- License: MIT
- Upstream note: that project lists `krmanik/HSK-3.0-words-list` as its
  frequency data source. We use only the rank value from the MIT-licensed
  compilation.

MIT notice:

```
MIT License

Copyright (c) 2026 Yanis Zafirópulos

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## makemeahanzi — character decomposition and etymology hints (LGPL-3.0)

`priv/data/hanzi_components.json` is a generated derivative of
**makemeahanzi** `dictionary.txt`. It stores, for each single Chinese
character, the IDS decomposition string, Kangxi radical, and etymology
hint/type used by the reader's hover dictionary breakdown.

- Project: https://github.com/skishore/makemeahanzi
- Snapshot: commit `00a40192cc20ebf7d44fcd2978fba3a72cee798a`
- Upstream `dictionary.txt` is derived from Unihan
  (http://unicode.org/charts/unihan.html) and CJKlib
  (https://github.com/cburgmer/cjklib)
- License: GNU Lesser General Public License v3.0 or later (LGPL-3.0-or-later),
  plus the Unihan copyright and permission notice
- Full notice and license text: `priv/data/licenses/makemeahanzi-LICENSE.txt`
  (LGPL-3.0-or-later additional permissions and Unihan notice) together with
  the incorporated GPLv3 text in `priv/data/licenses/GPL-3.0.txt`
- Generator: `scripts/generate_hanzi_components.py` (verifies the pinned source
  SHA-256, keeps single characters, drops unknown `？` decompositions,
  normalizes whitespace, applies a small learner-facing hint override map for
  known upstream errors such as 鸟/麦, and emits compact sorted JSON)

Changes made: extracted a subset of fields (decomposition, radical, etymology
hint and type) for single characters, normalized non-breaking spaces, corrected
hints for 鸟 and 麦, and reformatted as a compact JSON object keyed by
character. The derived data is shared under the same LGPL-3.0-or-later terms.
Attribution, both license texts, and this change notice must be preserved with
redistributions.

---

## Note on the HSK 7–9 split

The official HSK 3.0 list groups levels 7, 8, and 9 together (5,636 terms).
The discrete `hsk_level` values 7, 8, and 9 in `hsk_words.json` are a
deterministic approximation produced for this app by splitting that list by
frequency rank; they are not official HSK classifications. See `README.md` for
the exact algorithm.

## Spanish starter dictionary

`priv/data/es/words.json` and the Spanish seed stories are an original curated
development fixture; frequency ranks are derived from the hermitdave/FrequencyWords
Spanish list (MIT). Spanish audio uses Microsoft/Azure neural voices
(`es-ES-ElviraNeural` pinned for word/number clips). See
`priv/data/es/ATTRIBUTION.md` and the in-app `/attribution` page.

## French starter dictionary

`priv/data/fr/words.json` and the French seed stories are an original curated
development fixture; `frequency_rank` values are deterministic sequential ranks
(1..N) produced by `scripts/fr_build_content.py` from a hand-curated priority
ordering, with no external frequency corpus bundled. French audio uses
Microsoft/Azure neural voices (`fr-FR-DeniseNeural` pinned for word/number
clips; story narration cast voices `fr-FR-DeniseNeural`, `fr-FR-EloiseNeural`,
and `fr-FR-HenriNeural`; English sentence clips `en-US-AriaNeural`). See
`priv/data/fr/ATTRIBUTION.md` and the in-app `/attribution` page.

## Russian starter dictionary

`priv/data/ru/words.json` is an original curated development fixture. Production Russian dictionary data should derive from OpenRussian / Wiktionary / Kaikki (CC BY-SA 4.0) and permissive frequency lists (Leipzig CC BY 4.0, Leeds CC BY 2.5, DetCorpus CC0); see `priv/data/ru/ATTRIBUTION.md` and the in-app `/attribution` page.
