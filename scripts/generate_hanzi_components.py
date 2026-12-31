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
makemeahanzi commit. See priv/data/ATTRIBUTION.md for license details.
"""

import json
import sys
import urllib.request
from pathlib import Path

SOURCE_URL = (
    "https://raw.githubusercontent.com/skishore/makemeahanzi/"
    "00a40192cc20ebf7d44fcd2978fba3a72cee798a/dictionary.txt"
)
FALLBACK_URL = "https://raw.githubusercontent.com/skishore/makemeahanzi/master/dictionary.txt"
OUTPUT = Path(__file__).resolve().parent.parent / "priv" / "data" / "hanzi_components.json"


def normalize_hint(hint: str) -> str:
    return " ".join((hint or "").replace("\u00a0", " ").split())


def load_rows(path: Path):
    with path.open(encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            yield json.loads(line)


def build(source: Path) -> dict:
    components = {}
    for row in load_rows(source):
        character = row.get("character")
        if not character or len(character) != 1:
            continue

        decomposition = row.get("decomposition") or ""
        radical = row.get("radical") or ""
        etymology = row.get("etymology") or {}
        hint = normalize_hint(etymology.get("hint") or "")
        etymology_type = etymology.get("type") or ""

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
    if len(sys.argv) > 1:
        source = Path(sys.argv[1])
    else:
        source = Path("/tmp/makemeahanzi-dictionary.txt")
        if not source.exists():
            try:
                urllib.request.urlretrieve(SOURCE_URL, source)
            except Exception:
                urllib.request.urlretrieve(FALLBACK_URL, source)

    components = build(source)
    payload = json.dumps(
        components, ensure_ascii=False, sort_keys=True, separators=(",", ":")
    )
    OUTPUT.write_text(payload, encoding="utf-8")
    print(f"Wrote {len(components)} characters ({len(payload.encode('utf-8'))} bytes) to {OUTPUT}")


if __name__ == "__main__":
    main()
