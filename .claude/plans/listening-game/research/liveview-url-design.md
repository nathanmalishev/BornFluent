# LiveView and URL state design

Proposed route: `/vocab/listen` (authenticated `live_session :require_authenticated_user`, module `LanguageAppWeb.ListeningGameLive`, action `:index`, `active_nav={:vocab}`), with an entry card on `/vocab` (id `listening-game-link`) matching `#tone-guess-link`.

URL parameters (all canonicalized through `handle_params/3` + `push_patch/2`):
- `level`: optional integer `1..9`; omitted means all published HSK levels.
- `seed`: positive integer session seed; omitted on setup screen, generated on start.
- `q`: non-negative current round index (0-based; `q >= total` renders summary).
- `picked`: chosen option id (target sentence id) for the current question, omitted when unanswered.
- `c`: correct count (clamped to `0..answered_count`).

Setup: no `seed` means setup screen with HSK level buttons `all`, `1..9` (or setup path); choosing a level creates `?seed=...&q=0&level=...`. Unknown/invalid params canonicalize with `replace: true`; invalid `picked` for the current round is ignored/dropped; out-of-range `q` clamps/summary.

Round state is reconstructed deterministically from `(seed, level, q)` by `LanguageApp.Library.ListeningRounds.list_rounds/1`; current round's target audio is resolved server-side from `Library.get_sentence_audio/1` + `Storage.signed_get_url/1`, with `zh_text` as speech fallback. Answer event stores `picked` and updates `c` in URL while staying on `q`; `next` increments `q` and clears `picked`; `restart` generates a fresh seed; `change_level` returns to setup. This matches the project Iron Law that resumable UI state round-trips through URL params, restoring after reload/reconnect/back-forward.

No database persistence, Ecto migration, schema change, or Oban job in v1. Score is session-only and URL-backed.
