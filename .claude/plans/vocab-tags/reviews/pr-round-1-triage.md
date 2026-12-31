# PR Round 1 Triage — CodeRabbit

| threadId | file:line | author | verdict | evidence | task/decline |
|---|---|---|---|---|---|
| PRRT_kwDOWW0Hzs7KsUMr | vocab_live.ex:60 | coderabbitai | real | `untagged?` cleared whenever saved words had no untagged rows, so tagging the last untagged word reset the URL filter | PR1-T1 preserve `tags=untagged`; keep Untagged pill visible while active |
| PRRT_kwDOWW0Hzs7KsUMy | vocab_live.ex:486 | coderabbitai | real | `language_path("zh", ...)` drops literal `/zh`; `push_patch` into another `live_session` raises | PR1-T2 route-prefix-aware paths in VocabLive/TagsLive with `/zh` regression tests |
| PRRT_kwDOWW0Hzs7KsUM6 | vocab_live.ex:516 | coderabbitai | real | `to_string/1` on a map param raises `Protocol.UndefinedError` | PR1-T3 binary guards in VocabLive + FlashcardsLive tag param normalization |
| PRRT_kwDOWW0Hzs7KsUM_ | sync.ex:457 | coderabbitai | real | malformed `tagIds`/`categoryId` converted to empty set and cleared tags | PR1-T4 skip malformed rows; explicit `[]`/null still clear; tests |
| PRRT_kwDOWW0Hzs7KsUNE | sync.ex:470 | coderabbitai | real | legacy `categoryId` echo of lowest tag replaced full tag set, dropping other tags | PR1-T5 echo preserves tags, deliberate change replaces primary, null clears; docs + tests |
| PRRT_kwDOWW0Hzs7KsUNK | migration:18 | coderabbitai | real | legacy deleted high-water mark lost when old table dropped | PR1-T6 carry `sqlite_sequence` high-water mark up/down; verified 9002 -> new id 9003 |
| PRRT_kwDOWW0Hzs7KsUNQ | flashcards_live_test.exs:1043 | coderabbitai | real | count assertions matched class-name digits | PR1-T7 assert `span.tabular-nums` text via helper |
