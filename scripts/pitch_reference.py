#!/usr/bin/env python3
"""Offline reference F0 contour extraction for practice model audio (dev-only).

This script is NOT part of the production runtime (the release image has no
Python). It uses librosa.pyin (ISC license) to extract an F0 contour from an
existing model audio file, normalizes it to semitones relative to the speaker's
median F0, and writes a JSON contour consumable by `mix practice.contours`
(`LanguageApp.Practice.ReferenceContour.contour`).

Requirements (dev machine/venv only):

    pip install librosa numpy

Usage:

    python3 scripts/pitch_reference.py \
      --audio priv/static/uploads/seed/audio/hsk1-1/chapter-1.mp3 \
      --spans '[{"index":0,"start_ms":0,"end_ms":400}]' \
      --out /tmp/contour.json

    # For words/short items without word timings, pass --text:
    python3 scripts/pitch_reference.py \
      --audio /tmp/word-123.mp3 --text '你好' --out /tmp/word-contour.json

Output JSON:

    {"duration_ms": 1500, "median_hz": 182.3,
     "points": [{"t_ms": 120, "f0_hz": 190.1, "semitone": 0.73,
                 "voiced": true, "syllable_index": 0}, ...],
     "syllables": [{"index": 0, "start_ms": 0, "end_ms": 400}, ...]}

Avoid GPL dependencies (e.g. Parselmouth/Praat) in this pipeline.
"""

import argparse
import json
import math
import os
import re
import sys

MAX_POINTS = 300
HANZI_RE = re.compile(r"[\u4e00-\u9fff]")


def fail(message, code=2):
    print(message, file=sys.stderr)
    raise SystemExit(code)


def parse_spans(value):
    if value is None:
        return None
    candidate = value
    if os.path.exists(value):
        with open(value, "r", encoding="utf-8") as handle:
            candidate = handle.read()

    try:
        spans = json.loads(candidate)
    except json.JSONDecodeError as exc:
        fail(f"--spans is not valid JSON: {exc}")

    if not isinstance(spans, list) or not all(isinstance(item, dict) for item in spans):
        fail("--spans must be a JSON list of {index, start_ms, end_ms} objects")

    normalized = []
    for position, item in enumerate(spans):
        try:
            index = int(item.get("index", position))
            start_ms = int(item.get("start_ms"))
            end_ms = int(item.get("end_ms"))
        except (TypeError, ValueError):
            fail("--spans entries require integer start_ms and end_ms")
        if end_ms < start_ms:
            fail("--spans end_ms must be >= start_ms")
        normalized.append({"index": index, "start_ms": start_ms, "end_ms": end_ms})

    return normalized


def heuristic_spans(text, duration_ms):
    syllables = HANZI_RE.findall(text or "")
    if not syllables:
        return None
    count = len(syllables)
    step = duration_ms / count
    return [
        {
            "index": index,
            "hanzi": hanzi,
            "start_ms": round(index * step),
            "end_ms": round((index + 1) * step),
        }
        for index, hanzi in enumerate(syllables)
    ]


def syllable_index_for(spans, t_ms):
    if not spans:
        return None
    for span in spans:
        if span["start_ms"] <= t_ms <= span["end_ms"]:
            return span["index"]
    return None


def round2(value):
    return round(float(value), 2)


def main():
    parser = argparse.ArgumentParser(description="Extract normalized F0 reference contour (librosa.pyin, dev-only)")
    parser.add_argument("--audio", required=True, help="path to model audio file")
    parser.add_argument("--spans", help="JSON list of {index,start_ms,end_ms} or path to JSON file")
    parser.add_argument("--text", help="Hanzi text for heuristic equal spans when --spans is omitted")
    parser.add_argument("--out", help="output JSON path (default stdout)")
    parser.add_argument("--max-points", type=int, default=MAX_POINTS)
    args = parser.parse_args()

    if not os.path.exists(args.audio):
        fail(f"audio file not found: {args.audio}")

    try:
        import numpy as np
        import librosa
    except Exception as exc:  # ImportError or native lib issues
        fail(
            "librosa/numpy are required for scripts/pitch_reference.py (dev-only). "
            f"Install with: pip install librosa numpy. Details: {exc}"
        )

    try:
        audio, sample_rate = librosa.load(args.audio, sr=16000, mono=True)
    except Exception as exc:
        fail(f"could not decode audio: {exc}")

    if audio is None or len(audio) == 0:
        fail("audio file is empty")

    duration_ms = round(len(audio) / sample_rate * 1000)
    parsed_spans = parse_spans(args.spans) if args.spans else None
    if parsed_spans is None:
        parsed_spans = heuristic_spans(args.text, duration_ms)

    try:
        frame_length = 1024
        hop_length = 160
        f0, voiced_flag, voiced_prob = librosa.pyin(
            audio,
            fmin=65,
            fmax=500,
            sr=sample_rate,
            frame_length=frame_length,
            hop_length=hop_length,
        )
        times = librosa.times_like(f0, sr=sample_rate, hop_length=hop_length)
    except Exception as exc:
        fail(f"pyin extraction failed: {exc}")

    voiced_values = [
        float(value)
        for value, voiced in zip(f0, voiced_flag)
        if voiced and value is not None and math.isfinite(float(value)) and float(value) > 0
    ]
    if not voiced_values:
        fail("no voiced pitch frames detected in audio")

    median_hz = sorted(voiced_values)[len(voiced_values) // 2]

    points = []
    for time_seconds, value, voiced, probability in zip(times, f0, voiced_flag, voiced_prob):
        t_ms = round(float(time_seconds) * 1000)
        is_voiced = bool(voiced) and value is not None and math.isfinite(float(value)) and float(value) > 0
        if is_voiced:
            f0_hz = float(value)
            semitone = max(-12.0, min(12.0, 12.0 * math.log2(f0_hz / median_hz)))
            points.append(
                {
                    "t_ms": int(t_ms),
                    "f0_hz": round2(f0_hz),
                    "semitone": round2(semitone),
                    "voiced": True,
                    "syllable_index": syllable_index_for(parsed_spans, t_ms),
                }
            )
        else:
            points.append(
                {
                    "t_ms": int(t_ms),
                    "f0_hz": None,
                    "semitone": None,
                    "voiced": False,
                    "syllable_index": syllable_index_for(parsed_spans, t_ms),
                }
            )

    max_points = max(10, args.max_points)
    if len(points) > max_points:
        stride = math.ceil(len(points) / max_points)
        downsampled = points[::stride]
        if downsampled[-1] is not points[-1]:
            downsampled.append(points[-1])
        points = downsampled

    output = {
        "duration_ms": duration_ms,
        "median_hz": round2(median_hz),
        "points": points,
        "syllables": parsed_spans or [],
    }

    encoded = json.dumps(output, ensure_ascii=False)
    if args.out:
        with open(args.out, "w", encoding="utf-8") as handle:
            handle.write(encoded)
    else:
        print(encoded)


if __name__ == "__main__":
    main()
