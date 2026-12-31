#!/usr/bin/env python3
"""Generate priv/data/hanzi_components.json from makemeahanzi dictionary.txt.

The output is a compact JSON object keyed by single Chinese character:

    {
      "好": {"d": "⿰女子", "r": "女", "h": "A woman 女 with a son 子", "t": "ideographic"},
      ...
    }

Fields:
  d - IDS decomposition string (omitted when unknown "？")
  r - Kangxi radical
  h - etymology hint (whitespace normalized)
  t - etymology type

Usage:
  python3 scripts/generate_hanzi_components.py [path/to/dictionary.txt]

When no path is given, dictionary.txt is downloaded from the pinned
makemeahanzi commit. Both cached and downloaded sources are verified against
the documented SHA-256 checksum before generation. See priv/data/ATTRIBUTION.md
for license details.
"""

from __future__ import annotations

import hashlib
import io
import json
import sys
import urllib.request
from pathlib import Path

SOURCE_URL = (
    "https://raw.githubusercontent.com/skishore/makemeahanzi/"
    "00a40192cc20ebf7d44fcd2978fba3a72cee798a/dictionary.txt"
)
SOURCE_SHA256 = "744bb05d5b0742e9ee35c37791f94d56a173349b3367569e7ca11e510364d203"
OUTPUT = Path(__file__).resolve().parent.parent / "priv" / "data" / "hanzi_components.json"

# Upstream makemeahanzi hints contain a few clear learner-facing errors.
# Keep corrections here so regeneration preserves them.
HINT_OVERRIDES = {
    "鸟": "Simplified form of 鳥; a bird",
    "麦": "Simplified form of 麥; grains ready to be harvested 夂",
}


def normalize_hint(hint: str) -> str:
    return " ".join((hint or "").replace("\u00a0", " ").split())


def load_source_bytes(source_arg: str | None) -> bytes:
    if source_arg:
        data = Path(source_arg).read_bytes()
    else:
        with urllib.request.urlopen(SOURCE_URL, timeout=60) as response:
            data = response.read()

    digest = hashlib.sha256(data).hexdigest()
    if digest != SOURCE_SHA256:
        raise SystemExit(
            f"Source checksum mismatch: expected {SOURCE_SHA256}, got {digest}. "
            "Refusing to generate from an unverified snapshot."
        )
    return data


def build(data: bytes) -> dict:
    components = {}
    for line in io.StringIO(data.decode("utf-8")):
        line = line.strip()
        if not line:
            continue
        row = json.loads(line)
        character = row.get("character")
        if not character or len(character) != 1:
            continue

        decomposition = row.get("decomposition") or ""
        radical = row.get("radical") or ""
        etymology = row.get("etymology") or {}
        hint = normalize_hint(etymology.get("hint") or "")
        etymology_type = etymology.get("type") or ""

        if character in HINT_OVERRIDES:
            hint = HINT_OVERRIDES[character]

        entry = {}
        if decomposition and decomposition != "？":
            entry["d"] = decomposition
        if radical:
            entry["r"] = radical
        if hint:
            entry["h"] = hint
        if etymology_type:
            entry["t"] = etymology_type

        if entry:
            components[character] = entry

    return components


def main() -> None:
    source_arg = sys.argv[1] if len(sys.argv) > 1 else None
    data = load_source_bytes(source_arg)
    components = build(data)
    payload = json.dumps(
        components, ensure_ascii=False, sort_keys=True, separators=(",", ":")
    )
    OUTPUT.write_text(payload, encoding="utf-8")
    print(
        f"Wrote {len(components)} characters ({len(payload.encode('utf-8'))} bytes) to {OUTPUT}"
    )


if __name__ == "__main__":
    main()
