# Manual Verification Guide (MVP)

Use this guide to verify the built MVP in a browser, mobile-first. Every DOM id below was checked against the current LiveView/component code. Automated tests cover server-rendered markup and LiveView events; audible playback and highlighting sync still require a real browser check.

**Do not paste API keys or secrets into chat, docs, or commits.** No provider keys are needed for this manual walkthrough: seeded content and audio are local/offline.

## 1. Prerequisites, setup, and start

From the repository root (Elixir `~> 1.17` with compatible Erlang/OTP; no Postgres, no Node.js):

```bash
mix setup
```

`mix setup` runs `deps.get`, `ecto.setup` (`ecto.create`, `ecto.migrate`, `priv/repo/seeds.exs`), `assets.setup`, and `assets.build`.

- [ ] `mix setup` completes without errors.
- [ ] Seeding output shows the HSK dictionary import (~11,008 unique entries) and 18 restored seed stories (2 per HSK 1–9).
- [ ] `.env` is **not** required for setup or for this manual walkthrough. If regenerating content, `config/runtime.exs` loads a git-ignored `.env` via Dotenvy (existing shell variables take precedence).

Reset the local dev database and re-seed (destructive for local users/progress):

```bash
mix ecto.reset
```

Optional content commands:

```bash
mix content.import_hsk                              # offline, idempotent HSK import
mix content.generate_stories --levels 1-9 --count 2 # real pipeline; paid APIs
```

- `mix content.import_hsk` is offline and idempotent.
- `mix content.generate_stories` invokes real DeepSeek and Azure Speech APIs. With the committed seed manifest already containing 18 stories, running it **without `--force`** skips all 18 slots and makes no paid API calls. Use `--force` only when you intend to regenerate and have `DEEPSEEK_API_KEY`, `AZURE_SPEECH_KEY`, `AZURE_SPEECH_REGION`, and Python 3 available.

Environment variable names used by the app (values never documented):

- Content generation: `DEEPSEEK_API_KEY`, `DEEPSEEK_BASE_URL` (default `https://api.deepseek.com`), `DEEPSEEK_MODEL` (default `deepseek-flash`), `DEEPSEEK_VERIFIER_MODEL` (default `deepseek-v4-pro`), `AZURE_SPEECH_KEY`, `AZURE_SPEECH_REGION`, `AZURE_SPEECH_VOICE` (default `zh-CN-XiaoxiaoNeural`), `AZURE_TTS_SCRIPT` (optional script path override).
- Production/runtime: `SECRET_KEY_BASE`, `PHX_HOST`, `DATABASE_PATH`, `POOL_SIZE`, `PORT`, `PHX_SERVER`, `DNS_CLUSTER_QUERY`, `R2_ACCOUNT_ID`, `R2_BUCKET`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`.
- Test only: `MIX_TEST_PARTITION`.

**How seeded content works offline:** `priv/repo/seeds.exs` imports `priv/data/hsk_words.json` into `dictionary_entries` and restores `priv/repo/seed_data/stories.json` (stories, chapters, sentences, tokens, audio keys, cover keys). The 370 MP3 files and 18 SVG covers live under `priv/static/uploads/seed/` and are served locally at `/uploads/seed/...` by `LanguageApp.Storage.Local`. No external API or CDN is required.

Start the app:

```bash
mix phx.server
```

Open [http://localhost:4000](http://localhost:4000). (`iex -S mix phx.server` also works.) For the mobile-first checks, open browser DevTools device toolbar (e.g. iPhone SE 375×667 and iPhone 14 Pro 393×852).

## 2. Test account

There is **no seeded user or default password**. Create an account in the browser:

1. Open [`/users/register`](http://localhost:4000/users/register) (or click "Sign in" on `/` and then "Create an account").
2. Pick your own username and password. Usernames are trimmed/lowercased, 3–30 characters, `[a-z0-9_]` only. Passwords must be 8–128 characters; confirmation must match. Suggested: a username like `owner_check` and a password only you choose.

- [ ] `#registration-form` shows `#registration-submit`; submitting valid input logs you in, redirects to `/`, and shows flash "Welcome, `<username>`! Your account is ready." (`#flash-info`).
- [ ] On `/`: `#library-greeting` includes your username; `#library-account-link` links to `/account`; `#bottom-nav` shows `#nav-account[href='/account']`.
- [ ] Invalid registration (short username/password, mismatched confirmation, duplicate username) re-renders `#registration-form` with `.text-error` and status 422; no account is created.

## 3. Library (`/`)

Open `/`. As a guest (use a private window or log out first):

- [ ] `#library-page`, `#library-header`, `#hsk-filters` render inside the app shell with `#bottom-nav` (`#nav-library`, `#nav-vocab`, `#nav-settings`, `#nav-account[href='/users/log-in']` when signed out).
- [ ] `#hsk-filters` has exactly `#filter-hsk-all` plus discrete pills `#filter-hsk-1` through `#filter-hsk-9` (no HSK 0, no grouped bands).
- [ ] `#library-count` says **18 stories**. `#story-grid` shows 18 cards `#story-card-<id>` in a 2-column grid.
- [ ] Every card shows a cover image `#story-cover-<id>` from `/uploads/seed/covers/hskN-M.svg`, the HSK badge text `HSK N`, `#story-title-en-<id>`, `#story-title-zh-<id>`, and `#story-meta-<id>` = `3 chapters`.
- [ ] Guest header shows `#library-sign-in[href='/users/log-in']`; no Continue badges/progress bars are shown.

Expected seeded titles (two per level; some English titles repeat across levels, so check Chinese title/level):

| HSK | Story titles |
|---:|---|
| 1 | 我的家 / My Family; 我的一天 / My Day |
| 2 | 妈妈的生日礼物 / Mother's Birthday Gift; 我的小猫 / My Little Cat |
| 3 | 妈妈的生日礼物 / Mom's Birthday Gift; 最好的爸爸 / The Best Dad |
| 4 | 一个重要的计划 / An Important Plan; 朋友的钱包 / My Friend's Wallet |
| 5 | 回家吃饭 / Going Home for Dinner; 公园里的字 / The Writing in the Park |
| 6 | 旧书店的灯光 / The Light of the Old Bookstore; 心里的灯 / The Lamp in the Heart |
| 7 | 旧书店里的信 / The Letter in the Old Bookshop; 旧书店里的纸条 / The Paper Note in the Old Bookshop |
| 8 | 修钟的老人 / The Old Man Who Repaired Clocks; 旧书店里的灯 / The Light of the Old Bookstore |
| 9 | 老街的旧书店 / The Old Bookshop on the Old Street; 旧书店里的信 / The Letter in the Old Bookshop |

Filter checks:

- [ ] Click `#filter-hsk-1`. It gets `aria-pressed="true"`, `#filter-hsk-all` becomes `false`, `#library-count` says **2 stories**, and only HSK 1 cards remain.
- [ ] Repeat for HSK 2–9; every level shows exactly 2 stories and matching HSK cards.
- [ ] Click `#filter-hsk-all`; all 18 stories return and count says **18 stories**.

Continue/progress checks (signed in):

- [ ] Open any story, switch to chapter 2 (and optionally play/next a sentence), then return to `/`.
- [ ] That card shows `#story-continue-<id>` ("Continue"), `#story-progress-<id>` (role `progressbar`, `aria-valuenow` > 0), `#story-progress-label-<id>` with a percentage, and `#story-meta-<id>` showing the saved chapter position (e.g. `Chapter 2 of 3`).
- [ ] Stories without progress still show `3 chapters` and no Continue badge.
- [ ] Filtering by HSK preserves Continue state.
- [ ] While signed out, no Continue badge/progress is shown even for stories you read earlier.

## 4. Reader (`/stories/:id`)

Open a story from the Library (e.g. HSK 1 "我的家"). Use a story with audio (all seeded stories have audio).

### Layout and chapter navigation

- [ ] `#reader-page` renders with `#reader-top-bar`, `#reader-back-link[href='/']`, `#reader-progress-label` = `1/3`, `#reader-settings-button` ("Aa"), `#reader-story-title`, `#reader-story-title-en`, and `#reader-story-title` shows the Chinese title.
- [ ] Default data attributes on `#reader-page`: `data-pinyin-mode="smart"`, `data-show-english="false"`, `data-tone-colors="true"`, `data-theme="dark"`, `data-font-size="medium"`, `data-playback-speed="1.0"`.
- [ ] `#chapter-tabs` contains 3 tabs `#chapter-tab-<chapter_id>`; the active one has `aria-selected="true"`. `#reader-chapter-position` says `Chapter 1 / 3`; `#reader-chapter-title` shows the chapter title.
- [ ] `#reader-sentences` contains `#sentence-<sentence_id>` blocks; tokenized words are `#token-<token_id>` buttons. No `#sentence-<id>-en` is shown while Show English is off.
- [ ] Click another chapter tab: `aria-selected`/`aria-current` move, `#reader-progress-label` (e.g. `2/3`) and `#reader-chapter-position` update, and the sentence list changes. Progress is saved for signed-in users (see below).

### Display settings sheet

Tap `#reader-settings-button` to open `#reader-settings-sheet` (close with `#reader-settings-close` or `#reader-settings-backdrop`).

- [ ] **Pinyin off** (`#pinyin-mode-off`): `#reader-page[data-pinyin-mode="off"]`; all `#token-*-pinyin` spans are hidden (`aria-hidden="true"`, empty text).
- [ ] **Pinyin smart** (`#pinyin-mode-smart`, default): `#reader-page[data-pinyin-mode="smart"]`; unknown words show pinyin, words marked `known` hide pinyin. Test by marking a word known in the word sheet (see below): its pinyin disappears in smart mode.
- [ ] **Pinyin full** (`#pinyin-mode-full`): pinyin appears for every token that has pinyin, including known words.
- [ ] **Tone colors** (`#tone-colors-toggle`): with `data-tone-colors="true"`, tokens have tone colors (tone 1 sky, 2 emerald, 3 amber, 4 rose; neutral/default elsewhere). Toggle off: `data-tone-colors="false"`, no tone color classes.
- [ ] **Show English** (`#show-english-toggle`): `data-show-english="true"`; translation paragraphs `#sentence-<id>-en` appear below sentences; toggle off hides them.
- [ ] **Text size** (`#font-size-small`, `#font-size-medium`, `#font-size-large`, `#font-size-xlarge`): `data-font-size` updates and sentence text visibly resizes (xl / 2xl / 3xl / 4xl).
- [ ] **Theme** (`#theme-light`, `#theme-warm`, `#theme-dark`): `#reader-page[data-theme]` updates and the page surface changes immediately.
- [ ] **Playback speed** (`#speed-option-0-5`, `#speed-option-0-75`, `#speed-option-1-0`, `#speed-option-1-25`, `#speed-option-1-5`, `#speed-option-2-0`): `#reader-page[data-playback-speed]`, `#audio-player[data-speed]`, `#audio-speed-button` label, and `#settings-speed-label` update (e.g. `1.25×`).
- [ ] **Signed-in persistence**: after changing settings in the sheet, reload the page (or open `/settings`): the saved values are still selected. Reader settings save immediately; there is no Save button in the reader sheet.
- [ ] **Guest behavior**: signed-out visitors get the same live controls plus `#reader-settings-guest-note` ("Sign in to save these reading preferences."). Changes apply for the current page session but are not written to the database; on reload pinyin/English/font/speed reset to defaults (the layout theme may remain in browser `localStorage`).

### Word sheet and vocabulary marking

Tap any token `#token-<id>` (a Chinese word inside a sentence).

- [ ] `#word-sheet` bottom sheet opens with `#word-sheet-surface` (Hanzi), `#word-sheet-pinyin`, `#word-sheet-hsk` (`HSK N` when the token has an HSK level), and `#word-sheet-definitions` listing English definitions.
- [ ] `#word-sheet-status` initially says `Not saved yet`. Close via `#word-sheet-close` or `#word-sheet-backdrop`.
- [ ] **Signed in**: buttons `#mark-learning-button` (Learning), `#mark-known-button` (Known), `#mark-needs-practice-button` (Practice) are present. Tap Known: flash shows `Marked “<word>” as known.`; `#word-sheet-status` becomes `Known`; button gets `aria-pressed="true"`; token `#token-<id>` gets `data-status="known"` and a status tint. Tap Practice: status `needs_practice`, token `data-status="needs_practice"`, flash confirms. Tap Learning: status `learning`, `data-status="learning"`. Reopening the token shows the persisted status.
- [ ] **Guest**: definitions still show, but instead of mark buttons `#word-sheet-sign-in` and `#word-sheet-sign-in-link[href='/users/log-in']` appear.
- [ ] Fallback with no dictionary entry: signed-in users would see `#word-sheet-no-entry`; an empty definitions list shows `#word-sheet-no-definition`. (Seeded stories validate all tokens to dictionary entries, so this is an edge-case fallback.)

### Audio player, speed, and highlighting sync

The sticky player `#audio-player` appears above the bottom nav (`#bottom-nav`) whenever the chapter has sentences.

- [ ] `#audio-player` has `data-has-audio="true"` and `data-sentence-id` set to the current sentence; `#reader-audio` has a local `src` like `/uploads/seed/audio/<slug>/chapter-1/sentence-1.mp3`.
- [ ] Controls render: `#audio-play-button`, `#audio-prev-button` (disabled on first sentence), `#audio-next-button` (disabled on last sentence), `#audio-speed-button`, `#audio-progress`, `#audio-progress-fill`, `#audio-time-current`, `#audio-time-total`, `#audio-chapter-label` (`Chapter 1/3`), `#audio-sentence-label` (`1/<count>`).
- [ ] Tap `#audio-play-button`: audio is audible, `#audio-player[data-playing="true"]`, button aria-label switches to "Pause audio", `#audio-time-current` and `#audio-progress-fill` advance, and `#audio-play-button` toggles back to pause.
- [ ] While playing, the spoken token in the current sentence gets `data-active="true"` (highlighted background/ring) in sync with the audio. Verify across several words and at least one multi-syllable word.
- [ ] Let a sentence finish: it auto-advances to the next sentence and keeps playing; on the last sentence of the chapter it stops (`data-playing="false"`).
- [ ] Tap `#audio-next-button` / `#audio-prev-button`: current sentence block (`#sentence-<id>` with `data-current="true"`), `#audio-player[data-sentence-id]`, `#audio-sentence-label`, and audio `src` update; playback state follows the controls. Clicking any sentence block `#sentence-<id>` also selects and plays that sentence when audio exists.
- [ ] Tap `#audio-speed-button`: speed cycles `0.5 → 0.75 → 1 → 1.25 → 1.5 → 2 → 0.5`; button label, `#audio-player[data-speed]`, and `#reader-page[data-playback-speed]` update, and playback rate changes audibly. Signed-in changes persist after reload.
- [ ] Click/tap `#audio-progress`: playback seeks within the current sentence and time/fill update. `#audio-time-total` shows the current sentence duration.
- [ ] If a sentence has no audio (not the case for seeded stories; e.g. after generating incomplete content), `#audio-player[data-has-audio="false"]`, `#audio-missing` appears, and play/prev/next are disabled.

**iOS/Safari caveat:** iOS blocks audio before a user gesture. The `.ReaderAudio` hook attempts to unlock `<audio>` on the first pointer/touch gesture (muted play), then plays on the play toggle. If audio does not start on first tap, tap `#audio-play-button` again; check the device silent switch/volume and test on a real iPhone/Safari if possible. Backgrounding, phone calls, or lock screens can pause audio; return to the app and tap play. Automated tests only assert markup/data attributes/hook wiring, not audible playback.

### Reading progress persistence

- [ ] **Signed in**: opening `/stories/:id` creates/updates progress. Selecting chapters/sentences and playing updates the saved position; library card shows Continue/progress; reopening the story resumes at the saved chapter and sentence (`#reader-page[data-chapter-id]`/`data-sentence-id`, active chapter tab).
- [ ] Navigating to the final sentence of the story marks it completed (`percent_complete = 100`, `completed_at` set); Account stats reflect completed vs in-progress.
- [ ] **Guest**: reading/audio works, but no progress is written; reload starts at chapter 1/sentence 1, Library has no Continue state, and Account/Vocab routes redirect to login.
- [ ] Opening a missing or draft story URL (e.g. `/stories/999999`) redirects to `/` with flash "Story not found." (this is an error path, not seeded).

## 5. Vocabulary (`/vocab`)

Requires login. First check an empty/new account, then mark words from the reader (at least one **Unknown/Practice** and one **Known**; optionally one **Learning**).

Empty state:

- [ ] `#vocab-page`; `#due-count` = `0`; `#saved-count`, `#learning-count`, `#known-count` = `0`; `#start-review-link` is disabled ("All caught up — nothing due"); `#vocab-empty` says "No saved words yet".

After marking words in the reader:

- [ ] `#saved-count` equals number of saved words; `#learning-count` and `#known-count` reflect statuses; `#due-count` equals words with status `learning`/`needs_practice` and `due_at <= now` (newly marked learning/practice words are due immediately).
- [ ] When due count > 0, `#start-review-link` is a link to `/vocab/review` with label "Start review" and due badge; when 0 it is a disabled button.
- [ ] `#vocab-list` cards `#vocab-word-<dictionary_entry_id>` show Hanzi (`simplified`), pinyin, definitions (up to two), HSK badge, status badge, due label (`Due now`, `Not scheduled`, or a relative due time), and interval label when previously reviewed.
- [ ] Card actions: `#mark-known-<entry_id>` is shown when status is not `known`; `#mark-practice-<entry_id>` is shown when status is not `needs_practice`. Click Known: status badge/counts update, button switches to Practice only, and the word leaves the due list unless scheduled otherwise. Click Practice: status becomes `Needs practice`, due becomes `Due now`, `#due-count` increments, and button switches to Known only.
- [ ] Status filter buttons `#vocab-filter-all`, `#vocab-filter-needs_practice`, `#vocab-filter-learning`, `#vocab-filter-known` show counts and `aria-pressed`; clicking one filters `#vocab-list` to matching cards (e.g. Known shows only known cards).
- [ ] Search `#vocab-search` (form `#vocab-search-form`, 200 ms debounce): search by Hanzi (e.g. a saved word), pinyin with tone marks (e.g. `píng` matches `píng guǒ`; pinyin matching is diacritic-sensitive, so unaccented `ping` is not guaranteed), or English definition (case-insensitive). Results filter live; clearing restores all saved words.
- [ ] Searching/filtering to no matches shows `#vocab-empty` "No matching words" and `#vocab-reset-filters`; clicking it resets filter/search and restores the full list.

## 6. Flashcards (`/vocab/review`)

Requires login. Have at least two due words (mark words as Practice/Learning in the reader or via `/vocab`).

Empty state (no due words):

- [ ] `#flashcards-page`, `#flashcards-back-link[href='/vocab']`, `#flashcard-empty` ("No words due"), `#flashcards-empty-back-link[href='/vocab']`; no `#flashcard`.

Active session:

- [ ] `#flashcard-progress` says `Reviewed 0 of <N>`; `#flashcard-remaining` shows remaining count; `#flashcard` shows the Hanzi and "Tap to reveal"; `#show-answer-button` is present; rating buttons are not shown yet.
- [ ] Tap `#flashcard` or `#show-answer-button`: pinyin and up to three English definitions appear; `#flashcard-ratings` shows `#rate-again`, `#rate-hard`, `#rate-good`, `#rate-easy`, each with an interval preview label (first-review previews: Again `10m`, Hard `12h`, Good `1d`, Easy `4d`; previews derive from current SRS state).
- [ ] Click `#rate-good` (or any rating): the card advances to the next due word, answer is hidden again, `#flashcard-progress`/`#flashcard-remaining` update, and questions don't reappear in the same session (queue snapshot up to 50 due words).
- [ ] Verify scheduling by rating different words and then checking `/vocab` card labels after the session:
  - Again: status `needs_practice`, due in ~10 minutes, reps reset to 0, lapses +1, ease −0.20.
  - Hard: first review `0.5d` (later reviews `interval × 1.2`, minimum 1 day), status `learning`, ease −0.15.
  - Good: first review `1d` (later reviews `interval × ease`, minimum 1 day), status `learning`, ease unchanged.
  - Easy: first review `4d` (later reviews `interval × ease × 1.3`, minimum 4 days), status `learning`, ease +0.15.
- [ ] After reviewing all due words: `#flashcard-summary` ("Review complete") with counts `#summary-again-count`, `#summary-hard-count`, `#summary-good-count`, `#summary-easy-count`; `#flashcards-summary-back-link` returns to `/vocab`.
- [ ] Back on `/vocab`, rated words are no longer due (unless an Again 10-minute step has elapsed); `#due-count` decreases accordingly; `/vocab/review` shows `#flashcard-empty` until something becomes due again.
- [ ] `#flashcards-back-link` returns to `/vocab` at any time without rating.

## 7. Settings (`/settings`) and theme

Requires login. From the bottom nav or `/account` quick link.

- [ ] `#settings-page`, `#settings-form`; saved/default controls render: `#pinyin-mode-off/smart/full` (smart default), `#tone-colors-input` checked by default, `#show-english-input` unchecked by default, `#theme-dark/warm/light` (dark default), `#font-size-small/medium/large/xlarge` (medium default), speed presets `#playback-speed-preset-0-5`, `-0-75`, `-1-0`, `-1-25`, `-1-5`, `-2-0`, custom `#playback-speed`, and `#save-settings-button`.
- [ ] `#traditional-note` shows Traditional Chinese with a "Phase 2" badge and lock icon (not selectable).
- [ ] Clicking option chips/checkboxes updates selected/`aria-pressed`/checked state; changing theme previews immediately via `set-theme`, but **does not persist** until Save.
- [ ] Click `#save-settings-button`: flash "Settings saved." (`#flash-info`), theme applies to layout, and reloading `/settings` shows the saved values active.
- [ ] Invalid custom speed outside the form's 0.5–2.0 range (or e.g. `99`) shows `.text-error` under `#settings-form` and is not persisted (the backend accepts `0.25 < speed <= 3.0`, while the form constrains 0.5–2.0).
- [ ] Open `/stories/:id` after saving: settings match on `#reader-page` data attributes and controls (pinyin mode, English, tone colors, theme, font size, speed).
- [ ] Theme persists in the browser via `localStorage` key `phx:theme` (pre-paint script in `root.html.heex` applies it on load).

## 8. Account, logout, login, and protected routes

- [ ] While signed out, navigate directly to `/vocab`, `/vocab/review`, `/settings`, and `/account`: each redirects to `/users/log-in` with flash "You must log in to access this page."
- [ ] After logging in from that redirect, you return to the originally requested path (for GET routes, e.g. `/vocab`); otherwise login redirects to `/` with flash "Welcome back, `<username>`!".
- [ ] Wrong password or unknown username shows status 422, stays on `#login-form`, and flashes "Invalid username or password." (same message for both).
- [ ] Signed-in users visiting `/users/log-in` or `/users/register` are redirected to `/`.
- [ ] Auth pages (`/users/log-in`, `/users/register`) hide `#bottom-nav` and still render `#flash-group`.
- [ ] `/account` renders `#account-page`, `#account-avatar`, `#account-username`, `#account-member-since`, stats `#account-words-saved`, `#account-words-known`, `#account-stories-completed`, `#account-stories-in-progress`, quick links `#account-vocab-link` and `#account-settings-link`, and `#logout-form` with `#logout-button`.
- [ ] Stats update after activity: marking words updates saved/known; opening a story creates an in-progress record; reaching the final sentence marks it completed (moves from In progress to Stories completed). Note: opening a story while signed in counts as "In progress" even before audio is played.
- [ ] Click `#logout-button`: log out, redirect to `/` with flash "Logged out successfully.", `#nav-account` links to `/users/log-in`, Library no longer shows Continue, and protected routes redirect to login again.
- [ ] Register/login again: existing progress, vocabulary, and settings are still there (per-user SQLite persistence).

## 9. Mobile viewport checks

Use DevTools device toolbar (e.g. 375×667 and 393×852) and optionally a real phone.

- [ ] `<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">` is present; layout is a single centered column (`max-w-2xl`).
- [ ] No unintended page-level horizontal scrolling on `/`, `/stories/:id`, `/vocab`, `/vocab/review`, `/settings`, `/account`, or auth pages. `#hsk-filters` and `#chapter-tabs` scroll horizontally inside their own strips (hidden scrollbar).
- [ ] `#bottom-nav` is fixed at the bottom with safe-area padding; Library uses 2 columns and cards remain readable; last content is not hidden behind nav (`pb-28` shell padding).
- [ ] Reader `#audio-player` sits above `#bottom-nav` without overlapping it; with a large font (`xlarge`) text wraps cleanly and the audio player/sheet still work.
- [ ] `#word-sheet` and `#reader-settings-sheet` fit the viewport, can scroll if needed, and close buttons/backdrops are tappable (safe-area bottom padding present).
- [ ] Touch targets are comfortably tappable (pills/tabs/nav/buttons use `min-h-11`/44px-ish sizing); no hover-only affordances are required to use any feature.
- [ ] All three themes (dark/light/warm) have readable contrast on key screens, including flash messages and disabled controls.

## 10. Automated verification

Run from repo root.

### Test and format checks

- [ ] `mix test` — currently **365 tests, 0 failures**. Uses the git-ignored SQLite test DB `language_app_test.db`, ExUnit/LiveView tests, and fake DeepSeek/Speech adapters; no paid APIs are called.
- [ ] `mix format --check-formatted` — exits 0.
- [ ] `mix precommit` — runs `compile --warnings-as-errors`, `deps.unlock --unused`, `format`, and `test`. Note this alias **writes** formatted files and may modify `mix.lock`; don't run it if you need an untouched working tree.

Focused suites:

```bash
mix test test/language_app/storage_test.exs test/language_app/storage/r2_test.exs test/language_app/storage/sig_v4_test.exs
mix test test/mix/tasks/content_tasks_test.exs
```

### HSK import and seed DB counts

- [ ] `mix content.import_hsk` is idempotent and prints:
  - source records `11,092`; unique entries `11,008`; duplicate keys merged `82` (`84` extra rows); database matched `11,008`.
  - Per HSK level after duplicate merge: HSK 1 `500`, HSK 2 `753`, HSK 3 `957`, HSK 4 `987`, HSK 5 `1,063`, HSK 6 `1,127`, HSK 7 `1,864`, HSK 8 `1,879`, HSK 9 `1,878`.
  - (Raw source-row counts before merge are `500 / 772 / 973 / 1,000 / 1,071 / 1,140 / 1,879 / 1,879 / 1,878` as documented in `priv/data/README.md`; the merged counts are lower because duplicates are merged to their minimum HSK level.)

- [ ] Dev DB counts after `mix setup` (read-only SQLite check; fresh DB has 0 users):

```bash
sqlite3 'file:language_app_dev.db?mode=ro' "
select 'dictionary_entries', count(*) from dictionary_entries
union all select 'stories', count(*) from stories
union all select 'published_stories', count(*) from stories where status = 'published'
union all select 'chapters', count(*) from chapters
union all select 'sentences', count(*) from sentences
union all select 'tokens', count(*) from tokens
union all select 'users', count(*) from users;"
```

Expected: `dictionary_entries 11008`, `stories 18`, `published_stories 18`, `chapters 54`, `sentences 316`, `tokens 4220`, `users 0` on a fresh setup. Per-level published stories should each be `2`:

```bash
sqlite3 'file:language_app_dev.db?mode=ro' \
  "select hsk_level, count(*) from stories where status='published' group by hsk_level order by hsk_level;"
```

- [ ] `mix content.generate_stories --levels 1-9 --count 2` (without `--force`) with the current manifest reports `generated: 0`, `skipped: 18`, `failed: 0` and makes no provider calls. Do not pass `--force` unless you intend to spend API calls and have keys configured.
- [ ] Seed asset counts: 18 SVG covers under `priv/static/uploads/seed/covers/`, 54 chapter MP3s and 316 sentence MP3s under `priv/static/uploads/seed/audio/`.

### Storage / R2 presign checks

Dev/test uses `LanguageApp.Storage.Local` (`/uploads/<key>` plain local URLs, not authenticated). Production switches to `LanguageApp.Storage.R2` when the four `R2_*` variables are set; URLs are SigV4 presigned GET/PUT URLs (default TTL 1 hour) for the private bucket, and there is no public base URL.

- [ ] Local signed URL smoke (no network):

```bash
mix run -e 'IO.puts(LanguageApp.Storage.signed_get_url("seed/covers/hsk1-1.svg"))'
# expected: /uploads/seed/covers/hsk1-1.svg
```

- [ ] Offline R2 presign structure check (dummy credentials, no network call):

```bash
mix run -e 'IO.puts(LanguageApp.Storage.R2.signed_get_url("seed/covers/hsk1-1.svg", config: [account_id: "acct", bucket: "bucket", access_key_id: "key", secret_access_key: "secret"], expires_in: 900, now: ~U[2026-01-01 00:00:00Z]))'
```

Expected output starts with `https://acct.r2.cloudflarestorage.com/bucket/seed/covers/hsk1-1.svg?X-Amz-Algorithm=AWS4-HMAC-SHA256` and includes `X-Amz-Credential=key%2F20260101%2Fauto%2Fs3%2Faws4_request`, `X-Amz-Date=20260101T000000Z`, `X-Amz-Expires=900`, and `X-Amz-Signature=...`.

- [ ] Targeted storage tests pass: `mix test test/language_app/storage_test.exs test/language_app/storage/r2_test.exs test/language_app/storage/sig_v4_test.exs`.
- [ ] With real R2 credentials, verify presigned GETs actually fetch stored objects and presigned PUTs upload; that end-to-end check is not run in tests and requires a live private bucket. Note: a current local `.env` may contain `R2_PUBLIC_BASE_URL`, but the app does not read it.

### HTTP smoke (optional, server running)

With `mix phx.server` running in another terminal:

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://localhost:4000/
# expected: 200

curl -sI http://localhost:4000/uploads/seed/covers/hsk1-1.svg | head -n 1
# expected: HTTP/... 200 OK

curl -sI -H 'Range: bytes=0-1' \
  http://localhost:4000/uploads/seed/audio/hsk1-1/chapter-1/sentence-1.mp3 | grep -E 'HTTP/|Content-Type|Content-Range'
# expected: 206 Partial Content (or 200 with audio/mpeg), with Content-Range for the range request
```

## 11. Known limitations and deferred phase-2 items

- **Traditional Chinese**: not available; `/settings` shows a locked "Traditional Chinese — Phase 2" note. Displays Simplified Chinese only.
- **Custom stories / photo import / OCR**: not implemented (no submission screen, no OCR/import pipeline UI).
- **Conversation practice / pronunciation assessment**: not implemented.
- **Monetization/billing**: out of scope for MVP; no paywall or "free stories" counter.
- **Automated verification only**: no human/native-speaker review gate. `verification_status: "passed"` means deterministic validation + independent AI verifier passed (score/notes stored); spot-check story quality and audio periodically. Do not label content as human-reviewed.
- **R2 local vs production**: dev/test uses unauthenticated local `/uploads/...` files under `priv/static/uploads`; production uses private R2 presigned URLs requiring real `R2_*` credentials. No deployment configuration (e.g. Fly.io) is committed in the repo yet. `R2_PUBLIC_BASE_URL` is unused.
- **Audio sync browser check**: automated tests verify player markup, data attributes, LiveView playback state, and progress persistence, but cannot verify audible audio, word-highlight timing, or iOS Safari gesture/autoplay behavior. Verify manually, especially on iOS Safari.
- **No content admin UI**: Oban workers for generation/audio/verification exist and are tested, but there is no UI to submit or manage generated stories; seed content is restored from the manifest.
- **No in-app attribution/licensing screen**: CC-CEDICT/HSK attribution notices exist in `priv/data/ATTRIBUTION.md` and must be surfaced in the product before public launch (CC BY-SA 4.0 requires attribution and share-alike for derived dictionary data).
- **Auth scope**: username + password only; no email, password reset, or account recovery flows.
- **Offline**: seeded content is served locally and works offline from local DB/assets, but there is no PWA/offline app shell or audio caching.
- **No human/seed test account**: create your own account at `/users/register`; no default password exists.
