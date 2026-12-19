# Mini-plan 03 — Practice data model and context

**Goal:** persistence + queries for practice attempts, per-syllable results, and cached reference assets; no live external calls.
**Depends on:** 01 (result shape), 02 (policy shape). **Blocks:** 04, 05, 07.
**Status:** COMPLETED. **Evidence:** `research/03-repo-surface.md`, `research/05-testing-verification.md`.

## Tasks

- [x] `[ecto]` Generate migration with `mix ecto.gen.migration create_practice_tables`; create: — `priv/repo/migrations/20261218060047_create_practice_tables.exs` creates all three tables, FKs (user delete_all; target/sentence nilify_all), JSON text columns, indexes and unique indexes.
  - `practice_attempts`: `user_id` FK delete_all; `kind` string (`"word"|"sentence"`); `dictionary_entry_id` nullable FK; `sentence_id` nullable FK; `text`, `pinyin`, `task`; `provider` default `"toneperfect"`; `provider_request_id`, `model_version`, `engine_route`, `idempotency_key`, `is_test` bool default false, `assessable` bool, `reason`, `warnings` JSON, `scores` JSON (overall/pronunciation/initial/final/tone/fluency/integrity), `duration_ms`, `credits`, `latency_ms`, `raw_result` JSON, `actual_contour` JSON nullable; timestamps; indexes `(user_id, inserted_at)`, `(kind, dictionary_entry_id)`, `(kind, sentence_id)`.
  - `practice_syllable_results`: `attempt_id` FK delete_all; `index`; `hanzi`; `citation_pinyin`; `surface_pinyin`; `expected_tone` int; `heard_tone` int nullable; `accept_set` JSON; `rule_fired`; `tone_score`; `tone_decision`; `tone_confidence`; `alternatives` JSON; `initial_expected/heard/score/decision`; `final_expected/heard/score/decision`; `policy_outcome`; `start_ms`, `end_ms`; unique index `(attempt_id, index)`.
  - `practice_reference_contours`: `target_kind` (`"word"|"sentence"`), `target_key` (e.g. `"dictionary_entry:123"` / `"sentence:456"`), `text`, `pinyin_numeric`, `voice`, `audio_storage_key`, `duration_ms`, `syllables` JSON, `contour` JSON nullable; timestamps; unique index `(target_kind, target_key)`. — all columns/defaults/indexes implemented.
- [x] `[ecto]` Schemas `LanguageApp.Practice.Attempt`, `SyllableResult`, `ReferenceContour` with changesets; JSON fields typed via `LanguageApp.Ecto.JSON` (SQLite text JSON); associations; `attempt_id`/user scoping set programmatically (not cast from external params). — `Attempt.create_changeset/2` + `finish_changeset/3`; `SyllableResult.changeset/2` with outcome validation; `ReferenceContour.changeset/2`; JSON maps load with string keys; ids excluded from cast (tested).
- [x] `[elixir]` `LanguageApp.Practice` context:
  - `list_practice_words(level, opts \\ [])` → `dictionary_entries` by `hsk_level` (order by frequency rank/id, configurable limit default 20; allow `category_id`/`needs_practice` later); `get_practice_word(id)`.
  - `list_practice_sentences(level, opts \\ [])` → sentences joined to chapters/stories where `stories.status == "published"` and `stories.source != "custom"`, `stories.hsk_level` filter, preloaded/selected with story/chapter context + sentence audio key + tokens; limit default 20; `get_practice_sentence(id)` enforcing published story.
  - `get_reference_contour(kind, target_key)` + `upsert_reference_contour/1`; `ensure_target_syllables(kind, target)` computing/reading canonical syllable targets from content (via `Practice.Pinyin`/`Sandhi`; cache in reference contour row if absent? keep pure helper for v1 and persist via 07).
  - `start_attempt(user_id, kind, target, attrs)` creates attempt row + idempotency key (UUID) + pending state; `finish_attempt(attempt, normalized_result, policy_result, meta)` in `Repo.transaction` updates attempt (scores/raw/engine/credits/latency/etc.) and inserts syllable results; `list_attempts(user_id, opts \\ [])`, `get_attempt(user_id, id)`; `assessment_enabled?/0` (key/config check).
  - `resolve_item_audio(kind, target)` helper using `Storage.signed_get_url/2` for sentence `audio_url` / word reference contour `audio_storage_key` (returns nil if none). — all context functions implemented: words/sentences queries with level/limit/published-only + preloads, contours upsert/get, read-only `ensure_target_syllables` (cached contour or Pinyin+Sandhi from content; sentence token spans with whole-text fallback), `start_attempt`, transactional `finish_attempt` (attempt + ordered syllable results), scoped `get_attempt`/`list_attempts`, `resolve_item_audio`, `assessment_enabled?`.
- [x] `[elixir]` Tests `test/language_app/practice_test.exs`: migration round-trip/JSON fields; word/sentence listing filters (only published/non-custom sentences; HSK level; limit); `start_attempt`/`finish_attempt` inserts attempt + syllable results atomically; get/list attempts scoped by user; reference contour upsert; unauthorised/inaccessible target returns nil/error. — 15 tests pass covering changeset scoping, JSON round-trip, atomic rollback on duplicate syllable index, word/sentence filters/preloads/limits, contour upsert, cached/computed target syllables (word + sentence tokens/fallback), audio signing, assessment availability.

## Code pattern
```elixir
def finish_attempt(attempt, result, policy, meta) do
  Repo.transaction(fn ->
    attempt = attempt |> Attempt.finish_changeset(result, meta) |> Repo.update!()
    Enum.each(policy.syllables, fn s ->
      Repo.insert!(SyllableResult.changeset(%SyllableResult{attempt_id: attempt.id}, s))
    end)
    attempt
  end)
end
```

## Acceptance / verification
- `mix compile --warnings-as-errors`
- `mix format --check-formatted`
- `mix test test/language_app/practice_test.exs`

## Notes / risks
- SQLite adapter: keep transactions short; no concurrent writes from F0/JS; JSON via `LanguageApp.Ecto.JSON`.
- Don't duplicate content tables; practice references existing `dictionary_entries`/`sentences`/`tokens`; reference contour table is an asset cache only.
- No raw audio stored in DB/storage in v1.
