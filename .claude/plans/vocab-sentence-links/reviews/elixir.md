# Elixir Review: vocab-sentence-links (manifest order preservation)

**Verdict: PASS WITH WARNINGS**

No correctness bugs found in the order-preservation change; two real edge cases
in `upsert_story/3` and stale doc numbers should be fixed before merge.

## Contract verification (read-only checks I ran)

- `priv/repo/seed_data/stories.json`: 156 stories, 310 chapters, 2,400 sentences,
  max chapter ID `15603`, max sentence ID `15603006` — matches the new
  `docs/MOBILE_API.md:752-753` ranges and `docs/CONTENT.md:32` counts
  (79 authored + 77 generated, per-level 37/48/38/14/4/3/4/4/4).
- The first 123 zh and first 9 ru slugs in the committed manifests are
  **byte-identical** to the shipped mobile bundles
  (`language_device/app/public/content/catalog.json`, `.../ru/catalog.json`),
  and chapter/sentence text arrays for those prefixes match exactly (0 diffs).
  All four regression anchors resolve as asserted (`3701001`, `4101001`,
  `10202004`, `12102004`).
- `upsert_story/3` in `AuthoredImporter` and `SeedGenerator` preserves the
  previous match semantics (`["slug"]` / `["slug", "hsk_level"]`), and both
  `generate/1` flows only append new records at the end; `SeedManifest.save!/2`
  no longer reorders. No other repo code calls the removed `sort_stories/1`.

## Critical Issues

None.

## Warnings

1. **`lib/language_app/content/seed_manifest.ex:147-158` — `upsert_story/3`
   matches with raw `==` equality where the replaced code normalized types.**
   Old `SeedGenerator.replace_story` compared
   `story_int(existing, "hsk_level") == story_int(record, "hsk_level")`.
   New code compares `story_get(existing, key) == story_get(story, key)`, so a
   manifest entry with `"hsk_level": "2"` (hand-edited JSON or any exporter that
   stringifies) will **not** match an integer `2` from `Pipeline.generate_story`,
   and the story is silently appended as a duplicate slug at the end of the
   manifest instead of replaced in place. That breaks the exact invariant this
   PR introduces (duplicate slug → two mobile IDs, and the DB `cover_image_url`
   mapping in `ContentIds` `Map.put_new` keeps the first while a future
   `restore_missing!/2` sees the duplicate). Today all 156 zh + 19 ru entries are
   integer `hsk_level`, so this is latent, not triggered.
   ```elixir
   # Current
   Enum.all?(match_keys, fn key -> story_get(existing, key) == story_get(story, key) end)

   # Suggested: normalize the numeric key(s) the callers actually match on
   defp match_value(story, "hsk_level"), do: story_int(story, "hsk_level", nil)
   defp match_value(story, key), do: story_get(story, key)
   ```

2. **`lib/language_app/content/seed_manifest.ex:147-158` — `:match` is
   unvalidated; `match: []` matches the first story and overwrites it.**
   `Enum.all?([], _)` is `true`, so `upsert_story(stories, story, match: [])`
   replaces `hd(stories)` silently. Same for a key that is absent from both
   records (`nil == nil` → first story replaced). Given this function now guards
   an append-only contract, fail loudly:
   ```elixir
   match_keys = Keyword.get(opts, :match, ["slug"])
   if match_keys == [], do: raise(ArgumentError, "upsert_story requires at least one match key")
   ```

3. **`lib/language_app/content/seed_manifest.ex:147-158` — only the first
   duplicate is replaced; the old code removed all matches.**
   `AuthoredImporter.replace_story` previously did
   `Enum.reject(stories, slug == ...)` before appending, so a manifest that
   already had two entries for the same slug was cleaned up on re-import. Now
   both entries survive (the first is replaced in place). Verified the current
   manifests have no duplicate slugs, so this is defensive only — but replacing
   matching in place *and* dropping any later duplicates would be strictly safer
   for an append-only contract:
   ```elixir
   case index do
     nil -> stories ++ [story]
     index ->
       stories
       |> List.replace_at(index, story)
       |> Enum.with_index()
       |> Enum.reject(fn {s, i} -> i != index and same_match?(s, story, match_keys) end)
       |> Enum.map(&elem(&1, 0))
   end
   ```

4. **`docs/MOBILE_API.md:61, 719, 1361` — still say "123 stories", contradicting
   the ranges this diff just added at `:743-753` (`stories 1..156`,
   `max = 15,603,006`).** Line 719 is *immediately above* the updated block
   (`:743-753`), so the same document now claims both 123 and 1..156. Update
   those three mentions to 156 (and note Russian 19 at least once).

## Suggestions

1. **`lib/language_app/content/seed_manifest.ex:126-131` — `Map.put("stories",
   Map.get(manifest, "stories", []))` is a no-op** (the value is already in the
   map) and `Map.get(manifest, "stories", [])` is repeated three times.
   Bind once for clarity:
   ```elixir
   stories = Map.get(manifest, "stories", [])
   manifest = manifest |> Map.put(...) |> Map.put("stories", stories) |> Map.put("story_count", length(stories)) |> Map.put("stories_by_level", count_by_level(stories))
   ```

2. **`lib/language_app/content/seed_manifest.ex:139-146` — `@doc` of
   `upsert_story/3` should state the first-match and nil-key semantics** (it
   currently says "matched by the keys in `:match`", which reads as all matches).

3. **`lib/language_app/content/seed_manifest.ex:147` — `@spec` types `opts` as
   `keyword()` but the only supported key is `:match`**; harmless, but a short
   `@spec upsert_story([map()], map(), [match: [String.t()]]) :: [map()]` would
   make the contract explicit.

4. **`test/fixtures/legacy_mobile_story_order.json` is untracked** (`?? test/fixtures/`).
   `ContentIdsTest` (`content_ids_test.exs:523`) reads it via `File.cwd!()`, so
   the new regression guard fails on any cwd other than the project root and
   breaks entirely if the directory is not committed. Prefer
   `Path.join(__DIR__, "../../fixtures/legacy_mobile_story_order.json")` and make
   sure the fixture is `git add`ed.

## Iron Law check

- "Every behavior change must ship with tests": satisfied — `seed_manifest_test`
  (save order + `upsert_story`), `content_tasks_test` (generation appends),
  `content_ids_test` (legacy prefix + anchors + DB→mobile mapping),
  `story_linker_test` (end-to-end `MobileJSON.word_progress` IDs).
- LiveView/URL law and the word-audio voice law: not touched by this diff.
- No source/test modifications were made by this review (read-only).
