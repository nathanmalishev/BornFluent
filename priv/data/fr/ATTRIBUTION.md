# French vocabulary and seed content attribution

## Bundled starter dataset (development fixture)

`priv/data/fr/words.json`, `priv/repo/seed_data/fr/stories.json`, and the
cover SVGs under `priv/static/uploads/fr/seed/covers/` are an **original,
curated development fixture** written for this repository to exercise the
French tokenizer, importer, validator, seed manifest, and offline app setup.

The French headwords, accented spellings and English glosses, CEFR level
assignments (`hsk_level` 1=A1 ... 6=C2), parts of speech, inflection tables
(including deterministic regular/irregular verb conjugations and elided
clitic forms), and all 19 graded-reader stories were authored for
this fixture. They are not a bulk export of any dictionary or frequency
corpus.

The fixture is intentionally a curated starter set, not a complete French
dictionary. Production dictionary data may be derived from permissive /
share-alike sources such as Wiktionary / French Wiktionary (CC BY-SA 4.0),
Kaikki extracts (CC BY-SA 4.0), or Leipzig Corpora Collection (CC BY 4.0). If
replaced or supplemented, include the upstream attribution, license links,
and a note of changes as required by those licenses.

## Frequency ranks

`frequency_rank` values in `priv/data/fr/words.json` are unique sequential
ranks (1..N) produced deterministically by `scripts/fr_build_content.py`: a
hand-curated priority list of high-frequency French function words and core
vocabulary comes first, followed by remaining entries ordered by CEFR level
and headword. No external frequency corpus is bundled or required; the
ranking is a stable development-fixture ordering rather than corpus counts.

## Audio

Committed French audio lives under `priv/static/uploads/fr/seed/`
(520 word clips, 369 number clips,
285 target + 285 English
sentence clips, 57 chapter clips; 1,516 MP3 clips plus 19 SVG covers) and was generated offline
with `scripts/fr_generate_audio.py` using `edge-tts` and the same **Azure AI
Speech** French (`fr-FR`) neural voices configured in
`LanguageApp.Languages.French`. The manifest records deterministic storage
keys (`fr/seed/audio/...`):

- Default word / number clip voice: `fr-FR-DeniseNeural` (pinned female voice
  from `LanguageApp.Content.Speech.default_voice("fr")`).
- Story narration may use `fr-FR-DeniseNeural`, `fr-FR-EloiseNeural`, or
  `fr-FR-HenriNeural` according to the story cast.
- English translation clips use `en-US-AriaNeural`.

Word clips always use the pinned default female voice, never a story narrator
or character voice. Number clips are generated with the same pinned default
voice and deterministic `fr/seed/audio/numbers/<sha256-prefix>.mp3` keys from
`Numbers.pregen_texts("fr")` supplied via `--numbers-json`.

## Bucket / production note

Production French dictionary data should be built from permissively licensed
or CC BY-SA sources with proper attribution and share-alike compliance for
derived dictionary data. Full notices for this French starter fixture live in
`priv/data/fr/ATTRIBUTION.md`.
