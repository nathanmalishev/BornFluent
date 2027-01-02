#!/usr/bin/env python3
"""Generate offline French seed audio with Microsoft Edge neural voices.

This is a development/content-generation helper (not used at runtime). It uses
the `edge-tts` Python package (pip install edge-tts), which speaks through the
same Azure neural voices configured in `LanguageApp.Content.Speech`.

Every standalone French word clip and number clip is synthesized with the
single pinned default female French voice `fr-FR-DeniseNeural`. Story narration
may use the story's cast voices (`fr-FR-DeniseNeural`, `fr-FR-EloiseNeural`,
`fr-FR-HenriNeural`).

Usage:
    python3 scripts/fr_generate_audio.py --only words,stories --concurrency 8
    python3 scripts/fr_generate_audio.py --numbers-json /tmp/fr_numbers.json
    python3 scripts/fr_generate_audio.py --only stories --force
"""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import re
import sys
import unicodedata
from pathlib import Path
from typing import Any

try:
    import edge_tts
except ImportError:  # pragma: no cover
    print("edge-tts is required: python3 -m pip install edge-tts", file=sys.stderr)
    raise

ROOT = Path(__file__).resolve().parent.parent
WORDS_PATH = ROOT / "priv/data/fr/words.json"
MANIFEST_PATH = ROOT / "priv/repo/seed_data/fr/stories.json"
UPLOAD_ROOT = ROOT / "priv/static/uploads/fr/seed"
KEY_PREFIX = "fr/seed"
WORD_VOICE = "fr-FR-DeniseNeural"
ENGLISH_VOICE = "en-US-AriaNeural"


def sha256_hex(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def word_key(simplified: str, pinyin: str | None) -> str:
    digest = sha256_hex(f"{simplified}\0{pinyin or ''}")[:24]
    return f"{KEY_PREFIX}/audio/words/{digest}.mp3"


def number_key(text: str, voice: str = WORD_VOICE) -> str:
    digest = sha256_hex(f"{voice}\0{text}")[:32]
    return f"{KEY_PREFIX}/audio/numbers/{digest}.mp3"


def local_path(key: str) -> Path:
    rel = key[len(KEY_PREFIX) + 1 :] if key.startswith(KEY_PREFIX + "/") else key
    root = UPLOAD_ROOT.resolve()
    path = (UPLOAD_ROOT / rel).resolve()
    if not (path == root or root in path.parents):
        raise ValueError(f"refusing path outside French seed root: {key!r}")
    return path


def mp3_duration_ms(data: bytes) -> int:
    # Edge TTS emits 24 kHz, 48 kbit/s mono CBR MPEG-2 Layer III. Size / 6
    # bytes-per-ms is accurate; fall back to 1000 ms for empty clips.
    if not data:
        return 0
    return max(1, round(len(data) / 6))


def normalize_word(text: str) -> str:
    text = unicodedata.normalize("NFD", text)
    text = "".join(ch for ch in text if unicodedata.category(ch) != "Mn")
    return re.sub(r"[^a-z0-9]+", "", text.lower())


def _split_event_parts(text: str) -> list[str]:
    """Split an Edge WordBoundary word at apostrophes/hyphens for French tokens."""
    raw_parts = re.split(r"[^A-Za-zÀ-ÖØ-öø-ÿ0-9]+", text)
    parts = [normalize_word(part) for part in raw_parts]
    parts = [part for part in parts if part]
    if not parts:
        whole = normalize_word(text)
        if whole:
            parts = [whole]
    return parts


async def synthesize(
    text: str,
    voice: str,
    out_path: Path,
    *,
    force: bool = False,
    retries: int = 3,
    semaphore: asyncio.Semaphore | None = None,
) -> dict[str, Any]:
    """Synthesize text to mp3 with WordBoundary events (ms offsets)."""
    if out_path.exists() and out_path.stat().st_size > 0 and not force:
        data = out_path.read_bytes()
        return {
            "skipped": True,
            "audio": data,
            "events": [],
            "duration_ms": mp3_duration_ms(data),
        }

    semaphore = semaphore or asyncio.Semaphore(1)

    async with semaphore:
        last_error: Exception | None = None
        for attempt in range(retries):
            try:
                communicate = edge_tts.Communicate(text, voice, boundary="WordBoundary")
                audio = bytearray()
                events: list[dict[str, Any]] = []

                async for chunk in communicate.stream():
                    if chunk["type"] == "audio":
                        audio.extend(chunk["data"])
                    elif chunk["type"] == "WordBoundary":
                        offset = int(chunk.get("offset", 0)) / 10_000
                        duration = int(chunk.get("duration", 0)) / 10_000
                        events.append(
                            {
                                "text": chunk.get("text", ""),
                                "start_ms": round(offset),
                                "end_ms": round(offset + duration),
                            }
                        )

                if not audio:
                    raise RuntimeError("empty audio response")

                out_path.parent.mkdir(parents=True, exist_ok=True)
                data = bytes(audio)
                out_path.write_bytes(data)
                return {
                    "skipped": False,
                    "audio": data,
                    "events": events,
                    "duration_ms": mp3_duration_ms(data),
                }
            except Exception as error:  # noqa: BLE001
                last_error = error
                await asyncio.sleep(1.0 + attempt * 1.5)

        raise RuntimeError(f"TTS failed for {text!r} ({voice}): {last_error}")


def _expand_events(events: list[dict[str, Any]]) -> list[tuple[str, int, int]]:
    """Expand boundary events into French token-sized sub-events."""
    expanded: list[tuple[str, int, int]] = []
    cursor = 0
    for event in events:
        parts = _split_event_parts(str(event.get("text", "")))
        if not parts:
            continue
        start = max(int(event.get("start_ms", 0)), cursor)
        end = max(start + 1, int(event.get("end_ms", start + 1)))
        total_chars = sum(len(part) for part in parts)
        part_cursor = start
        for index, part in enumerate(parts):
            if index == len(parts) - 1:
                part_end = end
            else:
                share = max(1, round((end - start) * len(part) / max(1, total_chars)))
                part_end = min(end - (len(parts) - index - 1), part_cursor + share)
            part_end = max(part_cursor + 1, part_end)
            if part_end > end:
                part_end = end
            if part_end <= part_cursor:
                part_cursor += 1
                continue
            expanded.append((part, part_cursor, part_end))
            part_cursor = part_end
        cursor = max(cursor, end)
    return expanded


def map_token_timings(
    tokens: list[dict[str, Any]], events: list[dict[str, Any]], duration_ms: int
) -> None:
    """Assign token start/end ms relative to the sentence clip."""
    if not tokens:
        return
    if duration_ms <= 0:
        duration_ms = 1
    expanded = _expand_events(events)
    event_cursor = 0
    prev_end = 0
    total_tokens = len(tokens)

    for index, token in enumerate(tokens):
        surface = normalize_word(str(token.get("surface", "")))
        chosen = None

        for probe in range(event_cursor, len(expanded)):
            event_text, start_ms, end_ms = expanded[probe]
            if event_text and surface and (
                event_text == surface
                or event_text.startswith(surface)
                or surface.startswith(event_text)
            ):
                chosen = (probe, start_ms, end_ms)
                break

        if chosen is None and event_cursor < len(expanded):
            probe = event_cursor
            _, start_ms, end_ms = expanded[probe]
            chosen = (probe, start_ms, end_ms)

        remaining = total_tokens - index - 1
        max_end = max(prev_end + 1, duration_ms - remaining)

        if chosen is not None:
            probe, start_ms, end_ms = chosen
            event_cursor = probe + 1
            start_ms = max(int(start_ms), prev_end)
            if start_ms >= max_end:
                start_ms = max(prev_end, max_end - 1)
            end_ms = max(start_ms + 1, int(end_ms))
            end_ms = min(end_ms, max_end)
            end_ms = max(start_ms + 1, end_ms)
            token["start_ms"] = int(start_ms)
            token["end_ms"] = int(end_ms)
        else:
            remaining_including = total_tokens - index
            available = max(1, max_end - prev_end)
            span = max(1, available // remaining_including)
            start_ms = prev_end
            end_ms = min(max_end, max(prev_end + 1, start_ms + span))
            token["start_ms"] = int(start_ms)
            token["end_ms"] = int(max(start_ms + 1, end_ms))

        prev_end = token["end_ms"]


def all_tokens_timed(tokens: list[dict[str, Any]]) -> bool:
    return bool(tokens) and all(
        isinstance(token.get("start_ms"), int)
        and isinstance(token.get("end_ms"), int)
        and token["start_ms"] < token["end_ms"]
        for token in tokens
    )


async def generate_words(
    words: list[dict[str, Any]], semaphore: asyncio.Semaphore, force: bool
) -> tuple[int, int]:
    generated = skipped = 0

    async def one(entry: dict[str, Any]) -> bool:
        key = word_key(entry["simplified"], entry.get("pinyin"))
        path = local_path(key)
        result = await synthesize(
            entry["simplified"], WORD_VOICE, path, force=force, semaphore=semaphore
        )
        return bool(result["skipped"])

    results = await asyncio.gather(*(one(entry) for entry in words))
    for was_skipped in results:
        if was_skipped:
            skipped += 1
        else:
            generated += 1
    return generated, skipped


async def generate_stories(
    manifest: dict[str, Any], semaphore: asyncio.Semaphore, force: bool
) -> tuple[int, int, int, int]:
    story_count = sentence_count = generated = skipped = 0

    jobs: list[tuple[str, str, str, str, Path]] = []
    for story in manifest.get("stories", []):
        slug = story["slug"]
        cast = story.get("cast") or {}
        voices = cast.get("voices") or {}
        narrator_voice = voices.get("narrator") or WORD_VOICE
        for chapter_index, chapter in enumerate(story.get("chapters", [])):
            chapter_no = chapter_index + 1
            for sentence_index, sentence in enumerate(chapter.get("sentences", [])):
                sentence_no = sentence_index + 1
                speaker = sentence.get("speaker") or "narrator"
                voice = voices.get(speaker) or narrator_voice
                target_key = (
                    f"{KEY_PREFIX}/audio/{slug}/chapter-{chapter_no}/"
                    f"sentence-{sentence_no}.mp3"
                )
                jobs.append(
                    (
                        "target",
                        target_key,
                        sentence["zh_text"],
                        voice,
                        local_path(target_key),
                    )
                )
                en_text = sentence.get("en_text") or ""
                if en_text.strip():
                    en_key = (
                        f"{KEY_PREFIX}/audio/{slug}/chapter-{chapter_no}/"
                        f"sentence-{sentence_no}-en.mp3"
                    )
                    jobs.append(
                        (
                            "en",
                            en_key,
                            en_text,
                            ENGLISH_VOICE,
                            local_path(en_key),
                        )
                    )

    async def run_job(job: tuple[str, str, str, str, Path]) -> tuple[str, dict]:
        _kind, key, text, voice, path = job
        result = await synthesize(text, voice, path, force=force, semaphore=semaphore)
        return key, result

    results_list = await asyncio.gather(*(run_job(job) for job in jobs))
    results = dict(results_list)
    for result in results.values():
        if result["skipped"]:
            skipped += 1
        else:
            generated += 1

    for story in manifest.get("stories", []):
        story_count += 1
        slug = story["slug"]
        for chapter_index, chapter in enumerate(story.get("chapters", [])):
            chapter_no = chapter_index + 1
            chapter_bytes = bytearray()
            cursor_ms = 0
            for sentence_index, sentence in enumerate(chapter.get("sentences", [])):
                sentence_count += 1
                sentence_no = sentence_index + 1
                target_key = (
                    f"{KEY_PREFIX}/audio/{slug}/chapter-{chapter_no}/"
                    f"sentence-{sentence_no}.mp3"
                )
                result = results[target_key]
                duration_ms = result["duration_ms"]
                sentence["audio_url"] = target_key
                sentence["audio_start_ms"] = cursor_ms
                sentence["audio_end_ms"] = cursor_ms + duration_ms
                if result["events"] or not all_tokens_timed(sentence.get("tokens", [])):
                    map_token_timings(
                        sentence.get("tokens", []), result["events"], duration_ms
                    )
                chapter_bytes.extend(result["audio"])
                cursor_ms += duration_ms

                en_key = (
                    f"{KEY_PREFIX}/audio/{slug}/chapter-{chapter_no}/"
                    f"sentence-{sentence_no}-en.mp3"
                )
                if en_key in results:
                    sentence["english_audio_url"] = en_key
                else:
                    sentence["english_audio_url"] = None

            chapter_key = f"{KEY_PREFIX}/audio/{slug}/chapter-{chapter_no}.mp3"
            chapter_path = local_path(chapter_key)
            chapter_path.parent.mkdir(parents=True, exist_ok=True)
            chapter_path.write_bytes(bytes(chapter_bytes))
            chapter["audio_url"] = chapter_key
            chapter["audio_duration_ms"] = cursor_ms

    return story_count, sentence_count, generated, skipped


async def generate_numbers(
    numbers_payload: list[dict[str, Any]], semaphore: asyncio.Semaphore, force: bool
) -> tuple[int, int]:
    generated = skipped = 0

    async def one(item: dict[str, Any]) -> bool:
        text = item["text"]
        key = item.get("key") or number_key(text)
        path = local_path(key)
        result = await synthesize(text, WORD_VOICE, path, force=force, semaphore=semaphore)
        return bool(result["skipped"])

    results = await asyncio.gather(*(one(item) for item in numbers_payload))
    for was_skipped in results:
        if was_skipped:
            skipped += 1
        else:
            generated += 1
    return generated, skipped


async def main_async(args: argparse.Namespace) -> None:
    only = set(args.only.split(",")) if args.only else {"words", "stories"}
    semaphore = asyncio.Semaphore(max(1, args.concurrency))

    if "words" in only:
        words = json.loads(WORDS_PATH.read_text(encoding="utf-8"))
        generated, skipped = await generate_words(words, semaphore, args.force)
        print(f"word audio: generated={generated} skipped={skipped}")

    if "stories" in only:
        manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))

        for story in manifest.get("stories", []):
            slug = story.get("slug", "")
            if not re.fullmatch(r"[a-z0-9-]+", slug):
                raise ValueError(f"invalid story slug: {slug!r}")
        stories, sentences, generated, skipped = await generate_stories(
            manifest, semaphore, args.force
        )
        print(
            f"story audio: stories={stories} sentences={sentences} "
            f"generated={generated} skipped={skipped}"
        )
        MANIFEST_PATH.write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )

    if args.numbers_json:
        payload = json.loads(Path(args.numbers_json).read_text(encoding="utf-8"))
        generated, skipped = await generate_numbers(payload, semaphore, args.force)
        print(f"number audio: generated={generated} skipped={skipped}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--only",
        default="words,stories",
        help="Comma-separated subset of words,stories (default: both)",
    )
    parser.add_argument("--numbers-json", help="JSON list of {text, key?} French number clips")
    parser.add_argument("--concurrency", type=int, default=8)
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    asyncio.run(main_async(args))


if __name__ == "__main__":
    main()
