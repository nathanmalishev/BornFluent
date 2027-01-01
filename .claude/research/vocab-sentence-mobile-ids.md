# Vocab words linked to unrelated story sentences (mobile content-ID drift)

**Status:** backend root cause fixed; mobile app content refresh documented below.
**Reported:** flashcards for `回来` (huílái) and `过` (guò) showed unrelated
"From the story" sentences (`老人没有停下，继续寻找…`; `今天天气真热！`) in the
mobile app.

## Root cause

The backend and the mobile app agreed on the *formula* for seed content IDs,
but not on the *manifest order* the formula depends on:

- Mobile IDs are positional: story = 1-based index in
  `priv/repo/seed_data/stories.json`, chapter = `story * 100 + chapter_index + 1`,
  sentence = `chapter * 1000 + sentence_index + 1`.
- The mobile app ships a bundled snapshot (`language_device/content/stories.json`
  → `app/public/content/catalog.json`, 123 Chinese stories / 9 Russian stories).
- `SeedManifest.save!/2` used to sort stories by `hsk_level` then `slug`, and
  `SeedGenerator`/`AuthoredImporter.replace_story` did the same. Adding 33
  coverage-targeted stories in commit `6db69ffc` inserted them *in the middle*
  of the Chinese manifest, shifting 97 existing stories (Russian likewise grew
  from 9 to 19 and shifted old stories).
- The server still mapped its DB rows to mobile IDs using the new manifest
  order. The shipped app decoded those IDs with its older bundled catalog, so
  the same numeric sentence ID pointed at a different story's sentence.

Concrete evidence for the screenshots:

| Word | Backend DB sentence (correct) | Old MANIFEST index / mobile ID (before fix) | Shipped app's same ID resolves to |
|---|---|---|---|
| `过` | `李君，你去过上海吗？` (authored-hsk2-04) | story 41 → `4101001` | old story 41 `今天天气真热！` → `4101001` `今天天气真热！` |
| `回来` | `你回来了！快坐下，饭马上就好。` (hsk3-7) | story 121 → `12102004` | old story 121 `旧书店里的信` (HSK 9) → `12102004` `老人没有停下，继续寻找…` |

`StoryLinker` itself picked the correct DB sentence containing the word; the
corruption happened only in the DB → mobile ID translation (and symmetrically
for inbound mobile reader `referenceSentenceId` values during the drift).

## Backend fix (in this repo)

1. `SeedManifest.save!/2` no longer sorts stories; it preserves array order.
2. `SeedManifest.upsert_story/3` replaces an existing story *in place* (matched
   by `slug` / `hsk_level`) and appends genuinely new stories at the end.
   `SeedGenerator` and `AuthoredImporter` use it instead of re-sorting.
3. Restored the legacy order at the front of both manifests (first 123 `zh`
   slugs, first 9 `ru` slugs) and appended the new stories after them, so old
   mobile IDs resolve to their original stories/sentences again. Shipped apps
   now show the correct sentence for all legacy stories; new stories (IDs
   `124..156` zh, `10..19` ru) are simply not in the old snapshot, so the app
   hides the sentence card instead of showing a wrong one.
4. Regression tests:
   - `test/fixtures/legacy_mobile_story_order.json` pins the legacy prefix;
     `test/language_app/mobile_api/content_ids_test.exs` asserts the manifest
     prefix, exact anchor mobile IDs (`3701001`, `4101001`, `10202004`,
     `12102004`), Russian prefix, and DB→mobile sentence mapping.
   - `test/language_app/vocabulary/story_linker_test.exs` links `过` and `回来`
     end-to-end and asserts `MobileJSON.word_progress/1` emits `3701001` and
     `10202004`.
   - `seed_manifest_test.exs` and `content_tasks_test.exs` assert saving and
     generating preserve order / append after existing stories.

## Mobile app follow-up (separate repo: `language_device`)

The app's bundled content is still the 123/9-story snapshot, so words linked
only to the 33 new Chinese (or 10 new Russian) stories have no sentence in the
old app. Do this in a clean mobile branch (not the dirty `hotfix/ai` working
tree):

1. Sync the seed inputs: copy `priv/repo/seed_data/stories.json` and
   `priv/repo/seed_data/ru/stories.json` from this repo to
   `language_device/content/stories.json` and `content/ru/stories.json`
   (keep `hsk_words.json` / `ru/words.json` aligned as before).
2. Rebuild the bundled snapshot:
   `cd /Users/nathan/coding/language_device && node scripts/build-content.mjs --all`.
   Verify the first 123 zh and 9 ru story IDs/text are unchanged and new stories
   landed at IDs 124..156 (zh) / 10..19 (ru).
3. Add a mobile contract test (e.g. in `app/src/lib/catalog.test.ts`) that pins
   the same anchors as the backend fixture:
   - `buildCatalogIndex(catalog).sentenceStory.get(3_701_001).sentence.zhText === '李君，你去过上海吗？'`
   - `…get(4_101_001)… === '今天天气真热！'`
   - `…get(10_202_004)… === '你回来了！快坐下，饭马上就好。'`
   - `…get(12_102_004)… === '老人没有停下，继续寻找，终于在学校操场旁边看见一个中年男子。'`
   and that every bundled sentence's `dictionaryEntryId` lookup still resolves.
4. Optional robustness improvement: `FlashcardsPage` currently looks up
   `referenceSentenceId` only in the bundled catalog. A server-provided
   `referenceSentenceId` missing from the bundle could be resolved from
   `GET /api/v1/catalog` (which includes complete chapter/sentence/token trees
   with mobile IDs) or the sentence card hidden (current safe behavior). Never
   fall back to a different sentence.
5. Optional one-time data repair for rows possibly written by mobile sync
   during the drift window: find `user_word_progress.reference_sentence_id`
   rows whose sentence has no token with that `dictionary_entry_id` / matching
   `surface` and clear the reference so `LinkVocabToStoriesWorker` re-links it.
   StoryLinker-created links were already stored against the correct DB
   sentence and need no repair.

## Prevention

- Manifest story order is an append-only contract, enforced by code
  (`SeedManifest.save!`/`upsert_story`) and pinned legacy IDs in backend tests.
- Content releases that change the mobile catalog should rebuild and ship the
  mobile bundled snapshot in lockstep; backend append-only ordering guarantees
  old app versions never show an unrelated sentence in the meantime.
