# Russian vocabulary attribution and licenses

## Bundled starter dataset (development fixture)

`priv/data/ru/words.json` is an **original, curated starter vocabulary
fixture** created for development and testing of the Russian study language.
It contains roughly 250 common Russian words and expressions across CEFR A1–B1
(`hsk_level` 1=A1, 2=A2, 3=B1, 4=B2, 5=C1, 6=C2) with stressed Cyrillic
readings (acute U+0301 or `ё`), concise English glosses, part of speech,
sequential frequency ranks, and common inflected surface forms.

It is **not** a bulk export of any dictionary, morphology database, or
frequency corpus. The headwords, stress marks, glosses, rankings, and form
lists were written by hand for this repository, so no third-party attribution
is required to ship this starter file. Keep this document with the fixture if
it is distributed separately.

The dataset is intentionally small and is not a substitute for a production
dictionary. It exists so the app can run offline, seed new environments, and
exercise the tokenizer/importer without network access or a Python
morphology dependency.

## Production Russian dictionary data

When the starter fixture is replaced or supplemented with a full Russian
dictionary, derive it from the following sources and satisfy their licenses.

### Dictionary / morphology sources (CC BY-SA)

Suggested upstreams:

- **OpenRussian** — https://www.openrussian.org/ (CC BY-SA 4.0)
- **Wiktionary** language data — https://www.wiktionary.org/ (CC BY-SA 4.0)
- **Kaikki** / Wiktionary extracts — https://kaikki.org/ (CC BY-SA 4.0;
  derived from Wiktionary)

Attribution requirements for CC BY-SA 4.0 material:

1. Credit the upstream source, authors, and publisher with a link to the
   source (e.g. "Russian dictionary data derived from Wiktionary /
   OpenRussian via Kaikki, licensed under CC BY-SA 4.0").
2. Include a link to the license:
   https://creativecommons.org/licenses/by-sa/4.0/
3. **Indicate changes**: state that entries were selected, converted to JSON,
   stress marks normalized, glosses trimmed/deduplicated, inflected forms
   extracted, and frequency ranks merged.
4. **Share-alike**: derivative dictionary data (including `definitions`,
   `forms`, and normalized morphology) must be distributed under the same
   CC BY-SA 4.0 terms, and the full license text or a link must be made
   available to recipients.
5. Do not imply endorsement by Wiktionary, OpenRussian, or Kaikki.

Example notice:

> Russian dictionary data derived from Wiktionary
> (https://www.wiktionary.org/) and OpenRussian
> (https://www.openrussian.org/) via Kaikki extracts (https://kaikki.org/),
> licensed under CC BY-SA 4.0
> (https://creativecommons.org/licenses/by-sa/4.0/). Entries were filtered,
> reformatted as JSON, stress marks normalized, definitions shortened, and
> inflected forms attached.

### Frequency lists (permissive)

Suggested upstreams for `frequency_rank` and corpus-derived ordering:

- **Leipzig Corpora Collection** — **CC BY 4.0**
  (https://creativecommons.org/licenses/by/4.0/). Attribution required:
  credit the Leipzig Corpora Collection / Universität Leipzig and the corpus
  used, link to the license, and indicate changes (rank normalization/merge).
- **Leeds / LEEDS frequency list** — **CC BY 2.5**
  (https://creativecommons.org/licenses/by/2.5/). Attribution required:
  credit the Leeds frequency list source, link to the license, and indicate
  changes.
- **DetCorpus** — **CC0 1.0** public-domain dedication
  (https://creativecommons.org/publicdomain/zero/1.0/). No attribution is
  legally required, but source credit is recommended.

If frequency ranks are merged from multiple lists, document the merge rule
(e.g. minimum rank or rank averaging) in the data README and keep the
individual license notices listed above.

### Recommended production attribution summary

Apps displaying or redistributing production Russian dictionary data should
surface:

- the dictionary source and CC BY-SA 4.0 license link;
- a statement of changes;
- the frequency-list source and its license link (CC BY 4.0 or CC BY 2.5);
- a path or link to the full attribution file.

`LanguageApp.Content.RussianImport.attribution_summary/0` and
`LanguageApp.Content.RussianImport.attribution_path/0` expose a short notice
and this file's path for the importer and admin/UI surfaces.
