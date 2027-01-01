#!/usr/bin/env python3
"""Generate offline Spanish seed audio with Microsoft Edge neural voices.

This is a development/content-generation helper (not used at runtime). It uses
the `edge-tts` Python package (pip install edge-tts), which speaks through the
same Azure neural voices configured in `LanguageApp.Content.Speech`.

Iron Law: every standalone Spanish word clip and number clip is synthesized
with the single pinned default female Spanish voice `es-ES-ElviraNeural`.
Story narration may use the story's cast voices (`es-ES-ElviraNeural`,
`es-ES-XimenaNeural`, `es-ES-AlvaroNeural`).

Usage:
    python3 scripts/es_generate_audio.py --only words,stories
    python3 scripts/es_generate_audio.py --numbers-json /tmp/es_numbers.json
    python3 scripts/es_generate_audio.py --only stories --force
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
WORDS_PATH = ROOT / "priv/data/es/words.json"
MANIFEST_PATH = ROOT / "priv/repo/seed_data/es/stories.json"
UPLOAD_ROOT = ROOT / "priv/static/uploads/es/seed"
KEY_PREFIX = "es/seed"
WORD_VOICE = "es-ES-ElviraNeural"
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
        raise ValueError(f"refusing path outside Spanish seed root: {key!r}")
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
        return {"skipped": True, "audio": data, "events": [], "duration_ms": mp3_duration_ms(data)}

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


def map_token_timings(
    tokens: list[dict[str, Any]], events: list[dict[str, Any]], duration_ms: int
) -> None:
    """Assign token start/end ms relative to the sentence clip using boundaries."""
    if not tokens:
        return

    normalized_events = [
        (normalize_word(event.get("text", "")), event["start_ms"], event["end_ms"])
        for event in events
    ]
    event_cursor = 0

    for index, token in enumerate(tokens):
        surface = normalize_word(str(token.get("surface", "")))
        chosen = None

        for probe in range(event_cursor, len(normalized_events)):
            event_text, start_ms, end_ms = normalized_events[probe]
            if event_text and (
                event_text == surface
                or (surface and event_text.startswith(surface))
                or (event_text and surface.startswith(event_text))
            ):
                chosen = (probe, start_ms, end_ms)
                break

        if chosen is None and event_cursor < len(normalized_events):
            probe = event_cursor
            _, start_ms, end_ms = normalized_events[probe]
            chosen = (probe, start_ms, end_ms)

        if chosen is not None:
            probe, start_ms, end_ms = chosen
            event_cursor = probe + 1
            token["start_ms"] = int(start_ms)
            token["end_ms"] = max(int(start_ms) + 1, int(end_ms))
        else:
            span = max(1, duration_ms // max(1, len(tokens)))
            token["start_ms"] = min(duration_ms, index * span)
            token["end_ms"] = min(duration_ms, max(token["start_ms"] + 1, (index + 1) * span))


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


async def generate_story_story(
    manifest: dict[str, Any], semaphore: asyncio.Semaphore, force: bool
) -> tuple[int, int, int, int]:
    story_count = sentence_count = generated = skipped = 0

    for story in manifest.get("stories", []):
        story_count += 1
        slug = story["slug"]
        cast = story.get("cast") or {}
        voices = cast.get("voices") or {}
        narrator_voice = voices.get("narrator") or WORD_VOICE

        for chapter_index, chapter in enumerate(story.get("chapters", [])):
            chapter_no = chapter_index + 1
            chapter_bytes = bytearray()
            cursor_ms = 0

            for sentence_index, sentence in enumerate(chapter.get("sentences", [])):
                sentence_count += 1
                sentence_no = sentence_index + 1
                speaker = sentence.get("speaker") or "narrator"
                voice = voices.get(speaker) or narrator_voice
                target_text = sentence["zh_text"]

                key = f"{KEY_PREFIX}/audio/{slug}/chapter-{chapter_no}/sentence-{sentence_no}.mp3"
                path = local_path(key)
                result = await synthesize(
                    target_text, voice, path, force=force, semaphore=semaphore
                )

                if result["skipped"]:
                    skipped += 1
                else:
                    generated += 1

                duration_ms = result["duration_ms"]
                sentence["audio_url"] = key
                sentence["audio_start_ms"] = cursor_ms
                sentence["audio_end_ms"] = cursor_ms + duration_ms

                # Skipped clips have no boundary events; preserve timings already
                # recorded in the manifest instead of replacing them with evenly
                # spaced fallbacks.
                if result["events"] or not all_tokens_timed(sentence.get("tokens", [])):
                    map_token_timings(sentence.get("tokens", []), result["events"], duration_ms)

                chapter_bytes.extend(result["audio"])
                cursor_ms += duration_ms

                # English translation clip (used by car mode / shadowing).
                en_key = (
                    f"{KEY_PREFIX}/audio/{slug}/chapter-{chapter_no}/"
                    f"sentence-{sentence_no}-en.mp3"
                )
                en_path = local_path(en_key)
                en_text = sentence.get("en_text") or ""
                if en_text.strip():
                    en_result = await synthesize(
                        en_text, ENGLISH_VOICE, en_path, force=force, semaphore=semaphore
                    )
                    if not en_result["skipped"]:
                        generated += 1
                    else:
                        skipped += 1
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
    manifest_dirty = False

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
        stories, sentences, generated, skipped = await generate_story_story(
            manifest, semaphore, args.force
        )
        print(
            f"story audio: stories={stories} sentences={sentences} "
            f"generated={generated} skipped={skipped}"
        )
        manifest_dirty = True

        MANIFEST_PATH.write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )

    if args.numbers_json:
        payload = json.loads(Path(args.numbers_json).read_text(encoding="utf-8"))
        generated, skipped = await generate_numbers(payload, semaphore, args.force)
        print(f"number audio: generated={generated} skipped={skipped}")

    _ = manifest_dirty


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--only",
        default="words,stories",
        help="Comma-separated subset of words,stories (default: both)",
    )
    parser.add_argument("--numbers-json", help="JSON list of {text, key?} Spanish number clips")
    parser.add_argument("--concurrency", type=int, default=4)
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    asyncio.run(main_async(args))


if __name__ == "__main__":
    main()
