# Research findings (production reproduction)

- Production request 12 (`kind: known_words`, title "Word list", user `melonchef`, hsk 4) created story 228. Our query of its tokens shows zero words from the user's `animals` or `clothes` tags.
- Production request 11 (`kind: known_words`, "Words for the week") failed at `deterministic_validation` with 4 errors: 3 `out_of_level` (`都会` HSK7, `分成` HSK5) and 1 `unknown_word` (`同学们`).
- Root causes:
  1. `known_words/3` ignores vocabulary tags and returns up to thousands of saved words; there is no tag/category selection persisted on `custom_story_requests` or exposed in UI/API.
  2. Custom prompts call the learner list "a pool, not a checklist"; target words are not prioritized or ranked, and only one candidate is generated (no best-of-N coverage selection).
  3. Custom worker does not relax HSK-level/unknown-word deterministic checks; validator rejects custom stories for `out_of_level`/`unknown_word` instead of treating selected/harder vocabulary as acceptable.
  4. Verifier can reject/fail custom stories on level issues, and custom generation treats truncated/generation errors as permanent failures.
