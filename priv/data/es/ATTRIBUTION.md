# Spanish vocabulary and seed content attribution

## Bundled starter dataset (development fixture)

`priv/data/es/words.json`, `priv/repo/seed_data/es/stories.json`, and the
cover SVGs under `priv/static/uploads/es/seed/covers/` are an **original,
curated development fixture** written for this repository to exercise the
Spanish tokenizer, importer, validator, seed manifest, and offline app setup.

The Spanish headwords, stress-marked reading aids (acute accents showing
syllable stress), English glosses, CEFR level assignments (`hsk_level`
1=A1 ... 6=C2), parts of speech, inflection tables, and all 37 graded-reader
stories were authored for this fixture. They are not a bulk export of any
dictionary or frequency corpus.

The fixture is intentionally a curated starter set, not a complete Spanish
dictionary. Production dictionary data may be derived from permissive /
share-alike sources such as Wiktionary / Spanish Wiktionary (CC BY-SA 4.0),
Kaikki extracts (CC BY-SA 4.0), Leipzig Corpora Collection (CC BY 4.0), or
CREA / Corpus del Español (subject to their respective terms). If replaced or
supplemented, include the upstream attribution, license links, and a note of
changes as required by those licenses.

## Frequency ranks

`frequency_rank` values in `priv/data/es/words.json` are unique sequential
ranks (1..N) derived from the **hermitdave/FrequencyWords** Spanish
`es_50k` word frequency list:

- Source: https://github.com/hermitdave/FrequencyWords
- License: MIT License
- List: Spanish (`es_full` / `es_50k`), ordered by corpus frequency.
- Usage: each entry's rank is its best (minimum) position when matching the
  headword or any inflected form against the list, then entries are given
  unique sequential ranks 1..N. Entries with no match in the list are sorted
  after matched entries rather than given invented corpus counts.

When the fixture is rebuilt without `es_50k.txt`, the generator falls back to
a deterministic ordering; run `scripts/es_build_content.py` with the list
present to reproduce the documented ranking.

## Audio

Committed Spanish audio lives under `priv/static/uploads/es/seed/`
(549 word clips, 369 number clips, 573 target + 573 English sentence clips,
111 chapter clips) and was generated offline with `scripts/es_generate_audio.py`
using `edge-tts` and the same **Azure AI Speech** Spanish (`es-ES`) neural
voices; `mix content.generate_word_audio --language es` and
`mix content.generate_number_audio --language es` can also regenerate clips
through Azure Speech. The manifest records deterministic storage keys
(`es/seed/audio/...`):

- Default word / number clip voice: `es-ES-ElviraNeural` (pinned female voice
  from `LanguageApp.Content.Speech.default_voice/0` / `default_voice("es")`).
- Story narration may use `es-ES-ElviraNeural`, `es-ES-XimenaNeural`, or
  `es-ES-AlvaroNeural` according to the story cast.

Word clips always use the pinned default female voice, never a story narrator
or character voice.

## Bucket / production note

Production Spanish dictionary data should be built from permissively licensed
or CC BY-SA sources with proper attribution and share-alike compliance for
derived dictionary data. See the Russian fixture notice in
`priv/data/ru/ATTRIBUTION.md` for an example license checklist. Full notices
for this Spanish starter fixture live in `priv/data/es/ATTRIBUTION.md`.
