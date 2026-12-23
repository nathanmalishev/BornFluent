# Grading and prompt-injection research

## Existing LLM patterns

- `LanguageApp.Content.DeepSeek` is a behaviour with `generate_story/2`, `verify_story/3`, `lookup_words/2`; adapter is selected via opts/config, default `DeepSeek.Client`, tests use `DeepSeek.Fake` (scriptable, records calls, never network).
- `DeepSeek.Client` builds OpenAI-compatible chat completions via `Req`, always `response_format: %{type: "json_object"}`, extracts `choices[0].message.content`, decodes JSON object, returns tagged errors (`:timeout`, `:missing_api_key`, HTTP/transport/invalid JSON). Supports `temperature`, `max_tokens`, `thinking` (disabled by default for JSON tasks), `reasoning_effort`, `req_options` for tests.
- `LanguageApp.Content.Prompts` builds static system + user messages; existing verifier/lookup patterns build `[%{role: "system"}, %{role: "user"}]`.
- `LanguageApp.RateLimiter.hit(key, limit, window_ms)` exists (ETS fixed window) and is started in application supervision.
- `practice_live.ex` uses `start_async/3` for off-process work; `handle_async/3` handles results.

## Constraints for this feature

- Only two data inputs may be sent to the model: the correct sentence (zh + en) and the learner's answer. No story context, user/profile data, or secrets.
- Learner answer is untrusted text. Keep the grading rubric in a static system prompt, pack the two fields as JSON in the user message (Jason-escaped), explicitly mark the learner answer as data/never instructions, and ignore any embedded commands/role changes/output-format demands.
- Validate model output server-side: require an integer score in 0..100, reject anything else (fail closed, show retry), compute `passed = score >= 80` in app code, never accept a model-provided pass flag.
- Bound input length (e.g. 300 graphemes) before storing in URL/sending, strip control chars, rate-limit per user to cap cost/abuse.
- Fake adapter needs a new `grade_answer` handler so LiveView/content tests never call the network.
