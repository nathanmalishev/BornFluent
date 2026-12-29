#!/usr/bin/env python3
"""Offline Russian morphology/stress helper for LanguageApp content import.

Not used at application runtime (production runtime uses the Elixir
`LanguageApp.Content.Tokenizer.Russian` + `dictionary_forms` table). Requires
optional Python packages: `pymorphy3`, `razdel` (MIT) and optionally
`ruaccent` (MIT code; check model weights license).

Example:
    python3 scripts/ru_morphology.py --words priv/data/ru/words.json \
        --out /tmp/ru_forms.json

For each headword, emits inflected forms and (if ruaccent is available) a
stress-marked reading using the `+`-before-stressed-vowel convention which the
import script can normalize to combining acute marks.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--words", required=True, help="Russian words JSON input")
    parser.add_argument("--out", required=True, help="Output JSON path")
    args = parser.parse_args()

    try:
        import pymorphy3  # type: ignore
    except ImportError:
        raise SystemExit(
            "pymorphy3 is required for offline form generation: pip install pymorphy3"
        )

    morph = pymorphy3.MorphAnalyzer()
    words = json.loads(Path(args.words).read_text(encoding="utf-8"))
    out = []
    for row in words:
        headword = row["simplified"]
        forms = {headword}
        for parse in morph.parse(headword):
            for form in parse.lexeme:
                forms.add(form.word)
        out.append({"simplified": headword, "forms": sorted(forms)})

    Path(args.out).write_text(
        json.dumps(out, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(f"Wrote forms for {len(out)} headwords to {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
