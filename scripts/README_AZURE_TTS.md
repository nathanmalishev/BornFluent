# Azure AI Speech TTS with WordBoundary timings

> Runtime note: practice **word** model audio uses Azure TTS REST directly from
> Elixir (`LanguageApp.Practice.WordAudio`, no Python) — this script is only for
> the dev/content pipeline that needs WordBoundary timings. Optional offline
> reference pitch contours are documented in `scripts/README_PITCH_REFERENCE.md`.

Prototype/verified approach for generating Mandarin sentence audio plus
token-level timings for reader highlighting with `zh-CN-XiaoxiaoNeural`.

**Files**

- `scripts/azure_tts_timing.py` — synthesis + timing extraction CLI
- Sample output from a real Azure run: `/tmp/azure_tts_auto/timings.{json,mp3}`,
  `/tmp/azure_tts_sdk.json`, `/tmp/azure_tts_ws.json` (temporary, not in repo)

## TL;DR: what works

1. **Azure Speech SDK (preferred):** `SpeechSynthesizer.synthesis_word_boundary`
   yields `WordBoundary` events with `audio_offset` (100 ns ticks), `duration`
   (Python SDK: `timedelta`), `text`, `text_offset`, and `word_length` (character
   counts). The SDK also emits punctuation boundary events; the script keeps
   only `Word` boundaries.
2. **Raw WebSocket protocol (verified):** the same events are returned as
   `Path:audio.metadata` text frames using the Azure Speech v1 WebSocket
   endpoint. A dependency-free stdlib Python implementation is built into the
   script as a fallback (`--backend websocket`), and produces the same timings
   as the SDK.
3. **Plain REST `POST /cognitiveservices/v1` does NOT return timings.** Verified
   with `curl`: `200 OK`, `Content-Type: audio/mpeg`, body = raw MP3 bytes only;
   response headers contain no timing data. Timing requires the WebSocket/SDK
   flow.

## Dependencies & invocation

Credentials are read only from environment variables
`AZURE_SPEECH_KEY` and `AZURE_SPEECH_REGION`. The script never prints their
values and errors clearly (exit code 2) if either is missing.

```bash
cd /path/to/language_app
set -a
. ./.env
set +a

# Works with system python3 (auto-falls back to the stdlib WebSocket client,
# no pip packages required). Writes timings.json + timings.mp3 next to --out.
python3 scripts/azure_tts_timing.py \
  --text '星期三中午，在学校，小宇和同学雨涵在吃午饭。' \
  --out /tmp/azure_tts_auto/timings.json

# Explicit audio path + text from file (UTF-8)
python3 scripts/azure_tts_timing.py \
  --text-file sentence.txt \
  --out /tmp/out/timings.json \
  --audio /tmp/out/sentence.mp3
```

Options:

| Flag | Default | Notes |
| --- | --- | --- |
| `--text` / `--text-file` | required (one) | Input may include punctuation; offsets refer to this exact string. |
| `--out` | required | JSON timings output path. |
| `--audio` | same path as `--out` with `.mp3` | MP3 audio output path. |
| `--voice` | `zh-CN-XiaoxiaoNeural` | Validated against `^[A-Za-z0-9-]+$`. |
| `--audio-format` | `audio-24khz-48kbitrate-mono-mp3` | Azure MP3 output format; also sent in `speech.config`. |
| `--backend` | `auto` | `auto` uses SDK if importable, else stdlib WebSocket; `sdk` forces SDK; `websocket` forces stdlib client. |

### Using the official SDK

The script works without it, but to exercise the SDK path:

```bash
python3 -m venv /tmp/azure-tts-venv
/tmp/azure-tts-venv/bin/pip install azure-cognitiveservices-speech==1.53.1
set -a; . ./.env; set +a
/tmp/azure-tts-venv/bin/python scripts/azure_tts_timing.py \
  --backend sdk \
  --text '星期三中午，在学校，小宇和同学雨涵在吃午饭。' \
  --out /tmp/azure_tts_sdk.json \
  --audio /tmp/azure_tts_sdk.mp3
```

Verified SDK version: **`azure-cognitiveservices-speech==1.53.1`** (Python 3.12,
macOS). Install into a `/tmp` venv; do not commit a venv.

Caveat discovered during the spike: in the Python SDK, assigning
`speech_config.speech_synthesis_output_format = ...` silently does nothing
(Python creates an unused attribute) and Azure returns **RIFF WAV 16 kHz 16-bit
mono** even when the filename is `.mp3`. You must call
`speech_config.set_speech_synthesis_output_format(...)`; the script does.

`ffprobe` is optional: if present, `audio_duration_ms` comes from the MP3
container; otherwise the SDK duration or CBR size/bitrate estimate is used.

## Timing JSON schema (`schema_version: 1`)

Deterministic schema (same shape from SDK and WebSocket backends):

```json
{
  "schema_version": 1,
  "provider": "azure",
  "voice": "zh-CN-XiaoxiaoNeural",
  "audio_format": "audio-24khz-48kbitrate-mono-mp3",
  "text": "星期三中午，在学校，小宇和同学雨涵在吃午饭。",
  "audio_file": "timings.mp3",
  "audio_duration_ms": 5016,
  "words": [
    {
      "text": "星期三",
      "offset_ms": 50,
      "duration_ms": 562.5,
      "text_offset": 0,
      "text_length": 3,
      "offset_ticks": 500000,
      "duration_ticks": 5625000
    }
  ]
}
```

Field definitions:

- `schema_version`: integer `1`.
- `provider`: `"azure"`.
- `voice`: Azure voice short name.
- `audio_format`: Azure output format name (wire format).
- `text`: exact input text that timings refer to.
- `audio_file`: basename of the written MP3 (`--audio` path).
- `audio_duration_ms`: MP3 duration in ms (number; e.g. `5016`). For the sample,
  `ffprobe` reports `5.016 s`, matching 30,096 bytes @ 48 kbps; Azure reported
  speech duration `4962 ms` (difference is MP3 frame padding/trailing silence).
- `words`: array in playback order, **only `WordBoundary` word events**
  (punctuation events are filtered out). Each item:
  - `text`: word text as emitted by Azure.
  - `offset_ms`: audio offset from start of MP3 in **milliseconds**.
  - `duration_ms`: word duration in **milliseconds**.
  - `text_offset`: **character** offset into `text` (Unicode code points;
    matches Python slicing for BMP Chinese; on the wire Azure/SDK uses UTF-16
    code units, identical for CJK BMP characters).
  - `text_length`: number of characters in `text` for this word.
  - `offset_ticks` / `duration_ticks`: original Azure 100 ns ticks (lossless;
    also audit-friendly).

**Unit conversion:** Azure `Offset` and `Duration` are in **100 ns ticks**:
`ms = ticks / 10000` (1 ms = 10,000 ticks). Example: `500000 ticks = 50 ms`,
`5625000 ticks = 562.5 ms`; `6250000 ticks = 625 ms`. The Python SDK exposes
`audio_offset` as int ticks and `duration` as a `datetime.timedelta`
(`seconds * 10_000_000` recovers ticks). Values are emitted as ints when whole
ms, otherwise floats (Azure produces 0.5 ms granularity at 24 kHz).

## Sample output (real Azure run)

Input: `星期三中午，在学校，小宇和同学雨涵在吃午饭。`
Audio: 24 kHz mono 48 kbps MP3, 30,096 bytes, `audio_duration_ms: 5016`.

| # | text | offset_ms | duration_ms | text_offset | text_length |
| - | ---- | --------: | ----------: | ----------: | ----------: |
| 0 | 星期三 | 50 | 562.5 | 0 | 3 |
| 1 | 中午 | 625 | 450 | 3 | 2 |
| 2 | 在 | 1287.5 | 162.5 | 6 | 1 |
| 3 | 学校 | 1462.5 | 487.5 | 7 | 2 |
| 4 | 小宇 | 2237.5 | 400 | 10 | 2 |
| 5 | 和 | 2650 | 125 | 12 | 1 |
| 6 | 同学 | 2787.5 | 375 | 13 | 2 |
| 7 | 雨涵 | 3175 | 475 | 15 | 2 |
| 8 | 在 | 3675 | 150 | 17 | 1 |
| 9 | 吃午饭 | 3825 | 612.5 | 18 | 3 |

Punctuation (not in `words`): SDK emitted punctuation events `，` at 1175 ms
(112.5 ms), `，` at 2050 ms (187.5 ms), `。` at 4450 ms (112.5 ms). First word
starts 50 ms in; last word ends 4437.5 ms; MP3 ends 5016 ms (trailing silence).

### Segmentation observations vs jieba

Azure word segmentation for this sentence:

`星期三 | 中午 | 在 | 学校 | 小宇 | 和 | 同学 | 雨涵 | 在 | 吃午饭`

`jieba` default dictionary for comparison:

`星期三 | 中午 | ， | 在 | 学校 | ， | 小宇 | 和 | 同学 | 雨涵 | 在 | 吃 | 午饭 | 。`

- Both keep `星期三`, `中午`, `学校`, `同学` and the names `小宇`, `雨涵` as
  single tokens (Azure lexicon recognized the names).
- **Difference:** Azure groups verb-object `吃午饭` as one 3-character word;
  jieba splits `吃` + `午饭`. Azure does not emit a separate `午饭` boundary.
- Punctuation is not emitted in `words` (SDK emits separate punctuation
  boundary events; the raw WebSocket request with only `wordBoundaryEnabled`
  emitted only the 10 word events).
- Because vendor segmentation can merge/split differently from app tokens,
  normalize by **character offsets** (`text_offset`/`text_length`): map each app
  token to the timing of the vendor word(s) overlapping its char range (e.g.
  for `吃` and `午饭`, both map to the `吃午饭` boundary or split proportionally
  by character if finer highlighting is required). Do not rely on exact string
  equality alone.

## Raw WebSocket protocol (for a future Elixir port)

Verified with a pure stdlib Python client (no SDK, no pip packages) and with
`websockets==17.4` during the spike; JSON timings and MP3 duration matched the
SDK run (audio bytes can vary slightly between any two synthesis runs).

1. **Connect** (TLS):
   `wss://{region}.tts.speech.microsoft.com/cognitiveservices/websocket/v1?Ocp-Apim-Subscription-Key={key}`
   Handshake header `X-Microsoft-OutputFormat: audio-24khz-48kbitrate-mono-mp3`
   (also include `X-Microsoft-OutputFormat` / `User-Agent`; keep key out of logs).
2. **Send `speech.config` text frame** (client WebSocket frames must be masked):

   ```text
   Path: speech.config\r\n
   X-Timestamp: <unix-seconds>\r\n
   Content-Type: application/json; charset=utf-8\r\n
   \r\n
   {"context":{"synthesis":{"audio":{"metadataoptions":{"sentenceBoundaryEnabled":"false","wordBoundaryEnabled":"true"},"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}
   ```

3. **Send `ssml` text frame**:

   ```text
   Path: ssml\r\n
   X-RequestId: <uuid hex>\r\n
   Content-Type: application/ssml+xml\r\n
   X-Timestamp: <unix-seconds>\r\n
   \r\n
   <speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="zh-CN"><voice name="zh-CN-XiaoxiaoNeural">…escaped text…</voice></speak>
   ```

4. **Receive frames until `Path:turn.end`**:
   - **Text frame**: headers + `\r\n\r\n` + JSON body. `Path:turn.start`,
     `Path:response` (ignore), `Path:audio.metadata` (WordBoundary data),
     `Path:turn.end` (done).
     Metadata body example:

     ```json
     {
       "Metadata": [
         {
           "Type": "WordBoundary",
           "Data": {
             "Offset": 500000,
             "Duration": 5625000,
             "text": {
               "Text": "星期三",
               "Length": 3,
               "BoundaryType": "WordBoundary"
             }
           }
         }
       ]
     }
     ```

     `Offset`/`Duration` are 100 ns ticks. Raw metadata has **no `TextOffset`**;
     recover char offsets by matching each `text.Text` sequentially in the
     input string (the script does this; SDK reports `text_offset` directly).
     Raw metadata also had no punctuation events in this request.
   - **Binary frame**: first 2 bytes = big-endian header byte length; next
     `header_len` bytes = headers text (`Path:audio`, `Content-Type:audio/mpeg`,
     `X-StreamId:...`); remaining bytes = MP3 audio chunk. Concatenate chunks.
     Final audio frame may have an empty body.
   - Handle WebSocket ping/pong and close frames; a 30 s socket timeout was used.

Elixir port options: `Req` WebSocket (`Req` supports `into:` callbacks for
WebSocket upgrade) or `Mint.WebSocket`; or invoke this Python script as a
sidecar from an Oban worker. Keep the provider behind a behaviour so tests can
fake it without hitting Azure.

## Notes / risks

- Azure synthesis output bytes are not byte-identical across requests (audio
  differed at one byte region in two runs of identical text), but timings and
  MP3 duration were identical.
- Chinese word segmentation is lexicon/context dependent and may change with
  text; always store character offsets and normalize to our tokenizer.
- `text_offset` is character index for BMP Chinese; for non-BMP characters
  (emoji/rare CJK extensions) Azure/SDK counts UTF-16 code units, so verify
  before using exotic characters.
- Keep `AZURE_SPEECH_KEY` only in env/.env; never log it. The script's error
  messages contain variable names, not values.
