# T4 Research — community / custom / listening API evidence

Read-only research in `/Users/nathan/coding/language_app/language_app` (branch `hotfix/api`, HEAD `152c0649` only adds `docs/MOBILE_API.md`; no `/api/v1` controllers exist yet). Mobile reference: `/Users/nathan/coding/language_device`.

---

## 1. `lib/language_app/custom_stories.ex`

Module `LanguageApp.CustomStories`. Aliases `Request`, `Vote`, `WordPool`, `Speech`, `StoryLength`, `GenerateStoryWorker`, `Chapter`, `Story`, `DictionaryEntry`, `UserWordProgress`, `Terms`.

### Request lifecycle / create
- `change_request(request \\ %Request{}, attrs \\ %{})` → `Ecto.Changeset.t()`. Normalizes attrs then `Request.changeset/2`.
- `create_request(user_id, attrs, opts \\ [])` (guards `is_integer(user_id) and is_map(attrs)`) →
  `{:ok, %Request{}} | {:error, Ecto.Changeset.t()} | {:error, {:enqueue_failed, term()}}`.
  - `attrs` first passed through `normalize_attrs/1` (accepts string or atom keys for exactly `kind, format, prompt, title, hsk_level, max_story_tokens, vocab_preference, voice, word_list`). **It does NOT recognize `word_list_text`** — controller must map `word_list_text` → `word_list` (via `parse_word_list/1`).
  - After normalize, `Map.put_new` defaults: `kind "word_list"`, `format "story"`, `max_story_tokens StoryLength.default_tokens()` (90), `vocab_preference "level"`, `voice Speech.voice([])`, `word_list []`.
  - Normalizers: `title`/`prompt` trim-blank→nil; `kind`/`format` trim-blank→default; `word_list` → `parse_word_list`; `vocab_preference` blank→`"level"`; `voice` blank→`Speech.voice([])`; `hsk_level`/`max_story_tokens` binary parsed with `Integer.parse`.
  - Pipeline:
    `%Request{user_id: user_id} |> Request.changeset(attrs) |> discard_unrecognized_words() |> ensure_user_exists(user_id) |> ensure_terms_accepted(user_id) |> ensure_known_words_available(user_id)`.
  - `discard_unrecognized_words/1`: only for `kind == "word_list"`, partitions `word_list` via `WordPool.partition_recognized/1`, keeps recognized only. Unlimited word count; words above HSK are allowed.
  - `ensure_terms_accepted/2`: calls `Terms.user_accepted?(Repo.get(User, user_id))`; failure adds error on field `:terms_accepted` with message `"must accept the Terms of Service before generating a custom story"`.
  - `ensure_known_words_available/2`: for `kind == "known_words"`, requires `known_words(user_id, level) != []`; otherwise error on `:kind`: `"you need at least one word in your word list at or below HSK #{level} — save some words first"`.
  - Valid changeset → `insert_with_credit_deduction/3` in a `Repo.transaction`:
    - cost = `changeset.max_story_tokens`; atomic `update_all` on users `where id == user_id and credits >= cost`, `inc: [credits: -cost]`. If 0 rows updated, rolls back with changeset error on `:credits`:
      `"not enough credits — a story of up to #{cost} words costs #{cost} credits (1 credit per word); lower the maximum story length or add credits"`.
    - sets `credits_charged = cost`, inserts request, calls `enqueue_fun.(request)` default `enqueue_generation_job/1` → `%{"request_id" => request.id} |> GenerateStoryWorker.new() |> Oban.insert()`; `:ok`/`{:ok, job}` succeed; `{:error, reason}` rolls back → `{:error, {:enqueue_failed, reason}}` (credits + request rolled back).
  - `opts[:enqueue_fun]` used by tests to force enqueue failure.
- `get_request(id)` → `Request | nil` (non-integer → nil).
- `get_request_by_story_id(story_id)` → `Request | nil`; query `where story_id == ^story_id order_by [desc updated_at, desc id] limit 1`.
- `list_user_requests(user_id, opts \\ [])` → `[Request]`, `limit = Keyword.get(opts, :limit, 10)`, `where user_id`, `order_by [desc inserted_at, desc id]`, `preload: [:story]`. `limit` is not clamped internally — controller clamps 1..50/default 10.

### Status transitions
- `mark_processing(%Request{})` → `{:ok, Request} | {:error, Changeset}` (sets `status: "processing", error: nil`).
- `attach_story(%Request{}, story_id, opts \\ [])` (integer story_id) → updates `status: "processing", story_id: story_id, error: nil`; `opts[:broadcast]` default true.
- `broadcast_request_update(%Request{})` → `:ok` (PubSub `"custom_requests:user:#{user_id}"` `{:custom_request_updated, request}`).
- `mark_failed(%Request{}, notes)` → transaction: refunds `effective_credits_charged(current)` to user, sets `status: "failed"`, `error: truncate(notes)` (max 2000 chars; non-binary inspected then truncated), `credits_charged: 0`, broadcasts after commit; returns `{:ok, failed} | {:error, reason}` (rollback reason) — note rollback may return changeset or `:user_not_found`.
  `mark_failed(%Story{}, notes)` delegates to `mark_failed_for_story/2` → `:ok`.
- `mark_published_for_story(%Story{})` → `:ok`; idempotent; only updates request status `"published"` (sets error nil, story_id) and broadcasts community when status changes. **Does not touch credits.**
- `mark_failed_for_story(%Story{}, notes)` → `:ok`.
- `settle_credit_charge(%Request{}, actual_tokens)` → `{:ok, Request} | {:error, :insufficient_credits}`; delta = already_charged − actual; refunds if positive, charges if negative (requires enough credits), updates `credits_charged`. Legacy queued/processing rows with charged in [nil,0] treated as 1.

### Word-list / preferences
- `parse_word_list(term())` → `[String.t()]` (`WordPool.parse/1`: binary split on `~r/[^\p{Han}]+/u`, trim, reject blank, `Enum.uniq`; list filtered to binaries trimmed/uniqued; else `[]`). Extracts only Han runs — non-Han tokens are dropped, not reported as unrecognized (e.g. `"qwerty"` disappears entirely from parse).
- `word_list_breakdown(term())` → `%{recognized: [String], unrecognized: [String]}` via `WordPool.partition_recognized/1`. Recognized = Han-only AND (exact HSK dictionary headword with integer level OR fully tokenizes into HSK words with levels; phrase level = max token level). Preserves order.
- `unrecognized_words(term())` → `[String]`.
- `hsk_level_hint(word_list, selected_level)` → `nil | %{selected_level: 1..9, suggested_level: int, above_words: [String], above_count: int}`.
  Returns nil if parsed words empty, selected invalid/absent, or max level <= selected. `parse_hsk_level` accepts int 1..9 or trimmed numeric string. Note: `above_words` keeps the *submitted* word (including a phrase whose level > selected), not dictionary tokens.
- `known_words(user_id, level)` (level in 1..9) → `[String]` from `UserWordProgress` joined `DictionaryEntry`, `p.status != "new"`, `d.hsk_level <= level`, distinct, order frequency asc nulls last then simplified.
- `preferred_words(user_id, preference, level)` → `[String]`, `preference in ["my_words","known","learning"]` → statuses `["known","learning","needs_practice"]`; otherwise `[]`; hsk_level <= level; distinct; order updated_at desc, id desc; limit 60.

### Community
- Type:
  ```elixir
  @type community_story :: %{
    story: Story.t(), author_username: String.t() | nil,
    word_list: [String.t()], upvotes_count: non_neg_integer(), upvoted?: boolean()
  }
  ```
  **No `created_at` key in context output** — API must source `created_at` from `story.published_at` (preferred) / request inserted_at.
- `list_community_stories(level \\ nil, opts \\ [])` → `[community_story]` (2-arity; note docs call it `/2`).
  Query: `status == "published" and source == "custom"`, optional level filter (`filter_hsk_level/2`: int; binary parsed only when full integer string else `where false`), order `desc_nulls_last: published_at, desc: id`, `preload([:author, chapters: ^chapters_query])` where chapters ordered by `position`. **Does NOT preload sentences/tokens/dictionary_entry** — controller must load full tree (e.g. `Library.get_story_with_content/1` per story) before serializing complete mobile Story. `opts[:viewer_id]` used for `upvoted?`.
  Decoration: `word_lists_by_story_id` queries Requests `story_id in ids` order updated_at desc/id desc, `Enum.uniq_by(& &1.story_id)` → `%{story_id => request.word_list || []}`; upvote counts grouped count; viewer upvoted ids MapSet.
- `list_liked_community_stories(user_id, level \\ nil)` (guards int user_id) → `[community_story]`; inner joins `Vote` on story_id/user_id, same published/custom filter, order `desc: v.inserted_at, desc: s.id`, preloads `:author` + ordered chapters, decorates with viewer `user_id` so `upvoted?` always true; word_list same lookup.
- `list_community_hsk_levels()` → `[integer]` sorted distinct `s.hsk_level` for published custom stories. **Returns levels only, no counts** — API `/levels` must derive counts itself (e.g. group_by query) if emitting `{level, count}`.
- `upvotes_count(story_id)` → non-neg integer; `upvoted?(story_id, user_id)` → boolean (non-int → false).
- `toggle_upvote(story_id, user_id)` → `{:ok, %{upvoted?: boolean, upvotes_count: non_neg_integer}} | {:error, term()}`.
  Errors from tests: non-integer args → `{:error, :invalid_input}`; story missing/not published custom → `{:error, :not_found}`; user missing → `{:error, :user_not_found}`; changeset failures roll back `{:vote_create_failed, changeset}` / `{:vote_delete_failed, changeset}`. On success broadcasts community `{:community_stories_updated}` then returns count.
- `story_credit_cost/0` → 90; `story_credit_cost(%Request{max_story_tokens: n})` → n if positive; `story_credit_cost(n)` int > 0 → n; else default 90.
- `resolve_voice/1` defdelegate to `Speech.resolve_voice/1`.
- `subscribe_user(user_id)` / `subscribe_community()` → `:ok`; community topic `"community_stories"`.

---

## 2. Schemas / worker

### `lib/language_app/custom_stories/request.ex` — table `custom_story_requests`
Schema fields:
`user_id` (belongs_to User, not null), `story_id` (belongs_to Story, nullable), `title :string`, `kind :string default "word_list"`, `format :string default "story"`, `prompt :string`, `hsk_level :integer` (null false), `max_story_tokens :integer default 90` (null false), `credits_charged :integer default 0` (null false), `vocab_preference :string default "level"` (null false), `voice :string` (nullable in DB, but create_request always fills), `word_list` custom `LanguageApp.Ecto.JSON` default `[]` (stored JSON text; transparently list), `status :string default "queued"`, `error :string`, `timestamps(type: :utc_datetime)`.
- Enums/accessors: `vocab_preferences/0 -> ~w(level my_words)`, `kinds/0 -> ~w(prompt word_list known_words)`, `formats/0 -> ~w(story dialogue)`, `statuses/0 -> ~w(queued processing published failed)`. `@max_prompt_length 2000`.
- `changeset(request, attrs)`: casts `[:kind, :format, :prompt, :title, :hsk_level, :max_story_tokens, :vocab_preference, :voice, :word_list]`; required `[:kind, :format, :hsk_level, :max_story_tokens, :vocab_preference, :voice]`; inclusion kind/format/vocab_preference; length title max 200, prompt max 2000; hsk_level 1..9 message `"must be between 1 and 9"`; max_story_tokens `StoryLength.min_tokens()..max_tokens()` message `"must be between 30 and 500 tokens"`; `validate_voice` (nil allowed here, non-nil must trim nonblank and `Speech.valid_voice?/1` else error on `:voice` `"is not an available voice"`); `validate_kind_fields`: kind `"prompt"` requires nonblank binary prompt else error on `:prompt` `"describe the story you want"`; `"known_words"` no extra; `"word_list"` requires list non-empty else `:word_list` `"add at least one Chinese word"` or `"must be a list of Chinese words"`.
- `internal_changeset(request, attrs)`: casts only `[:status, :story_id, :error, :credits_charged]`, validates required status + inclusion.
- **Migration answer:** ALL discussed fields already exist in schema + migrations:
  `20261217204259_add_custom_stories.exs` (hsk_level, vocab_preference, voice, word_list, status, error, story_id, user_id), `...222903_add_title...`, `...223806_add_story_kind_and_prompt...`, `...225120_add_format...`, `...20261218013623_add_max_story_tokens...` (DB default 200, schema default 90; create_request always sets 90), `...20261218205509_add_credits_charged...` (backfills existing rows to 1). **No migration/changeset change needed**; serializer should emit stored values (defaults: title/prompt/error/storyId null, wordList [], voice stored/default, kind/format/vocabPreference/status stored). No `source`/`status` field on request beyond lifecycle; generated story carries source/status/cast/cover/audio.

### `lib/language_app/custom_stories/vote.ex` — table `story_votes`
`user_id` belongs_to User not null, `story_id` belongs_to Story not null, unique index `story_votes_user_id_story_id_index`, timestamps. `changeset/2` casts `[:user_id, :story_id]`, required both, unique_constraint on `:user_id` with that index. IDs set by context.

### `lib/language_app/library/story.ex` — table `stories`
Fields: `author_id` (belongs_to :author, User), `title_zh`, `title_en`, `description`, `hsk_level` int 1..9 required, `cover_image_url` (storage key, not URL), `status` default `"draft"` (`draft|published`), `source` default `"seed"` (`seed|generated|custom`), `verification_status` default `"pending"` (`pending|passed|failed`), `verification_notes`, `verified_at`, `published_at`, `cast :map` (optional `%{"characters" => [...], "voices" => %{speaker => voice}}`; also may contain `"genders"` per mobile shape), `has_many :chapters`; timestamps utc_datetime.
- Custom story persisted by `GenerateStoryWorker`: `source: "custom"`, `author_id: request.user_id`, draft status, then audio/verify pipeline auto-publishes (`Pipeline.maybe_publish`) → `source == "custom"`, `status == "published"`; `VerifyStoryWorker` calls `CustomStories.mark_published_for_story(story)` / `mark_failed_for_story`.
- `Library.get_story_with_content(id)` preloads `chapters` order position → `sentences` order position → `tokens` order position → `dictionary_entry` (returns nil for non-int via fallback). `Library.get_published_story_with_content(id)` filters status published. `Library.get_sentence(id)` is plain `Repo.get(Sentence, id)`.
- Chapter/Sentence (`lib/language_app/library/sentence.ex`): `Sentence` has `chapter_id, position, hsk_level, zh_text, pinyin, en_text, speaker default "narrator", audio_url, english_audio_url, audio_start_ms, audio_end_ms, has_many :tokens`.

### `lib/language_app/content/workers/generate_story_worker.ex`
`use Oban.Worker, queue: :content, max_attempts: 3, unique: [period: 86_400, keys: [:hsk_level, :slug, :regeneration_attempt, :request_id]]`.
- `perform/1` with `%{"request_id" => id}` → `perform_custom`: missing request → `{:cancel, ...}`; request status `"published"` → `{:ok, %{request_id, story_id, skipped: true}}`; else `perform_custom_request`.
- `perform_custom_request`: `mark_processing(request)`; level must be 1..9 else `mark_failed` + cancel. Inputs by kind: `"prompt"` → `target_words []`, `preferred_words(request.user_id, request.vocab_preference, level)`, `story_prompt request.prompt`; `"known_words"` → `known_words(user_id, level)` (empty → mark_failed+cancel); other → `target_words request.word_list`, preferred words only if preference != "level".
- Draft opts include `source: "custom"`, `author_id: request.user_id`, `story_format: request.format`, `custom_title: request.title`, `StoryLength.options(max_story_tokens)`, `deepseek_opts: [max_tokens: StoryLength.max_output_tokens(max_story_tokens)]`.
- After persist `after_persist` calls `attach_story(request, story.id, broadcast: false)` then `settle_credit_charge(attached, total_tokens)`, then enqueues `GenerateAudioWorker` (with `"voice" => CustomStories.resolve_voice(request.voice)`, `"request_id"`) and `VerifyStoryWorker` (with `"request_id"`, `"voice"`, regeneration args). On generation failure: records failed draft (`source: "custom"`, `author_id`, `verification_status: "failed"`) and `CustomStories.mark_failed(request, notes)`; refunds reservation. On attach failure/insufficient credits → mark_failed/cancel. On prerequisite enqueue failure returns retryable `{:error, {:prerequisite_enqueue_failed, reason}}`.
- `persist_custom_draft` returns `{:ok, %{story_id, request_id, slug, level, regeneration_attempt}}`.
- Verified in `test/language_app/content/custom_story_workers_test.exs:247`: after audio + verify pass, story `status == "published"`, `source == "custom"`, `author_id == user.id`, request `status == "published"`, error nil, and `list_community_stories/0` contains it with `author_username` and `word_list == ["学校", "老师"]`; curated library excludes custom stories.
- Worker tests use `DeepSeekFake` / `SpeechFake`, `perform_job/2`, `all_enqueued/1`, `Application.put_env(:language_app, DeepSeek, adapter: Fake)` and `:worker_job_enqueuer`.

---

## 3. `lib/language_app/content/listening_grader.ex`

Module `LanguageApp.Content.ListeningGrader`.
- Constants/functions: `passing_score/0 -> 80`, `non_character_max_score/0 -> 90`, `max_answer_graphemes/0 -> 300`.
- `normalize_answer(term())` → `{:ok, String.t()} | {:error, :invalid_answer}`. Binary only: replaces `~r/[\p{Cc}]+/u` with `" "`, trims; rejects blank or `String.length(normalized) > 300` (grapheme count via `String.length`). Non-binary/nil → `{:error, :invalid_answer}`.
- `grade(sentence, answer, opts \\ [])` guard `is_map(sentence)` → `{:ok, %{score: 0..100, passed: boolean()}} | {:error, term()}`.
  - `sentence` map supports atom or string keys `:zh_text`, `:pinyin`, `:en_text` (missing values default `""`). Works with `%Sentence{}` or plain map (web passes plain map). Does not require DB struct fields beyond these.
  - Pipeline: `normalize_answer` → `DeepSeek.grade_answer(%{zh_text, pinyin, en_text}, normalized, opts)` → `validate_score` (requires `%{"score" => int in 0..100}`, else `{:error, :invalid_grade}`) → server-side leniency/caps:
    - pinyin-only exact (punctuation/tone/spacing-insensitive) floor 90; near pinyin floor 85.
    - Chinese-char single-character homophone typo floor 85.
    - phonetic near-match floor 85.
    - `apply_script_score_cap/2`: answers without `\p{Han}` capped at 90.
    - `passed: score >= 80` always server-side.
  - Provider errors pass through unchanged from `DeepSeek.grade_answer`: `{:error, :missing_api_key}`, `{:error, :timeout}`, `{:error, {:http_error, status, snippet}}`, `{:error, {:request_failed, reason}}`, `{:error, {:invalid_json, ...}}`, `{:error, {:unexpected_response, ...}}`, `{:error, {:response_truncated, ...}}`, `{:error, :invalid_grade}`. Catch-all in grade returns `{:error, :invalid_grade}` for non-error fallthrough.
  - `opts` forwarded to `DeepSeek.grade_answer` (web passes `receive_timeout: 30_000, max_retries: 1`; tests pass `adapter: Fake`). Client defaults: model `DeepSeek.model(opts)` (`deepseek-flash`), temp 0.0, max_tokens 512, response_format json_object, retry `:transient`, default receive_timeout from client module.
  - Blank/too-long answer → `{:error, :invalid_answer}` (HTTP layer should return 422 validation_error on `answer`; unknown/non-official sentence → 404/422).
  - **Official sentence constraint:** listening misses queries filter `story.status == "published" and story.source != "custom"` and `coalesce(s.hsk_level, story.hsk_level) == level` plus non-empty `zh_text`/`en_text`. The grade endpoint must translate mobile sentence ID to DB sentence and verify it belongs to a published non-custom story (Library.get_sentence/1 alone does not filter).

### Web call site — `lib/language_app_web/live/listening_game_live.ex`
- Aliases `ListeningGrader`, `RateLimiter`, `ListeningMisses`, `ListeningHistory`.
- Rate limit: `@rate_limit 30`, `@rate_window_ms 300_000` (5 min). Key compound `{:listening_grade, socket.assigns.current_user.id}`.
  ```elixir
  case RateLimiter.hit({:listening_grade, current_user.id}, @rate_limit, @rate_window_ms) do
    :ok -> start_async(... ListeningGrader.grade(sentence_payload, answer, receive_timeout: 30_000, max_retries: 1))
    {:limited, retry_after_ms} -> grade_error {:rate_limited, retry_after_ms}
  end
  ```
  `sentence_payload = %{zh_text: sentence.zh_text, pinyin: sentence.pinyin, en_text: sentence.en_text}`.
- On successful async grade: `ListeningMisses.record_result(user_id, sentence_id, score, passing_score: @passing_score)` and `ListeningHistory.record_seen(user_id, sentence_id)`.
- Error display maps all provider errors to generic `"We couldn't check your answer right now. Please try again."`; mobile spec wants `503 {"error":{"code":"grader_unavailable",...}}` for provider/DeepSeek errors (never expose provider details), and 429 `rate_limited` + `Retry-After` for `{:limited, ms}` (seconds = max(div(ms,1000), 1)).
- `Library.ListeningMisses` (`lib/language_app/library/listening_misses.ex`):
  - `record_result(user_id, sentence_id, score, opts \\ [])` (guards ints) → `{:ok, UserListeningMiss.t() | :cleared} | {:error, Changeset}`; `passing_score` default 80; pass deletes all misses for `(user, sentence)` returns `{:ok, :cleared}`; fail inserts/increments `miss_count`, sets `last_score`, `last_missed_at` (truncated second). Returns `{:error, changeset}` on validation errors.
  - `list_focus_sentence_ids(user_id, hsk_level, limit \\ 10)` → `[db_sentence_id]` oldest miss first, only published non-custom stories with nonblank zh/en, limit. Non-matching args → `[]`.
  - `missed_counts(user_id)` → `%{1..9 => count}` (integer keys; Jason encodes to string keys; query filters published non-custom, groups by `coalesce(s.hsk_level, story.hsk_level)`). Non-int → all zeros.
  - API `/listening/misses`: use `missed_counts/1` and for each level 1..9 call `list_focus_sentence_ids(user.id, level, 10)` (spec says 10; web uses 200 snapshot elsewhere), translate DB IDs back to **mobile seed sentence IDs**, dedupe/collect. Ensure string keys 1..9 present. Note: focus query filters non-blank zh/en so some misses may not surface in focus.

### RateLimiter (`lib/language_app/rate_limiter.ex`)
`hit(key, limit, window_ms, opts \\ [])` → `:ok | {:limited, retry_after_ms}` (fixed window ETS). `reset/1`, `set_clock/2` for tests.

---

## 4. Web LiveViews parity

### `lib/language_app_web/live/custom_story_live.ex`
- Kinds `~w(prompt word_list known_words)`, vocab options `level` and `my_words`; default params `kind "word_list", format "story", prompt "", title "", word_list "", hsk_level 3, max_story_tokens StoryLength.default_tokens() (90), vocab_preference "level", voice Speech.voice([])`.
- Mount uses `Speech.voice_options()`, `StoryLength.default_tokens()`, `list_user_requests(user.id, limit: 10)`, `known_words(user.id, 9)`.
- Submit calls `CustomStories.create_request(user.id, params)` directly (params include `word_list` already parsed by form bindings). On `{:ok, request}` refreshes user credits via `Accounts.get_user/1`, shows queued flash, resets form to request's hsk/max/vocab/voice, patches to `/custom/stories`. On `{:error, {:enqueue_failed, _}}` flash error. On `{:error, changeset}` puts errors on form; special-cases `Keyword.has_key?(changeset.errors, :credits)`.
- Request card rendering (lines 1041-1140):
  - status badge label: queued→"Queued", processing→"Generating", published→"Published", failed→"Failed" (spinner icon for processing).
  - shows kind/format labels, `HSK {hsk_level}`, `≤ {max_story_tokens} tokens`, vocab label if kind != known_words, optional `title`, prompt only when `kind == "prompt"`, `word_list` chips only when `kind == "word_list"` (takes first 8 + `+N`).
  - published with `story_id` links `~p"/stories/#{request.story_id}"`, title from `request.story.title_en` or `title_zh` (preloaded story).
  - failed shows `String.slice(request.error, 0, 400)`.
- `story_credit_cost_for/1` uses `CustomStories.story_credit_cost(max_tokens)`; `hsk_hint_for` only for kind word_list; `unrecognized_words_for` only word_list.

### `lib/language_app_web/live/community_live.ex`
- Mount loads `list_community_hsk_levels/0`, `list_community_stories(nil, viewer_id: viewer_id)`, `list_liked_community_stories(nil, viewer_id)` if signed in.
- `build_card/1` destructures exactly the context entry `%{story, author_username, word_list, upvotes_count, upvoted?}`; uses `story.chapters || []`, `chapter_count: length(chapters)`, `cover_url: resolve_cover_url(story.cover_image_url)` (signed URL), `author_username`, `word_list`, counts.
- Upvote click calls `CustomStories.toggle_upvote(id, user_id)`; errors flash; guests redirected/flashed "Sign in to upvote community stories."; reloads filtered lists; PubSub `{:community_stories_updated}` refreshes.

### `lib/language_app_web/live/listening_game_live.ex`
- Session is URL-query driven (`level`, `seed`, `q`, `a`, `s`, `r`, `m`, `o` etc.). Answers normalized via `ListeningGrader.normalize_answer/1`; pending grading triggered by `maybe_start_grading/1`; grading dedup via `grading_key`; rate limit above; errors mapped to learner messages; pass threshold `ListeningGrader.passing_score()` (80); max graphemes `ListeningGrader.max_answer_graphemes()` (300).
- `record_listening_result/2` calls `ListeningMisses.record_result(user_id, sentence.id, score, passing_score: @passing_score)` + `ListeningHistory.record_seen/2`.

---

## 5. StoryLength & Speech shapes

### `lib/language_app/content/story_length.ex`
- `min_tokens/0 -> 30`, `max_tokens/0 -> 500`, `default_tokens/0 -> 90`.
- `sentence_range(max_tokens)` thresholds: <=50 {1,3}, <=100 {2,4}, <=150 {3,5}, <=200 {4,6}, <=300 {5,7}, <=400 {6,8}, else {7,10}; non-int → default range {2,4}.
- `options/1` returns `[min_tokens_total: 30, max_tokens_total: normalized, min_sentences_per_chapter: _, max_sentences_per_chapter: _]`; clamps 30..500, nil→90.
- `max_output_tokens/1` provider budget clamped (12*tokens + 24_576, 24_576..32_768). Not needed for serializer.

### `lib/language_app/content/speech.ex`
- `@default_voice "zh-CN-XiaoxiaoNeural"`; `default_voice/0 -> "zh-CN-XiaoxiaoNeural"`.
- `voice(opts \\ [])` → `pinned_voice(opts) || @default_voice` (env `AZURE_SPEECH_VOICE` can pin).
- `resolve_voice(term())` → valid voice or default.
- `valid_voice?(voice)` → `voice in [@default_voice, voice([]) | voices()]` (binary only).
- `voice_label(voice)` → map of labels e.g. `"zh-CN-XiaoxiaoNeural" => "Xiaoxiao · warm female"`, `"zh-CN-YunxiNeural" => "Yunxi · warm male"`, fallback returns voice id.
- `voices/0` → curated `@default_voices = @female_voices ++ @male_voices` unless env `AZURE_SPEECH_VOICES` comma list set.
- `voice_options/0` → `[{label, voice}]` order = `voices()` + default if absent, uniq. 12 entries by default, exactly matching mock `VOICES` ids/labels/order (9 female + 3 male). API `/custom/options` maps each `{label, voice}` → `%{id: voice, label: label}`.

---

## 6. Tests / fakes / config

- `config/test.exs:29`: `config :language_app, Oban, testing: :manual` (jobs inserted, not executed; use `Oban.Testing` `all_enqueued/1`, `perform_job/2`). Oban engine `Oban.Engines.Lite` (SQLite) in `config/config.exs`.
- `test/language_app/custom_stories_test.exs` (`use LanguageApp.DataCase, async: false`):
  - setup: `ContentFixtures.insert_test_dictionary!()`, `user_fixture()`, `Accounts.accept_terms(user)`, `Accounts.update_credits(user, 10_000)`. New users start with 150 credits (`fresh.credits == 150`); tests assume credits default.
  - fixtures: `story_fixture/1`, `chapter_fixture/1`, `user_fixture/1`, `errors_on/1`; `ContentFixtures.valid_story()`, `valid_story_entries()`, `insert_test_dictionary!()`.
  - Covers create defaults/credits/enqueue/rollback/terms, word-list parsing & recognition, HSK hint, prompt/known_words kinds, max_story_tokens (30..500; default 90), format, kind, voice, vocab preference, preferred_words, community list/filter, upvote toggle + errors + broadcasts, liked list/filter, list_user_requests order/preload, settlement/refund, mark_failed refund.
  - Note test name says "default 200" but assertion is `default_request.max_story_tokens == 90`.
- `test/language_app/content/custom_story_workers_test.exs`: uses `start_supervised!(DeepSeekFake)`, `start_supervised!(SpeechFake)`, sets `Application.put_env(:language_app, DeepSeek, adapter: DeepSeekFake)` and Speech adapter, restores on exit; temp `Storage.Local` prefix; `perform_job(GenerateStoryWorker, %{"request_id" => request.id, "key_prefix" => prefix})`; publishes and asserts community inclusion.
- `test/language_app/content/listening_grader_test.exs`: `use ExUnit.Case, async: false` (named Fake Agent shared); `start_supervised!(Fake)`, `Fake.set(grade: [%{"score" => 79}, ...])`, calls `ListeningGrader.grade(@sentence, answer, adapter: Fake)`. Sentence map `@sentence %{zh_text: "我吃苹果。", pinyin: "Wǒ chī píngguǒ.", en_text: "I eat apples."}`. Tests normalize_answer blank/non-binary/over 300 graphemes; provider errors (e.g. `{:error, :timeout}`); prompt injection framing.
- `test/language_app_web/live/community_live_test.exs`: helper `community_story(author, attrs, words \\ ["学校", "老师"])` creates request via `CustomStories.create_request`, creates published custom story with author_id, `attach_story`, `mark_published_for_story`; asserts author/word_list/filter/upvote count.
- `test/language_app_web/live/listening_game_live_test.exs`: uses `DeepSeek.Fake` (`Fake.set(grade: %{"score" => 90})`), pre-populates `RateLimiter.hit({:listening_grade, user.id}, 30, 300_000)` 30 times to assert rate-limit suppression and `RateLimiter.reset()` retry; `LanguageApp.TestBlockingGradeAdapter` for async/in-flight tests.
- `test/support/`: `fixtures.ex`, `content_fixtures.ex`, `data_case.ex`, `conn_case.ex`, `blocking_grade_adapter.ex`, `storage_stub.ex`.
- Web test rate-limit test expects exact key `{:listening_grade, user_id}` — use same key in API to share/mirror web semantics.

---

## 7. Mobile contract + mock reference

### `/Users/nathan/coding/language_device/app/src/lib/api.contract.test.ts`
Relevant assertions (quoted):
- Community:
  ```ts
  const list = await api.communityStories();
  expect(list.stories.length).toBeGreaterThan(0);
  const story = list.stories[0];
  expect(story.story.id).toBeTruthy();
  expect(story.author_username).toBeTruthy();
  expect(Array.isArray(story.word_list)).toBe(true);
  const before = story.upvotes_count;
  const up = await api.toggleUpvote(story.story.id);
  expect(up.upvoted).toBe(!story.upvoted);
  expect(up.upvotes_count).toBe(before + (up.upvoted ? 1 : -1));
  const down = await api.toggleUpvote(story.story.id);
  expect(down.upvoted).toBe(story.upvoted);
  expect(down.upvotes_count).toBe(before);
  const liked = await api.communityLiked();
  expect(Array.isArray(liked.stories)).toBe(true);
  const levels = await api.communityLevels();
  expect(Array.isArray(levels.levels)).toBe(true);
  ```
  Unauthenticated `communityLiked()` → 401 `ApiError`.
- Custom:
  ```ts
  const rawRes = await fetch(apiUrl('/api/v1/custom/options'), ...);
  expect(rawOpts.voices.length).toBeGreaterThan(0);
  expect(rawOpts.max_story_tokens).toEqual({ min: 30, max: 500, default: 90 });
  expect(rawOpts.credit_cost_per_token).toBe(1);
  ...
  const validation = await api.validateWordList('苹果 香蕉 猫');
  expect(Array.isArray(validation.recognized)).toBe(true);
  expect(validation.recognized.length).toBeGreaterThan(0);
  const list = await api.customRequests();
  expect(typeof list.credits).toBe('number');
  expect(Array.isArray(list.requests)).toBe(true);
  await expect(
    api.createCustomRequest({ kind: 'word_list', format: 'story', hsk_level: 99, max_story_tokens: 10 }),
  ).rejects.toMatchObject({ status: 422 });
  ```
- Listening:
  ```ts
  const catalog = await api.catalog();
  const sentence = catalog.stories[0].chapters[0].sentences[0];
  const fail = await api.gradeListening(sentence.id, 'definitely wrong');
  expect(fail.score).toBeLessThan(80);
  expect(fail.passed).toBe(false);
  const pass = await api.gradeListening(sentence.id, sentence.zhText);
  expect(pass.score).toBeGreaterThanOrEqual(80);
  expect(pass.passed).toBe(true);
  const misses = await api.listeningMisses();
  expect(misses.missed_counts).toBeTruthy();
  expect(Array.isArray(misses.focus_sentence_ids)).toBe(true);
  ```

### `/Users/nathan/coding/language_device/api-mock/src/app.mjs` + `store.mjs` + `content.mjs`
- `VOICES` = 12 `{id, label}` objects identical to `Speech.voice_options` labels; `DEFAULT_VOICE = 'zh-CN-XiaoxiaoNeural'`.
- `serializeCustomRequest/1` keys: `id, title, kind, format, prompt, hskLevel, maxStoryTokens, creditsCharged, vocabPreference, voice, wordList, status, error, storyId, createdAt, updatedAt`.
- Community `serializeCommunityEntry`: `{story, author_username, word_list, upvotes_count, upvoted, created_at}`. `created_at` from story published/community seed.
- `GET /community/levels`: iterates `level = 1..9` and emits `{level, count}` for all 9 levels (zeros included).
- `GET /community/stories`: returns `{stories: [...], liked: viewerId ? listLiked : []}`; `level` omitted/empty → null (all), strict integer parsed; invalid → empty.
- `POST /community/stories/:id/upvote`: 404 `story_not_found` if not in community; response `{upvotes_count, upvoted}` (key order irrelevant).
- `POST /custom/word-list/validate`: reads text aliases `text|word_list_text|word_list|wordList`, optional selected aliases `hsk_level|hskLevel|selected_level|level`; returns
  ```js
  { recognized, unrecognized, hsk_level_hint: { suggested, words: [{word, level}] } }
  ```
  and when selected provided and above words exist adds `selected_level`, `suggested_level`, `above_words`, `above_count`, `message`.
  - Mock `wordListBreakdown` drops non-Han input from both recognized and unrecognized? Check: mock has separate parser; Phoenix `WordPool` recognizes only Han and puts non-Han in unrecognized only if parse keeps it (it doesn't). Docs require `unrecognized: ["qwerty"]` for `"苹果 猫 qwerty 旅游"`; **Phoenix `word_list_breakdown` currently drops `"qwerty"` because `parse_word_list` splits on non-Han.** Risk if contract/app expects non-Han reported; consider splitting input on whitespace/commas for unrecognized preview or accept mismatch (app test only checks recognized length > 0; user-facing "Unrecognized words" for Latin text would differ).
- `POST /custom/requests` validation fields (mock):
  - defaults: kind `word_list` if blank; format `story`; hsk required integer 1..9 field `hsk_level` message `"must be between 1 and 9"`; `max_story_tokens` default 90, 30..500 message `"must be between 30 and 500 tokens"`; vocabPreference default `level`, enum `level|my_words`, error `"is invalid"`; voice default `DEFAULT_VOICE`, must be in `VOICE_IDS` else `"is not an available voice"`; title max 200 `"should be at most 200 character(s)"`; prompt max 2000; kind prompt requires prompt else `"describe the story you want"`; word_list kind calls breakdown on `word_list_text|word_list|wordList` and requires non-empty recognized else `"add at least one Chinese word"`; other kinds parse any word list input.
  - validation error 422 `fields`; terms failure 422 field `terms_accepted` exact context message; credits failure 422 field `credits` exact context message.
  - On success deducts credits, creates request with status `"processing"` (mock), `storyId: null`, `creditsCharged: cost`; responds `201 {request}`.
  - `GET /custom/requests`: limit default 10, mock clamps to 100 (spec says 1..50 — follow spec); sort createdAt desc/id desc; returns `{requests, credits}`.
  - `GET /custom/requests/:id`: owner only else 404 `request_not_found`.
- `POST /listening/grade`: validates `sentence_id` (aliases `sentenceId`) nonblank integer → 422 field `sentence_id`; unknown → 404 `sentence_not_found`; answer must nonblank string else 422 `answer: ["can't be blank"]`; normalized control chars trimmed, >300 graphemes → 422 `answer: ["must be 300 characters or fewer"]`; grades using mock grading (pass threshold 80); persists misses: pass deletes, fail increments `missCount`/`lastScore`; responds `{score, passed}`.
- `GET /listening/misses`: returns `{missed_counts: {"1": n ... "9": n}, focus_sentence_ids: [mobile sentence ids]}` from user's stored misses (all levels, counts per storyLevel).

### Mobile normalization gotchas (`/Users/nathan/coding/language_device/app/src/lib/api.ts`, `components/community/customHelpers.ts`, `lib/types.ts`)
- `CustomStoryRequest` camelCase keys exactly as §2.3, status union `queued|processing|published|failed`; app polls while queued/processing.
- Community entry snake_case: `{story, author_username, word_list, upvotes_count, upvoted, created_at}`; `upvoted` (not `upvoted?`); `created_at` required string in TS type. Full Story payload top-level `story` required (reader opens directly from it, no follow-up fetch).
- Custom options: raw snake_case accepted; normalizes `max_story_tokens` and `credit_cost_per_token`; `voices` passthrough.
- Word-list validation: app normalizes `hsk_level_hint` or `hskLevelHint`; computes hint against selected HSK from `hint.words` (`{word, level}`) and/or `hint.above_words`, plus `hint.suggested_level ?? hint.suggested`. So include `hsk_level_hint: {suggested: max level or null, words: [{word, level}, ...], above_words?: [...]}`; for empty input spec says `hsk_level_hint: null`.
- `POST /custom/requests` body app sends snake_case fields (`kind, format, title, prompt, word_list_text, hsk_level, vocab_preference, voice, max_story_tokens`). Phoenix `create_request` needs mapping `word_list_text` → `word_list` (parse) and blank title/prompt → nil; for `known_words` force word_list `[]`; for `prompt` don't require word_list; prompt blank for non-prompt should become nil.
- Error envelope consumed: non-2xx expects JSON `{error: {code, message, fields?}}` (`ApiError` reads `json.error`). 422 `fields` mapping suggests snake_case changeset keys (`credits`, `terms_accepted`, `kind`, `format`, `title`, `prompt`, `word_list` or `word_list_text`, `hsk_level` or `hskLevel`, `voice`, `max_story_tokens` or `maxStoryTokens`, `vocab_preference` or `vocabPreference`). Phoenix changeset errors are `%{field => [msg]}`; controller should stringify (and maybe alias `word_list`→`word_list_text`? app checks either).
- Story ID scheme §4.4: custom `story id = 1_000_000 + db id`, chapter `10_000_000 + db`, sentence `100_000_000 + db`; upvote route `:id` is mobile ID → decode offset before `toggle_upvote/2`. Community/custom serialized story `id` and nested chapter/sentence IDs must use offsets; `custom request storyId` must match community story's mobile id. Mock uses 9001/9002 for seed-derived demo entries, but real custom stories should use offset.
- Story payload §4.5/Appendix A: camelCase `id, slug, titleZh, titleEn, description, hskLevel, source, status, publishedAt, cast, coverKey, coverUrl, chapters[{id, position, titleZh, titleEn, audioKey, audioDurationMs, sentences[{id, position, zhText, pinyin, enText, speaker, audioKey, englishAudioKey, audioStartMs, audioEndMs, tokens[{position, surface, pinyin, hskLevel, charStart, charEnd, startMs, endMs, dictionaryEntryId}]}]}]`. `coverUrl` must be absolute for community/custom. Raw audio keys stored in DB columns (`audio_url`, `english_audio_url` must not be renamed to `audioKey` until maps; raw key = value). Token `dictionaryEntryId` must be mobile dictionary ID.
- Community `GET /community/stories` with guest: `liked: []`, `upvoted: false` for all; authed: `liked` list from `list_liked_community_stories`. `level` query accepts 1..9 or omitted/`all` (invalid should be handled gracefully by controller; context binary invalid returns empty list).
- Custom request serializer `storyId`: emit mobile offset ID (not DB id) when `story_id` present; `wordList` stored list (JSON already list); `error` stored string/nil (truncate maybe, context already ≤2000); timestamps ISO8601 (Ecto `utc_datetime` `DateTime.to_iso8601/1` yields `Z` without micros). `credits` in list response must be current user balance (`Accounts.get_user/1` or loaded user).
- `GET /custom/requests/:id` owned by current user else 404. `GET /custom/requests` limit clamp 1..50 default 10.

---

## 8. Risks / gotchas summary
1. **No API scaffolding exists** — all `/api/v1` routes/auth/CORS/serializers must be built; no `ContentIds` or serializers yet. Docs §9.2 outlines expected tests.
2. **Complete story tree in community**: `list_community_stories/2`/`list_liked_community_stories/2` only preload `author` + ordered `chapters`; must enrich chapters→sentences→tokens→dictionary_entry without N+1 and preserve offsets/cast/cover/audio.
3. **`created_at` missing from context community entry**; use `story.published_at` (or linked request inserted_at) as serializer `created_at`.
4. **`list_community_hsk_levels/0` returns only levels**; `/levels` needs counts (mock returns all levels 1..9 with 0s).
5. **word_list_breakdown drops non-Han tokens** because `WordPool.parse` splits on non-Han; `"qwerty"` would not appear in `unrecognized` unlike mock/docs example. Consider controller-level handling if strict mock parity required.
6. **`create_request` expects `word_list` not `word_list_text`**; prompt/title "" normalizes to nil; known_words must ignore word_list; terms/credits errors are on pseudo-fields `:terms_accepted`/`:credits`; invalid returns 422 not exceptions. `vocab_preference` only `level|my_words` (legacy `known|learning` accepted only by preferred_words, not changeset).
7. **`voice` is required by Request.changeset** (non-null) but `create_request` fills default; controller must not pass explicit nil after normalize (normalize maps nil→default via `trim_blank`). Invalid voice yields 422 `voice`.
8. **Listening grade answer validation**: use `ListeningGrader.normalize_answer/1` or let `grade/3` return `{:error, :invalid_answer}` → 422 `fields.answer`; distinguish provider errors (`:missing_api_key`, `:timeout`, `{:http_error,...}`, `{:request_failed,...}`, `:invalid_grade`, etc.) → 503 `grader_unavailable` (no provider detail). Rate-limit key `{:listening_grade, user_id}` 30/5min to mirror web; return `Retry-After` seconds (ceil/at least 1).
9. **Official-only listening**: verify DB sentence belongs to published non-custom story (and has zh/en) before grading; translate mobile sentence ID via manifest mapping, not raw DB id. `GET /listening/misses` translate DB IDs back to mobile IDs and filter to seed sentences; counts map integer keys JSON-encodes as strings.
10. **Worker is async**: `create_request/3` returns queued with `story_id: nil`; status transitions happen via Oban `:content` queue (`testing: :manual` in tests). Do not call generation synchronously in controller. On enqueue failure context rolls back credits; map `{:error, {:enqueue_failed, _}}` to 500/503 envelope.
11. **Credits are per-token (max_story_tokens reserved at submit, settled to actual token count after draft; refunded on failure)** — serializer `creditsCharged` reflects DB `credits_charged` (reserved initially, settled later). Tests expect 150 starting credits and 90 cost default.
12. **Rate-limit/live test fixture expectations** must keep web tests passing; sharing `{:listening_grade, user_id}` key means API and web share bucket. `RateLimiter.reset()` in tests.
13. **No Mox** in this repo; fakes are scriptable Agents (`LanguageApp.Content.DeepSeek.Fake`, `Speech.Fake`) configured via `Application.put_env(:language_app, Module, adapter: ...)`. Oban assertions via `Oban.Testing` (`all_enqueued`, `perform_job`).
