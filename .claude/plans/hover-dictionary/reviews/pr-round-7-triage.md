# PR round 7 triage — CodeRabbit review

Feedback: `pr-round-7-feedback.json` (2 inline threads).

| Thread | file:line | Verdict | Evidence / task |
|---|---|---|---|
| PRRT_kwDOWW0Hzs7K7lph / 5111533794 | reader_live.ex:666 | real | Definition broadcast sheet refresh only searched rendered sentences; with continuous reading off, an open sheet for a later-chapter token went stale. Handler now falls back to `find_any_token/2` over all chapter sections. Added broadcast test with non-rendered chapter token. |
| PRRT_kwDOWW0Hzs7K7lpp / 5111533802 | word_breakdown.ex:229 | real | Character/component dependency IDs were tied to selected content source; when CC-CEDICT supplied content, candidate dictionary IDs were omitted so broadcasts skipped rebuilds. Added `dependency_ids` (all dictionary candidates) to char/component maps and included them in reader relevance. Added unit + reader tests for blank-pinyin dictionary candidate filled later. |

`mix precommit`, Node, and Python tests run before commit. AI review loop stopped at bounded round limit after addressing all findings; see ship-report.
