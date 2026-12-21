# Vocab Review — Select a Category to Review Plan

Depth: standard (Ecto query filtering + URL-driven LiveView state + tests)
Split decision: single plan — one outcome: the learner can choose a vocabulary
category on `/vocab/review` and the session queue contains only due words in
that category.
Research evidence: `.claude/plans/vocab-review-by-category/scratchpad.md`

## System map (breadboard)

- **Vocabulary context** (`lib/language_app/vocabulary.ex`)
  - `due_words/2`, `count_due_words/2` select due `learning`/`needs_practice`
    rows; no category filter today.
  - Categories: `list_categories/1`, `get_category/2`; `user_word_progress.category_id`
    nullable FK (`:nilify_all`). No migration needed.
- **Review LiveView** (`lib/language_app_web/live/flashcards_live.ex`)
  - `handle_params/3` rebuilds queue/counters from URL params
    (`mode card revealed completed total again hard good easy requeue`).
  - `due = Vocabulary.due_words(user.id, limit: 50)` → requeued entries →
    `resolve_queue/3` → current card.
  - `push_patch(review_path(params))` on reveal / rate / mode; canonical
    redirect when params differ.
  - Template has mode selector, study card, finished summary, empty state.
- **Vocab page** (`lib/language_app_web/live/vocab_live.ex`)
  - Already has `category_filter` (`"all" | "uncategorized" | "<id>"`) and the
    global due summary → `#start-review-link` to `/vocab/review`.
- **Tests**
  - `test/language_app/vocabulary_test.exs` — context due-word/category tests.
  - `test/language_app_web/live/flashcards_live_test.exs` — URL/reload/
    requeue/session-limit tests.
  - `test/language_app_web/live/vocab_live_test.exs` — category filter/import.

## Decisions

1. URL param `category`: `all` (default/omitted) | `uncategorized` | numeric
   category id owned by the user. Invalid/foreign/deleted ids canonicalize to
   `all`; `uncategorized` canonicalizes to `all` when the user has no
   uncategorized saved words.
2. Context gains category scoping via `:category` option:
   `:all | :uncategorized | integer id`, default `:all`.
3. Selecting a category resets the review session counters/requeue (patches
   only `category` + `mode`); reload with the same category restores progress
   from the URL exactly as today.
4. Requeued entry ids from the URL are filtered to the selected category.
5. Selector hidden for users with no categories; otherwise visible on both the
   study view and the per-category empty state.
6. `/vocab` active category filter passes through to the review link and the
   due summary count.
7. No schema changes, no SRS/audio changes.

---

## Phase 1 — Category-scoped due queries `[ecto]`

- [x] **P1-T1 Add `:category` scoping to `due_words/2` and `count_due_words/2`** `[ecto]` — Added `filter_due_category/2` (`:all`/nil, `:uncategorized`, int/string id, invalid→none), wired into both due queries before `:limit`; tests cover scopes, limit-in-category, foreign/bogus ids.
  - Files: `lib/language_app/vocabulary.ex`, `test/language_app/vocabulary_test.exs`
  - Add a shared private query helper (e.g. `filter_due_category(query, category)`)
    and normalize the option:
    - absent / `:all` / `"all"` / `nil` → no filter
    - `:uncategorized` / `"uncategorized"` → `is_nil(p.category_id)`
    - integer id (and numeric string) → `p.category_id == ^id`
  - Apply it in `due_words/2` and `count_due_words/2` **before** `:limit` in
    `due_words/2` so the 50-word session cap applies to the category queue.
    Filtering must compose with the existing user/status/due_at predicate and
    preloads.
  - Keep existing behavior when `:category` is omitted (all callers unchanged).
  - Add tests in the `due_words/2 and count_due_words/2` describe block using
    `insert_progress/3` + `Vocabulary.create_category/2`:
    - due words in categories A and B plus uncategorized; `category: a.id`
      returns only A ordered by `due_at`, `category: :uncategorized` returns
      only nil-category rows, default/`:all` returns everything.
    - `limit: 1` with category filter returns the earliest due word *in that
      category*, not the earliest overall.
    - `count_due_words(user.id, category: ...)` matches each scope.
    - malformed/non-owned/nonexistent category id returns `[]` (context does not
      leak other users' words; LiveView canonicalizes to `all`).
  - Verify: `mix test test/language_app/vocabulary_test.exs`, `mix format --check-formatted`.

- [x] **P1-T2 Add `due_category_counts/2` for selector badges** `[ecto]` — Added grouped `due_category_counts/2` (`%{all, uncategorized, categories}`) plus `has_uncategorized_words?/1`; tests cover mixed/foreign/future rows and presence helper.
  - Files: `lib/language_app/vocabulary.ex`, `test/language_app/vocabulary_test.exs`
  - Add `due_category_counts(user_id, opts \\ [])` returning
    `%{all: n, uncategorized: n, categories: %{category_id => n}}` from a
    single grouped query with the same status/due predicate (accepts `:now`).
  - Used by the review selector so it can show due counts per category without
    N queries; keep the shape explicit and documented.
  - Tests: mixed due/future/known/uncategorized rows across two categories and
    another user's rows; assert totals and per-category counts ignore non-due
    and foreign rows; empty state returns zeros.
  - Verify: `mix test test/language_app/vocabulary_test.exs`.

---

## Phase 2 — Category picker and scoped session in review `[liveview]`

- [x] **P2-T1 Make `category` a first-class canonical URL param in `FlashcardsLive`** `[liveview]` — Added `category` to URL params/canonicalization (foreign/invalid/stale → omitted; uncategorized only when applicable), scoped due queue + requeue filtering, `set_category` resets session (fresh counters, total = scoped due count), tests cover scoping, canonicalization, requeue filtering, reload restore, 50-limit.
  - Files: `lib/language_app_web/live/flashcards_live.ex`,
    `test/language_app_web/live/flashcards_live_test.exs`
  - Add `"category"` to `@url_param_keys` and thread it through
    `build_review_params/7` → `review_path/1`, `review_params/2`,
    `canonical_params_match?/2`, and `handle_params/3`.
  - In `handle_params/3`:
    - normalize `params["category"]` against `Vocabulary.list_categories(user.id)`
      and whether uncategorized saved words exist;
    - keep the canonical value in assigns (`:category`, plus resolved
      `:selected_category` struct or nil, `:category_label`);
    - pass `category: scope` into `Vocabulary.due_words/3`;
    - filter `load_requeued_entries/2` results to the scope (reject entries not
      matching `:uncategorized`/category id);
    - keep `canonical_params_match?` redirect so invalid/foreign ids or
      `uncategorized` with no uncategorized words replace the URL with the
      canonical form (omit `category` when `"all"`).
  - Add `"set_category"` event: validate against the user's categories, ignore
    unknown values, no-op when unchanged; otherwise `push_patch` to
    `review_path` with only `"mode"` + `"category"` (fresh session: drop
    `card`, `revealed`, `completed`, `total`, rating counts, `requeue`).
  - Tests:
    - due words in Food and Travel; `/vocab/review?category=<food.id>` shows
      only Food cards and progress "0 of 1".
    - `category=uncategorized` reviews only nil-category due words.
    - foreign/other-user category id, nonexistent id, and malformed value
      canonicalize to no `category` param and global queue (assert_patch +
      reload of patched path).
    - starting a scoped session, revealing/rating, then reloading same URL
      restores card/revealed/counters restricted to the category (Iron Law:
      reload/reconnect restoration).
    - hand-edited URL with `requeue=<out-of-scope entry id>&category=<food.id>`
      does not include the out-of-scope word in the queue.
    - 50-word limit still applies within the selected category.
  - Verify: `mix test test/language_app_web/live/flashcards_live_test.exs`.

- [x] **P2-T2 Render the category selector and scoped empty state** `[liveview]` — Added `#flashcard-category-picker` chips with due counts (above cond so visible on study/empty/summary), header `#flashcard-category-label`, scoped empty copy + `#review-all-categories`; hidden when no categories. Tests cover picker/counts/aria, mid-session switch, scoped empty state, no-category hide.
  - Files: `lib/language_app_web/live/flashcards_live.ex`,
    `test/language_app_web/live/flashcards_live_test.exs`
  - Assign selector data in `handle_params` from `list_categories/1` +
    `due_category_counts/2`: `:category_options` (each `%{id, label, count}`,
    starting with `%{id: "all", label: "All categories", count: ...}` and
    including `%{id: "uncategorized"}` only when uncategorized saved words
    exist), `:has_category_picker?` (true only when ≥1 user category exists).
  - Template: render a horizontal chip group `#flashcard-category-picker`
    (buttons `#flashcard-category-<id|all|uncategorized>`, `phx-click="set_category"`,
    `phx-value-category=...`, `aria-pressed`, due-count badge) above
    `#flashcard-mode` when `@has_category_picker?`; also render it in the
    per-category empty state. Show the active category label in the study
    header/progress area (e.g. `#flashcard-category-label "Food"`) when scoped.
  - Empty state branch: when `is_nil(@current)` and scoped and
    `@category_options` has an `all` entry with count > 0, show
    `#flashcard-empty` copy "No words due in <Label>" plus
    `#review-all-categories` link to `~p"/vocab/review"` (or
    `?category=all`), keeping the existing back/read links. When the user has
    no categories, existing empty state/tests remain byte-compatible in
    behavior.
  - Do not render the selector when a session is finished (`@finished?`) unless
    desired — keep finished summary as-is to avoid disturbing summary tests.
  - Tests:
    - with categories, `#flashcard-category-picker` and per-category chips
      with due counts render; clicking a chip patches to `category=<id>` with
      no session counters and restricts the card shown.
    - changing category mid-session (after a reveal/rating) emits a patch
      without `card/completed/total/good/...`.
    - a category with zero due words shows the scoped empty state and
      `#review-all-categories` restores the full due queue.
    - users with no categories see no picker and existing empty state.
    - selector is hidden when the user has categories but no due words? —
      keep it visible on the empty state so unreviewed categories can be
      chosen.
  - Verify: `mix test test/language_app_web/live/flashcards_live_test.exs`.

---

## Phase 3 — Vocab page entry point `[liveview]`

- [x] **P3-T1 Carry the active category filter from `/vocab` into review** `[liveview]` — Scoped `#due-count` via `due_count_for/2` and `#start-review-link` via `review_path/1` (omits category for all); test covers all/food/uncategorized hrefs and counts.
  - Files: `lib/language_app_web/live/vocab_live.ex`,
    `test/language_app_web/live/vocab_live_test.exs`
  - When `@category_filter` is not `"all"`, compute the due summary count with
    `Vocabulary.count_due_words(user.id, category: scope)` and point
    `#start-review-link` at `/vocab/review?category=<filter>` (omit the param
    for `"all"`). Keep the label/copy consistent with the scoped count
    ("Due today" in that category).
  - Tests: with a category filter selected, `#due-count` reflects only that
    category's due words and `#start-review-link[href]` carries the category
    param (including `uncategorized`); with `"all"` it remains
    `/vocab/review`.
  - Verify: `mix test test/language_app_web/live/vocab_live_test.exs`.

---

## Phase 4 — Verification `[verify]`

- [x] **P4-T1 Run focused tests and `mix precommit`** `[verify]` — Focused suite (vocabulary, flashcards, vocab, e2e) 87 tests 0 failures; full `mix precommit` 955 tests, 0 failures (1 excluded live_r2).
  - Run `mix test test/language_app/vocabulary_test.exs test/language_app_web/live/flashcards_live_test.exs test/language_app_web/live/vocab_live_test.exs`, then `mix precommit` (format, compile warnings-as-errors, full suite) and fix any issues.
  - Confirm no migration or seed changes were introduced.

---

## Risks / Notes

- **Session semantics on category switch**: changing category intentionally
  resets the visible session counters; words already rated remain scheduled in
  SRS. Reloading the same category URL must restore counters — tests cover both.
- **Category ownership**: URL params are user-controlled; never trust an id
  without checking `Vocabulary.get_category(user_id, id)` and canonicalize
  non-owned ids to `all` rather than erroring.
- **Uncategorized drift**: rows can lose a category if a category is deleted
  (`:nilify_all`); canonicalizing `uncategorized` to `all` when no such rows
  exist keeps URLs clean.
- **Test brittleness**: existing flashcard tests assert exact URLs/params;
  `category` must be omitted (not `category=all`) from canonical URLs so
  those assertions stay green.
