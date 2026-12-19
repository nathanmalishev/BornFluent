# Offline reference pitch contours (`scripts/pitch_reference.py`)

Dev-only pipeline for optional model-audio reference contour lines in the
practice tone chart. **Not part of the production runtime** — the release image
has no Python; canonical `Practice.ToneTargets` bands remain the default chart
target.

## Requirements

Install in a dev virtualenv (librosa is **ISC** licensed; do not add GPL
dependencies such as Parselmouth/Praat):

```bash
python3 -m venv /tmp/pitch-ref-venv
/tmp/pitch-ref-venv/bin/pip install librosa numpy
```

The script uses `librosa.pyin` (fmin 65 Hz, fmax 500 Hz, 16 kHz mono) and
normalizes F0 to semitones relative to the speaker's median F0 (clamped ±12).
Output JSON has the shape:

```json
{
  "duration_ms": 1500,
  "median_hz": 182.3,
  "points": [
    {"t_ms": 120, "f0_hz": 190.1, "semitone": 0.73, "voiced": true, "syllable_index": 0}
  ],
  "syllables": [{"index": 0, "start_ms": 0, "end_ms": 400}]
}
```

## Usage

Direct invocation:

```bash
# sentence with known syllable spans (JSON string or path to JSON file)
/tmp/pitch-ref-venv/bin/python scripts/pitch_reference.py \
  --audio priv/static/uploads/seed/audio/hsk1-1/chapter-1.mp3 \
  --spans '[{"index":0,"start_ms":0,"end_ms":400}]' \
  --out /tmp/contour.json

# word / item without timings (heuristic equal spans from Hanzi count)
/tmp/pitch-ref-venv/bin/python scripts/pitch_reference.py \
  --audio /tmp/word-123.mp3 --text '你好' --out /tmp/word-contour.json
```

Populate `practice_reference_contours` rows in development via the mix task
(dev-only, uses `System.cmd` to call this script; falls back to canonical targets
when a contour is absent):

```bash
# local/offline only: uses Local storage files and the script above
mix practice.contours --scope all --limit 20
```

The chart receives `reference` in its payload when a contour row exists and
draws it as a subtle dotted violet reference line behind the canonical teal
target band. Validate TTS tone correctness on sampled items before relying on a
reference line; rows are cached asset metadata and can be regenerated.
