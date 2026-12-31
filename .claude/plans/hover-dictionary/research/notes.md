# Research notes — hover dictionary

## Reader pipeline
- `LanguageAppWeb.ReaderLive` loads published story with preloaded chapters →
  sentences → tokens → dictionary_entry (`Library.get_published_story_with_content/1`).
- `build_chapter_data/1` turns tokens into token views (`surface`, `pinyin`,
  `hsk_level`, `entry_id`, `definitions`, timing, offsets).
- `ReaderComponents.token_span/1` renders each token as a `<button phx-click="select_token">`.
- Tapping a token calls `handle_event("select_token")` and sets `:word_sheet`
  (bottom sheet). This state currently lives only in assigns, not the URL.
- Continuous reading renders all chapter sections at once; otherwise only the
  current chapter.

## Dictionary data
- `dictionary_entries` (11k HSK rows): simplified, traditional, pinyin,
  definitions (JSON list), hsk_level, audio_url, language_code.
- `cedict_entries` (125k CC-CEDICT rows): simplified, traditional, pinyin,
  pinyin_numbered, definitions (JSON list), indexed on simplified/traditional.
- `LanguageApp.Content.Cedict.lookup/2` chooses best entry per word (prefers
  simplified match, matching reading, non-proper-noun, lowest id).
- Character decomposition is not in the repo. We generate a compact
  `priv/data/hanzi_components.json` from makemeahanzi `dictionary.txt`
  (Unihan/CJKlib, LGPL-3.0 + Unihan notice) with decomposition IDS string,
  radical, etymology type/hint for ~9.5k single chars.

## Performance strategy
- Hover must be instant: pre-render one `<template data-dictionary-card>` per
  unique word key on the server (same HEEx `word_card` component as the sheet),
  embedded in the page. A small JS hook clones the template into a single
  `position: fixed` popover on mouseover — zero network, zero JSON parsing.
- Server computes breakdown/cards in one batched pass at story mount using a
  single CC-CEDICT query for all word + character terms (no N+1).
- Only one popover node lives in the DOM; templates are inert.

## URL persistence (Iron Law)
- Selected/pinned word uses `?word=<token_id>`.
- `handle_params/3` validates the token id, restores `word_sheet` on
  refresh/reconnect, and canonicalizes invalid ids with `push_patch(replace: true)`.
- Token click / close push patches; chapter/sentence navigation clears `?word=`.
- Hover preview itself is ephemeral presentation (like a tooltip); clicking
  selects/pins and round-trips through the URL.
