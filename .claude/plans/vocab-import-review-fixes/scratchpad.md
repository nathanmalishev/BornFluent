# Scratchpad — Vocab Import Review Fixes

## Request
Plan fixes for the `/skill:phx-review` findings on commit `d0aa99d5`
("better import") in `crash_import` worktree, which fixed the prod OOM crash on
import and added loading states.

## Input / source
Review output from this session:

1. **WARNING** — Non-ASCII search is no longer case-insensitive
   - `lib/language_app/vocabulary.ex:1682` (`filter_saved_search/3`)
   - Uses SQLite `lower(?) LIKE lower(?)`; SQLite `lower()` only folds ASCII.
   - Removed `matches_query?/2` in `vocab_live.ex` used Elixir `String.downcase`.
   - Verified read-only: `select lower('ПРИВЕТ'), lower('ESPAÑA')` returns
     `ПРИВЕТ`, `espaÑa`.
   - Current only search test uses ASCII `"APPLE"`
     (`test/language_app/vocabulary_test.exs:539`).
2. **SUGGESTION** — Clamped `page` isn't re-canonicalized after event-driven reloads
   - `lib/language_app_web/live/vocab_live.ex:440` (`page = result.page`)
   - Handlers `handle_info({:word_definitions_updated, _}, socket)` (line 108),
     `toggle_word_tag` (~216), `create_tag_for_word` (~258), `mark_word` (~373)
     call `load_vocab(socket)` directly without `push_patch/2`.
   - If a word action shrinks filtered results below current page, assigns page
     becomes 1 but URL keeps `?page=N`.
3. **SUGGESTION** — Word audio background work is still invisible to the UI
   - `lib/language_app_web/live/vocab_live.ex:608` enqueues
     `GenerateWordAudioWorker` for imported entries without audio.
   - `lib/language_app/content/word_audio.ex:352` `update_entry_audio/2` updates
     DB only; worker does not broadcast updated entry.
   - `VocabComponents.vocab_word_card` has no pending-audio state.

## Research tracks
**SKIPPED** per Iron Law #7: input is a review output; the findings are the
research. No agents spawned; evidence below collected directly.

## Codebase evidence

- `Vocabulary.list_saved_words_page/2` (`vocabulary.ex:985`) currently:
  - builds base query with `filter_status/2`, `filter_tags/2`,
    `filter_saved_search/3`
  - `Repo.aggregate(base, :count, :id)` + `limit/offset` + preload page rows.
- Previous saved-word search (removed `VocabLive.matches_query?/2`) built haystack:
  `[entry.simplified, entry.traditional, entry.pinyin, format_definitions(entry.definitions, 10)]`,
  rejected nil/"" entries, joined with `" "`, `String.downcase` both haystack and
  query, then `String.contains?/2`.
- `LanguageAppWeb.VocabComponents.format_definitions/2` handles list of strings,
  map definitions with `"en"`/`"pos"` keys, single map, fallback "No definition yet".
- Existing `Vocabulary.search_dictionary_entries/2` (`vocabulary.ex:807`) documents
  SQLite `LIKE` as ASCII case-insensitive only; not part of this regression.
- Exqlite NIF (`deps/exqlite/lib/exqlite/sqlite3_nif.ex`) exposes no
  `sqlite3_create_function` API; registering a custom Unicode `lower` function is
  not available through current dependency.
- `VocabLive` URL canonicalization: `handle_params/3` loads then compares
  `canonical_params(params)` to `build_params/1` and `push_patch(..., replace: true)`
  (`vocab_live.ex:86-105`). `build_params/1` includes `page` only when > 1.
- `VocabLive.load_vocab/2` (`vocab_live.ex:412`) reads requested page from opts or
  socket assign, calls `list_saved_words_page`, then assigns `page = result.page`.
- `GenerateWordAudioWorker.perform/1`
  (`lib/language_app/content/workers/generate_word_audio_worker.ex`) returns
  `{:ok, %{dictionary_entry_id, skipped: false, audio_url}}` after
  `WordAudio.ensure_entry_audio/2`; skips entries with playable audio.
- `WordLookup.broadcast_updated/1` broadcasts `{:word_definitions_updated, ids}` on
  PubSub topic `"word_definitions"`. `VocabLive` (`mount/3` line 45) subscribes and
  `handle_info` reloads vocab; `ReaderLive` also subscribes (updates entry cards).
- `LanguageApp.Admin` already uses `Oban.Job` schema queries
  (`lib/language_app/admin.ex:213`), so querying pending audio jobs is established.
- `GenerateWordAudioWorker` Oban unique period 24h per `dictionary_entry_id`.
- `Oban` is in `testing: :manual` in test env; jobs persisted with state
  `"available"` until performed (via `all_enqueued/1`).
- `WordAudioTest` setup uses `SpeechFake` and `Storage.Local` temp prefix; worker
  tests already live in `test/language_app/content/word_audio_test.exs:223`.

## Decisions

1. **Search (Finding 1): lightweight Elixir search path for `query` present.**
   - Keep existing SQL count/limit/offset path for query-less listing.
   - When `query` is non-empty, select lightweight searchable maps (no preloads)
     for the user's matching rows, filter with Unicode-aware `String.downcase` in
     Elixir mirroring previous haystack, compute `total`/`total_pages`/clamped
     `page`, slice page IDs, then load only the page rows with existing preloads
     and preserve order.
   - Avoids SQLite `lower()` limitation without migration/custom NIF and keeps
     rendered/memory payload bounded to one page.
2. **Page canonicalization (Finding 2): `reload_vocab/1` wrapper.**
   - Keep `handle_params/3` as-is (loads with requested page then canonicalizes).
   - Add `reload_vocab/1` used by event/info handlers: capture requested page,
     call `load_vocab`, and if clamped page differs, `push_patch(..., replace: true)`
     to canonical path built from current assigns.
3. **Audio visibility (Finding 3): broadcast + accurate pending check.**
   - Broadcast `WordLookup.broadcast_updated([updated.id])` from
     `GenerateWordAudioWorker.perform/1` only on actual generation success.
   - Add `WordAudio.pending_entry_ids/1` querying `Oban.Job` for
     `GenerateWordAudioWorker` jobs in pending/executing states, returning a
     `MapSet` of entry ids; avoids forever-spinning chips for legacy words with no
     job enqueued (no new TTS jobs enqueued by viewing vocab).
   - `VocabLive.load_vocab` assigns `pending_audio_entry_ids` for current page;
     `vocab_word_card` accepts `audio_pending?` attr and renders chip
     `#vocab-audio-loading-<entry.id>`; broadcast triggers reload and clears chip.

## Dead ends / rejected options

- Custom SQLite Unicode `lower` via `Exqlite`: no NIF API for create_function.
- Translating case variants of search term: incomplete for Unicode.
- Adding a normalized `search_text` column + migration/backfill: heavier schema
  change; deferred unless lightweight Elixir scan proves too slow.
- Enqueueing missing audio for every visible vocab word on page load: would create
  up to 50 TTS jobs per page view on shared CPU / Azure; rejected. Show pending
  state only for jobs actually queued (import/reader flows).

## Open questions
None — all three review findings mapped to tasks; none deferred by user.
