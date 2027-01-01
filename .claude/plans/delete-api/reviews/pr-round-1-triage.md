# PR Round 1 Triage

PR: #62 · Head: `92a7c7ec2df470e17667a25595145a59e1f75f7d838400d84ffb55cbfe0349b1`

| Finding | File:line | Author | Verdict | Evidence | Action |
|---|---|---|---|---|---|
| Thread `PRRT_kwDOWW0Hzs7LBsBu` — Test joins through deleted parents can miss orphaned `WordTag`/`SyllableResult` rows | `test/language_app_web/controllers/mobile/me_controller_test.exs:317` | coderabbitai | real | Join assertions filter by now-deleted `UserWordProgress`/`Attempt` parents, so they would return 0 even with an orphaned child row. | Assert `Repo.get(WordTag, word_tag.id) == nil`, `Repo.get(Attempt, attempt.id) == nil`, `Repo.get(SyllableResult, syllable_result.id) == nil`. |
| Review body additional comment — Story/reporter deletion between report lookup and insert can raise unhandled `Ecto.ConstraintError` (500) | `lib/language_app_web/controllers/mobile/community_controller.ex:97` / `lib/language_app/moderation.ex:38` | coderabbitai | real | `report/2` checks story existence then `Moderation.report_story/3` inserts in a separate step; FK violation raises because SQLite doesn't name the constraint. | Rescue `Ecto.ConstraintError` in `Moderation.report_story/3` → `{:error, :not_found}`; controller maps it to 404 `story_not_found`. Add direct context regression test for missing story id. |

All findings addressed in fix commit.
