# Scratchpad — Vocab Review by Category

## Request
Plan a feature for Vocab review (`/vocab/review`): select a category to review,
then only receive words from that category.

## Codebase evidence

### Data model (no migration needed)
- `vocab_categories` (owned by user; unique name per user) — `lib/language_app/vocabulary/category.ex`
- `user_word_progress.category_id` is nullable FK, `on_delete: :nilify_all`
  — migration `20261217223636_create_vocab_categories.exs`
- Categories are only created/assigned via mass import today
  (`Vocabulary.import_words/3` with `:category_id` / `:category_name`), and
  `list_categories/1`, `get_category/2` exist.
- `UserWordProgress` changeset does NOT cast `:category_id`; context helpers
  must update it explicitly via `Ecto.Changeset.change/2` if ever needed
  (not needed for this feature).

### Vocabulary context (`lib/language_app/vocabulary.ex`)
- `due_words/2` (line ~478): `status in ["learning","needs_practice"]`,
  `due_at <= now`, ordered by `due_at, id`, preloads
  `[:dictionary_entry, :reference_sentence]`. Options: `:now`, `:limit`.
- `count_due_words/2`: same predicate, plain count. No preload.
- Neither accepts a category filter today.
- `get_user_progress/2` returns a row with `:dictionary_entry, :category,
  :reference_sentence` preloaded (used by requeue loading).

### Review LiveView (`lib/language_app_web/live/flashcards_live.ex`)
- Mount assigns defaults; `handle_params/3` rebuilds all state from URL params.
- `@url_param_keys ~w(mode card revealed completed total again hard good easy requeue)`.
- `handle_params`: `mode`, `ratings`, `completed`, `card`, `requeue`, then
  `due = Vocabulary.due_words(user.id, limit: @session_limit)`,
  `requeued_entries = load_requeued_entries(user.id, requeued_ids)`,
  `resolve_queue(build_session_queue(...))`, canonical redirect via
  `push_patch(review_path(expected), replace: true)`.
- `handle_event("rate", ...)`: updates SRS, advances/requeues, `push_patch`.
- `handle_event("set_mode", ...)`: persists `user_settings.flashcard_mode`, patches.
- `build_review_params/7` builds `mode, completed, total, card, revealed,
  requeue, <ratings>`; `@url_param_keys` normalizes comparisons.
- Template: header, mode selector (`#flashcard-mode`), `cond` block:
  `finished?` summary → `is_nil(current)` empty state → study card.
  Category selector must be visible in both study AND per-category empty state.

### Vocab page (`lib/language_app_web/live/vocab_live.ex`)
- Already has `category_filter` assign (`"all" | "uncategorized" | "<id>"`),
  `normalize_category_filter/1`, `matches_category?/2`, `category_options/1`,
  `Vocabulary.list_categories/1`.
- Due summary card uses global `Vocabulary.count_due_words(user.id)` and
  `#start-review-link` → `~p"/vocab/review"` (no category).

### Tests
- `test/language_app/vocabulary_test.exs` — `describe "due_words/2 and count_due_words/2"`;
  category CRUD/import tests; helpers `insert_progress/3`, `user_fixture/0`,
  `dictionary_entry_fixture/1`.
- `test/language_app_web/live/flashcards_live_test.exs` — rich URL/reload/
  reconnect/requeue/limit coverage using `assert_patch`, reload via
  `live(done_path)`.
- `test/language_app_web/live/vocab_live_test.exs` — imports/category filtering.

## Decisions

1. **Single plan** — one user outcome, changes limited to Vocabulary context +
   FlashcardsLive + (optional) VocabLive entry point. No schema/migration.
2. **Category param format**: `category=all` (default/omitted) |
   `category=uncategorized` | `category=<integer id>`. Reuse the exact
   normalization semantics already used by `vocab_live.ex`'s
   `category_filter` so the two screens agree.
3. **Ownership & canonicalization**: a category id not owned by the user, a
   malformed value, or a deleted category canonicalizes to `all` (omit key).
   `uncategorized` is only kept if the user has at least one uncategorized
   saved word; otherwise canonicalize to `all`. Canonicalization uses the
   existing `canonical_params_match?/2` + `push_patch(replace: true)` path,
   so reload/back-forward always lands on the canonical URL.
4. **Grouping lives in the context**: add category scoping to
   `due_words/2` and `count_due_words/2` (option `:category` with
   `:all | :uncategorized | integer id`) plus `due_category_counts/2`
   returning per-category due counts for the selector. Keep option default
   `:all` so existing callers are untouched.
5. **Changing category starts a fresh session**: selecting a category patches
   only `category` + `mode`, dropping `card/revealed/completed/total/ratings/
   requeue`. Already-rated cards stay saved in SRS; the new category queue
   starts from `completed=0`. Reload for the same category restores counters
   from the URL as today.
6. **Requeue is category-validated**: `requeued` entry ids loaded from the URL
   are filtered to the selected category scope, so a hand-edited URL cannot
   inject out-of-category words into the session.
7. **Selector UI**: chip/segmented control on `/vocab/review` shown when the
   user has ≥1 category (plus `All` and, only when relevant, `Uncategorized`),
   each with its due count; selected chip highlighted (`aria-pressed`). Shown
   above the mode selector and also on the empty state so users can switch
   back to `All` without leaving the page. Hidden entirely for users with no
   categories (preserves current empty state/tests).
8. **Per-category empty state**: if the scoped queue is empty but global due
   count > 0 (or count in scope == 0), show "No words due in <Name>" with a
   `#review-all-categories` link to `/vocab/review?category=all`.
9. **`/vocab` integration**: when a category filter is active, the due summary
   and `#start-review-link` reflect that category (scoped count +
   `?category=<filter>`), so the vocabulary filter and review scope agree.
10. **No Iron Law conflict**: review scope/position remains fully URL-param
    driven through `push_patch/2` + `handle_params/3`; no new client state.

## Out of scope / non-goals
- Creating/renaming/deleting categories on the review screen (still done via
  vocab import).
- Editing a word's category from the vocab list.
- New SRS behavior, new audio, or new study modes.
