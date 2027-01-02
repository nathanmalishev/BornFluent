# PR #66 Review Fixes — Scratchpad

Source: `/skill:phx-pr-review` read-only triage of `nathanmalishev/BornFluent#66`
(3 unresolved inline threads + 1 non-resolvable review-summary finding).
Planning mode: **from review** — findings are the research (Iron Law 7).
No research tracks spawned; current-code verification done read-only.

## Concern-track checklist

- [x] Verify finding 1 (definition pending predicate) against current code
- [x] Verify finding 2 (skipped word-audio notifier) against current code
- [x] Verify finding 3 (pending audio job query) against current code
- [x] Verify review-summary finding (tag editor page drift) against current code
- [x] Verify earlier review-summary findings (search Unicode / JSON, reload canonicalization) are already addressed

## Verified evidence

### Finding 1 — `PRRT_kwDOWW0Hzs7LGa_J` (valid)
- `VocabComponents.definition_pending?/1` (`vocab_components.ex:242`) and
  `VocabLive` banner count (`vocab_live.ex:470-471`) use
  `WordLookup.lookup_eligible?/1`.
- `lookup_eligible?/1` only checks missing definition + attempts < 5
  (`word_lookup.ex:68-72`). Unresolved/failed lookups remain eligible.
- `WordLookup` broadcasts only when definitions are updated
  (`word_lookup.ex:197-210, 311`).
- `LookupWordDefinitionsWorker` args: `%{"entry_ids" => [ids], "batch_key" => ...}`
  (string keys, integer ids), queue `:content`, `max_attempts: 3`.

### Finding 2 — `PRRT_kwDOWW0Hzs7LHLsJ` (valid)
- `WordAudioJobNotifier.handle_event/4` wraps broadcast in `unless skipped?(meta)`
  (`word_audio_job_notifier.ex:32-43`).
- Skipped job (`generate_word_audio_worker.ex:33-35`) is still a pending → completed
  transition; `VocabLive` clears pending chips only on reload triggered by PubSub.
- `WordAudio` has no PubSub topic/subscribe helpers today.

### Finding 3 — `PRRT_kwDOWW0Hzs7LHLsK` (valid)
- `WordAudio.pending_entry_ids/1` (`word_audio.ex:359-383`) loads `j.args` for every
  pending job for `GenerateWordAudioWorker` across all users, then filters by
  requested ids in Elixir.

### Finding 4 — review-summary "Keep the edited word visible after a tag change" (valid)
- Both `toggle_word_tag` (`vocab_live.ex:195-218`) and `create_tag_for_word`
  (`vocab_live.ex:220-270`) call `reload_vocab/1`, which reloads the current page.
- Tag mutations touch `updated_at` (`vocabulary.ex:420,443-449`); ordering is
  `desc: updated_at, desc: id`. Word on page 2 can move to page 1 and disappear
  with its open tag editor.
- `edit_tags` is already URL-driven (`handle_params/3`, `push_vocab`, canonical path);
  fix must keep it in the patched URL.

### Already-addressed earlier summary findings (no task needed)
- Unicode-aware search: `vocabulary.ex:1024-1110` uses `String.downcase/1` and
  formatted definition text (not serialized JSON).
- Clamped page canonicalization: `reload_vocab/1` patches canonical path when the
  page clamps (`vocab_live.ex:397-408`).

## Decisions

- **Definition pending state** = active `LookupWordDefinitionsWorker` Oban job
  covering the entry id, queried per displayed page (mirrors `WordAudio.pending_entry_ids/1`).
  Keep `lookup_eligible?/1` unchanged for scheduling/eligibility.
- **Unresolved/failed notification** = dedicated Oban telemetry notifier for
  `LookupWordDefinitionsWorker` that broadcasts a lookup-status event on
  `WordLookup`'s PubSub topic; `VocabLive` reloads on it. Reload re-queries actual
  pending Oban state, so retryable failures keep the loading state and
  succeeded-unresolved/discarded jobs transition to unavailable state.
- **Unavailable state** = when not pending and definition is still missing, show
  "Definition unavailable" (no new retry UI/endpoint; avoids scope creep).
- **Skipped word-audio completion** = broadcast pending-status refresh only, do not
  emit definition-update broadcast. Add `WordAudio.subscribe/0` +
  `WordAudio.broadcast_pending_changed/1` on a dedicated `"word_audio"` PubSub topic;
  `VocabLive` subscribes in mounted/connected and reloads on
  `{:word_audio_pending_changed, _}`.
- **DB-level pending audio filter** = SQLite `json_extract(j.args, '$.dictionary_entry_id')`
  cast to integer restricted to requested ids, keeping the Elixir parser guard for
  malformed/non-numeric-string args. Verify SQLite JSON1 support in test; fall back
  to a shared SQL fragment if needed.
- **Tag editor page preservation** = compute the edited word's page under active
  filters after mutation; if still matching, patch to that page while preserving
  `edit_tags` (via `push_vocab/2` so `handle_params/3` stays canonical). If no
  longer matching filters, keep existing reload behavior.

## Dead ends / notes

- Do not reuse `{:word_definitions_updated, _}` for skipped audio jobs or failed
  lookups; it conflates definition mutation with status refresh.
- Do not change `WordAudio` speech/voice behavior (Iron Law: default female voice).
- No GitHub posting/resolution/commit/push is part of this plan.
