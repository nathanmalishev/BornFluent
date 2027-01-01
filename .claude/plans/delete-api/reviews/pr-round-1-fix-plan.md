# PR Round 1 Fix Plan

- [x] [PR1-T1][test] Replace parent-join child assertions in `me_controller_test.exs` with direct `Repo.get/2` assertions on captured `WordTag`, `Attempt`, and `SyllableResult` ids.
- [x] [PR1-T2][direct] Rescue `Ecto.ConstraintError` in `Moderation.report_story/3` and return `{:error, :not_found}`; map to 404 `story_not_found` in `CommunityController.report/2`. Add regression test in `moderation_test.exs`.

Verification: `mix format`, `mix compile --warnings-as-errors`, scoped tests (35 tests, 0 failures).
