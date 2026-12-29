# Scratchpad — Add Russian & Language Switcher

Status: COMPLETE (plan implemented; manual paid-provider pilot + Fly ops steps deferred)
Slug: `add-russian-language`
Depth: deep (cross-domain: routing/LiveView, Ecto schema/migration, content pipeline, TTS/LLM, mobile API, Oban, storage, Fly infra, licensing)
Split decision: single plan with independently shippable phases. The language abstraction/schema phase is a prerequisite for all Russian content; Russian data/generation can proceed in parallel with web UI gating after Phase 3.

## Concern-track checklist

- [x] URL/LiveView language switcher & reload/reconnect restoration
- [x] Ecto schema, migrations, indexes, progress/settings and level generalization
- [x] Language behaviour/registry and Chinese-specific feature gating
- [x] Seed manifests, storage keys, release boot import, mobile content IDs
- [x] Russian vocabulary data, morphology/tokenization, stress, licensing
- [x] Content pipeline: prompts, validator, TTS voices, Oban workers, custom stories
- [x] Provider APIs: DeepSeek, Azure Speech, TonePerfect / Azure PA
- [x] Mobile API compatibility and language parameter
- [x] Fly volume/snapshot/SQLite backup and R2/media-manifest limits
- [x] Verification, precommit, docs, and Iron Law updates

## Evidence captured

Primary research document:
- `.claude/research/adding-russian-language.md` (provider docs, Russian data/licensing,
  Fly/R2 findings, source URLs, estimates flagged as estimates)

Codebase evidence:
- `.claude/plans/add-russian-language/research/codebase-evidence.md`

## Decisions

1. **Language is URL-addressed**: canonical `/zh/...` and `/ru/...` web routes; `/` redirects
   to default language (`zh` or signed-in `user_settings.default_language`). Legacy unprefixed
   routes redirect to `/zh/...` so existing links/mobile clients keep working. Language switch
   uses `push_patch`/`<.link patch>` and is restored in `handle_params/3` (Iron Law).
2. **Per-language behaviour module**: `LanguageApp.Languages` with `Chinese` and `Russian`
   implementations owns levels, prompts, validation, tokenization, voice config, feature flags,
   and assessment support. Chinese delegates to existing modules; Russian implements new ones.
3. **Generic content model**: add `language_code` to language-owned tables and migrate
   Chinese-named columns to language-neutral columns (`headword`, `reading`, `text`,
   `translation`, `level`), with legacy mobile/manifest serializers preserving existing Chinese
   JSON keys for compatibility. Existing rows default to `"zh"`.
4. **Independent Russian content**: separate dictionary dataset, seed manifest, seed slug prefix
   (`ru-...`), prompts, validator, TTS voices, and regeneration; no translation of Chinese stories.
5. **Morphology-aware Russian tokenizer**: whitespace/punctuation segmentation + `pymorphy3`
   lemmatization (offline pipeline), lemma link stored on tokens; stress marks retained as the
   Russian reading aid (`RUAccent`, `+` convention → explicit stress index/display reading).
6. **Per-language word audio voice**: keep one pinned default female word/tone voice per language
   (`zh-CN-XiaoxiaoNeural` for Chinese; pin `ru-RU-SvetlanaNeural` or `ru-RU-DariyaNeural` for
   Russian), never story/character voices. Amend AGENTS.md Iron Law accordingly.
7. **Feature gating**: Chinese-only features (pinyin, tone colors, tone guesser, number games,
   Pitch trainer) are hidden for Russian unless a Russian implementation exists. Practice for
   Russian is disabled in the first release; TonePerfect `ru-RU` is experimental (no stress/tone)
   and Azure Pronunciation Assessment `ru-RU` is the optional later adapter.
8. **Storage namespacing**: preserve existing Chinese storage keys/manifest IDs exactly; namespace
   Russian keys (`ru/...`) and split media manifests per language to protect the 512 MB machine.
9. **Infra**: keep single-node SQLite for now; grow volume to 2 GB, raise snapshot retention, add
   scheduled WAL-safe SQLite backup to private R2. R2 media growth stays in free tier.
10. **Backwards compatibility**: Chinese content, progress, IDs, URLs, mobile API contract, and
    API defaults (`language=zh`) must not break; every behavior change gets ExUnit tests
    (including URL param reload tests per Iron Law).

## Dead ends / rejected approaches

- Translate Chinese seed stories into Russian: rejected; invalid level/vocabulary constraints and
  poor cultural/linguistic fit.
- Store language only in LiveView session or localStorage: rejected by Iron Law; URL is canonical.
- Use Han longest-match tokenizer for Russian: rejected; Russian inflection requires lemmatization.
- Use CC BY-NC Russian UD models or MeloLingua data: rejected for a commercial app.
- Attach the same Fly volume to multiple machines: impossible; HA would need LiteFS/Postgres.
- Sile Russian features behind falsy fake data (e.g. empty pinyin/runtime tone colors): rejected;
  use explicit capability flags and hide/redirect unsupported UI.

## Verification notes

- `mix precommit` (compile warnings-as-errors, deps.unlock --unused, format, full test suite) is
  required before completion.
- New LiveView tests must cover `/zh` vs `/ru` URL params, reload/reconnect restoration, canonical
  redirects, and switcher navigation (Iron Law).
- Provider-dependent tests must use `Speech.Fake`, `DeepSeek.Fake`, and test storage/R2 doubles;
  never call paid APIs. Add a mock/offline Russian fixture for import/tokenizer/validator tests.
- Deployment verification: run migration on a copy of a seeded Chinese DB, confirm existing users,
  progress, and Chinese story IDs are unchanged; verify `Release.setup/0` imports English/Chinese
  once and Russian per-language; verify R2 sync handles `zh` + `ru` keys.
- Manual/owed: Russian pilot story quality review; confirm Azure `ru-RU` WordBoundary timings;
  confirm TonePerfect/DeepSeek Russian behavior only if enabling those features.
