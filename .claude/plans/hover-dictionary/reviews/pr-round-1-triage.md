# PR round 1 triage — CodeRabbit review

Feedback: `pr-round-1-feedback.json` (11 inline threads + 2 summary findings).

| Thread / Finding | file:line | author | Verdict | Evidence / task |
|---|---|---|---|---|
| PRRT_kwDOWW0Hzs7K6FtE / 5110879871 | assets/js/hover_dictionary.js:185 | coderabbitai | real | Focusin did not clear hide timer; A→B focus could hide B. Cleared hide timer before showing; regression probe unavailable in ExUnit but logic fixed. |
| PRRT_kwDOWW0Hzs7K6FTH / 5110879878 | assets/js/hover_dictionary.js:197 | coderabbitai | real | Focusout returned early when desktopHover false even for active keyboard-opened card. Now allows blur cleanup when `activeToken === token`. |
| PRRT_kwDOWW0Hzs7K6FtL / 5110879884 | assets/js/hover_dictionary.js:263 | coderabbitai | real | Popover mouseenter only cleared hide timer; pending show for another token could replace card. Now clears show timer too. |
| PRRT_kwDOWW0Hzs7K6FtO / 5110879887 | assets/js/hover_dictionary.js:325 | coderabbitai | real | Tall-card fallback could overlap token. Positioning now picks the side with more room and constrains max-height to available side; never covers token. |
| PRRT_kwDOWW0Hzs7K6FtR / 5110879890 | reader_components.ex:615 | coderabbitai | real | Word sheet had no viewport max-height/scroll on mobile. Added fixed close button + `max-h-[calc(85dvh-2.5rem)] overflow-y-auto overscroll-contain` body; test added. |
| PRRT_kwDOWW0Hzs7K6FtS / 5110879893 | word_breakdown.ex:83 | coderabbitai | real | Card dedupe ignored reading; keys now include pinyin (`e<id>|surface|pinyin` / `s|surface|pinyin`), and broadcast updates re-key tokens/cards. |
| PRRT_kwDOWW0Hzs7K6FtV / 5110879897 | word_breakdown.ex:157 | coderabbitai | real | HSK/SQLite pinyin can be concatenated (`yínháng`). Alignment now uses `LanguageApp.Practice.Pinyin.syllables_from_text_and_pinyin/2`, handling tone marks, concatenation, erhua; tests added. |
| PRRT_kwDOWW0Hzs7K6FtW / 5110879898 | word_breakdown.ex:238 | coderabbitai | real | CEDICT fallback keyed only by surface shared results across readings. Added `Cedict.lookup_many_by_reading/1` and keyed pairs by `{term, reading}`; tests added. |
| PRRT_kwDOWW0Hzs7K6FtZ / 5110879903 | word_breakdown.ex:268 | coderabbitai | real | Character dictionary selection dropped candidates before reading known. Retains sorted candidates and chooses matching contextual reading first; tests added. |
| PRRT_kwDOWW0Hzs7K6Ftb / 5110879906 | priv/data/licenses/makemeahanzi-LICENSE.txt:49 | coderabbitai | real | LGPLv3 incorporates GPLv3. Added `priv/data/licenses/GPL-3.0.txt` and references in ATTRIBUTION.md, README.md, `/attribution`. |
| PRRT_kwDOWW0Hzs7K6Ftd / 5110879908 | scripts/generate_hanzi_components.py:88 | coderabbitai | real | Removed unpinned master fallback, hardcoded /tmp, blind exception; script verifies pinned source SHA-256 for cached/downloaded bytes, uses in-memory decode, and has a unit test. |
| Summary: hint errors for 鸟/麦 | priv/data/hanzi_components.json | coderabbitai | real | Added `HINT_OVERRIDES` in generator (`鸟`→鳥, `麦`→麥) and regenerated JSON; hash updated in README; Python test covers overrides. |
| Summary: simplified-character decompositions (e.g. 扬/汤 list 昜) | priv/data/hanzi_components.json | coderabbitai | deferred | Upstream makemeahanzi/Unihan IDS artifacts for some simplified characters; full simplified IDS remap is a larger dataset project beyond this PR. Recorded as follow-up in ship report/reply. |

All inline threads are real and fixed in the next commit. The simplified-decomposition finding has no resolvable thread and is documented as a deferred follow-up in a top-level PR comment.
