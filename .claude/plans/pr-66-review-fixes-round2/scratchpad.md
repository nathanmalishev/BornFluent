# PR #66 Review Fixes — Round 2 Scratchpad

Source: read-only `/skill:phx-review` of the uncommitted round-1 worktree changes
against `.claude/plans/pr-66-review-fixes/plan.md` (HEAD `c80abd02`).
Planning mode: **from review** — findings are the research (Iron Law 7). No
research tracks spawned.

## Concern-track checklist

- [x] Verify ReaderLive subscribes to `"word_definitions"` and lacks a clause for `{:word_lookup_finished, _}`
- [x] Verify disconnected `VocabLive` render computes pending definitions without connected-mount enqueue
- [x] Verify `WordLookup.pending_entry_ids/1` still loads all pending lookup job args globally
- [x] Confirm ReaderLiveTest setup/helpers for regression test placement
- [x] Confirm VocabLive tests can exercise static render path

## Verified evidence

### Finding 1 — BLOCKER: new PubSub event crashes `ReaderLive`
- `WordLookup.broadcast_lookup_finished/1` broadcasts `{:word_lookup_finished, entry_ids}`
  on `"word_definitions"` (`word_lookup.ex:57-61`).
- `ReaderLive` subscribes to that topic (`reader_live.ex:238`) and has only one
  `handle_info` clause: `{:word_definitions_updated, entry_ids}` (`reader_live.ex:677`).
  No catch-all exists, so `{:word_lookup_finished, _}` raises `FunctionClauseError`.
- Only subscribers to `"word_definitions"` are `ReaderLive` and `VocabLive`.
- `ReaderLiveTest` already aliases `WordLookup` and `LookupWordDefinitionsWorker`
  and has story fixtures (`basic_story/1`) for a mounted-reader regression test.

### Finding 2 — SUGGESTION: disconnected render can flash "Definition unavailable"
- `VocabLive.mount/3` calls `WordLookup.enqueue_for_user/1` only when
  `connected?(socket)` (`vocab_live.ex:48-53`).
- `load_vocab/2` computes pending definitions strictly from
  `WordLookup.pending_entry_ids/1` (`vocab_live.ex:506-516`), so the first
  disconnected/static render sees no job for eligible missing entries and passes
  `definition_pending? = false`, rendering `"Definition unavailable"`
  (`vocab_components.ex:68-75`).
- `VocabComponents` has no other callers (`vocab_word_card` only used by VocabLive).

### Finding 3 — SUGGESTION: lookup pending query loads all users' job args
- `WordLookup.pending_entry_ids/1` selects `j.args` for every pending
  `LookupWordDefinitionsWorker` job and filters by requested ids in Elixir
  (`word_lookup.ex:76-90`), mirroring the scalability issue fixed for
  `WordAudio` in round 1.
- SQLite JSON1 (`json_extract`/`json_each`) is confirmed available in the test DB
  from round-1 `WordAudio.pending_entry_ids/1`.

## Decisions

- **Event isolation:** move `{:word_lookup_finished, entry_ids}` to a dedicated
  `"word_lookup_status"` PubSub topic (`WordLookup.subscribe_lookup_status/0`).
  Keep definition updates on `"word_definitions"` so `ReaderLive` is untouched and
  future subscribers cannot accidentally crash on status events. `VocabLive`
  subscribes to both topics.
- **Static render pending state:** in `load_vocab/2`, when the socket is not
  connected, treat missing-definition entries with `WordLookup.lookup_eligible?/1`
  as pending in addition to active Oban jobs. Connected renders keep the strict
  Oban-pending state so unresolved/discarded jobs transition to unavailable.
- **Lookup pending DB filter:** restrict `Oban.Job` rows in SQL using SQLite
  `json_each(j.args, '$.entry_ids')` matched against a JSON array of requested
  integer ids; keep the Elixir `parse_id/1` guard for malformed/non-numeric args
  and exact result semantics.

## Dead ends / notes

- Do not simply add a no-op `handle_info` to `ReaderLive` as the only mitigation:
  it leaves a cross-screen coupling on the definitions topic; dedicated topic is
  preferred and testable.
- Do not change `@pending_job_states`, `lookup_eligible?/1`, definition-update
  broadcasts, or any speech/voice behavior.
- PR replies/resolution and git commit/push remain out of scope.
