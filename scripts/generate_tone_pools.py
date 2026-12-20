#!/usr/bin/env python3
"""Generate curated tone-guesser word pools (Easy/Medium/Hard/Expert).

Reads the HSK 3.0 dictionary source (priv/data/hsk_words.json), merges duplicate
(simplified, pinyin) rows the same way as LanguageApp.Content.HskImport, groups
entries by segmental pinyin, and selects 50 tone-pair groups (100 words) per
difficulty level. Selection is deterministic so the committed JSON is
reproducible.

Run from the project root:
    python3 scripts/generate_tone_pools.py
"""

import json
import re
import unicodedata
from collections import defaultdict, Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / "priv/data/hsk_words.json"
OUTPUT = ROOT / "priv/data/tone_pools.json"
WORDS_PER_LEVEL = 100

TONE_MARKS = {
    "ā": "a", "á": "a", "ǎ": "a", "à": "a",
    "ē": "e", "é": "e", "ě": "e", "è": "e",
    "ī": "i", "í": "i", "ǐ": "i", "ì": "i",
    "ō": "o", "ó": "o", "ǒ": "o", "ò": "o",
    "ū": "u", "ú": "u", "ǔ": "u", "ù": "u",
    "ǖ": "ü", "ǘ": "ü", "ǚ": "ü", "ǜ": "ü", "ü": "ü",
    "ń": "n", "ň": "n", "ǹ": "n", "ḿ": "m",
}
TONE_MAP = {}
for _tone, _chars in {
    1: "āēīōūǖḿ",
    2: "áéíóúǘń",
    3: "ǎěǐǒǔǚň",
    4: "àèìòùǜǹ",
}.items():
    for _char in _chars:
        TONE_MAP[_char] = _tone


def normalize_pinyin(pinyin):
    return re.sub(r"[\s'’\-·]", "", unicodedata.normalize("NFC", pinyin.strip().lower()))


def base_pinyin(pinyin):
    return "".join(TONE_MARKS.get(ch, ch) for ch in normalize_pinyin(pinyin))


def tone_signature(pinyin):
    return normalize_pinyin(pinyin)


def tones(pinyin):
    return tuple(
        TONE_MAP[ch]
        for ch in unicodedata.normalize("NFC", pinyin).lower()
        if ch in TONE_MAP
    )


def syllable_forms(pinyin):
    normalized = unicodedata.normalize("NFC", pinyin.strip().lower())
    base = "".join(TONE_MARKS.get(ch, ch) for ch in normalized)
    parts = [part for part in re.split(r"[\s'’\-·]+", base) if part]
    # Apostrophes/spaces mark syllable boundaries that stripping them would lose
    # (e.g. yu' e vs yue). Fall back to vowel-nucleus counting for unspaced pinyin.
    syllables = max(len(parts), syllable_count(base))
    return (syllables, base)


def syllable_count(base):
    # Mandarin syllables each contain one vowel nucleus; pinyin vowel digraphs
    # stay in one contiguous [aeiouü]+ run.
    return len(re.findall(r"[aeiouü]+", base))


def merge_records(raw):
    merged = {}
    for record in raw:
        key = (record["simplified"], record["pinyin"])
        if key not in merged:
            merged[key] = dict(record)
            continue

        current = merged[key]
        if record.get("hsk_level") is not None:
            current["hsk_level"] = min(
                current.get("hsk_level") or 99, record["hsk_level"]
            )
        if record.get("frequency_rank") is not None:
            current["frequency_rank"] = min(
                current.get("frequency_rank") or 10**9, record["frequency_rank"]
            )
    return list(merged.values())


def has_consecutive(tone_seq, pair=(3, 3)):
    return any(
        (tone_seq[index], tone_seq[index + 1]) == pair
        for index in range(len(tone_seq) - 1)
    )


def is_yi_bu(entry):
    simplified = entry["simplified"]
    return simplified.startswith("一") or simplified.startswith("不")


def pair_diff(left, right):
    left_tones = tones(left["pinyin"])
    right_tones = tones(right["pinyin"])

    if not left_tones or not right_tones or len(left_tones) != len(right_tones):
        return None

    diffs = []
    for a, b in zip(left_tones, right_tones):
        if a != b:
            diffs.append(tuple(sorted((a, b))))

    return tuple(sorted(set(diffs))) if diffs else None


def load_groups():
    with SOURCE.open() as handle:
        rows = merge_records(json.load(handle))

    grouped = defaultdict(list)
    for row in rows:
        if row.get("hsk_level"):
            grouped[base_pinyin(row["pinyin"])].append(row)

    groups = []
    for base, entries in sorted(grouped.items()):
        if not base:
            continue
        entries.sort(
            key=lambda entry: (
                entry.get("hsk_level") or 99,
                entry.get("frequency_rank") or 10**9,
                entry["simplified"],
                entry["pinyin"],
            )
        )
        groups.append({"base": base, "entries": entries, "syllables": syllable_count(base)})

    return groups


class PoolBuilder:
    def __init__(self, groups):
        self.groups = groups
        self.used_bases = set()
        self.used_keys = set()
        self.used_simplified = set()

    def build(self, name, target_groups, entry_ok, pair_ok, sort_key, prefer_mix=None):
        candidates = []

        for group in self.groups:
            if group["base"] in self.used_bases:
                continue

            eligible = []
            seen_simplified = set()
            for entry in group["entries"]:
                key = (entry["simplified"], entry["pinyin"])
                if (
                    key in self.used_keys
                    or entry["simplified"] in self.used_simplified
                    or not entry_ok(entry, group)
                    or entry["simplified"] in seen_simplified
                ):
                    continue
                seen_simplified.add(entry["simplified"])
                eligible.append(entry)

            if len(eligible) < 2:
                continue

            best = None
            for index, left in enumerate(eligible):
                for right in eligible[index + 1 :]:
                    if left["simplified"] == right["simplified"]:
                        continue
                    if tone_signature(left["pinyin"]) == tone_signature(right["pinyin"]):
                        continue
                    if not pair_ok(left, right, group):
                        continue

                    score = sort_key(left, right, group)
                    if best is None or score < best[0]:
                        best = (score, left, right)

            if best:
                candidates.append((best[0], group, best[1], best[2]))

        candidates.sort(key=lambda item: (item[0], item[1]["base"]))

        if prefer_mix:
            selected = []
            for category, count in prefer_mix.items():
                category_candidates = [item for item in candidates if item[0][0] == category]
                selected.extend(category_candidates[:count])

            for item in candidates:
                if len(selected) >= target_groups:
                    break
                if item not in selected:
                    selected.append(item)

            selected = selected[:target_groups]
        else:
            selected = candidates[:target_groups]

        if len(selected) < target_groups:
            raise RuntimeError(
                f"{name}: only found {len(selected)} groups, need {target_groups}"
            )

        words = []
        for _score, group, left, right in selected:
            self.used_bases.add(group["base"])
            for entry in (left, right):
                self.used_keys.add((entry["simplified"], entry["pinyin"]))
                self.used_simplified.add(entry["simplified"])
                words.append(
                    {
                        "simplified": entry["simplified"],
                        "pinyin": entry["pinyin"],
                        "hsk_level": entry["hsk_level"],
                        "frequency_rank": entry.get("frequency_rank"),
                        "tones": list(tones(entry["pinyin"])) or [5],
                    }
                )

        return words, selected


def easy_entry(entry, group):
    tone_seq = tones(entry["pinyin"])
    return (
        group["syllables"] == 1
        and entry["hsk_level"] <= 2
        and (entry.get("frequency_rank") or 10**9) <= 6000
        and len(tone_seq) == 1
        and tone_seq[0] in (1, 3, 4)
    )


def easy_pair(left, right, _group):
    diff = pair_diff(left, right)
    if diff is None:
        return False
    all_tones = set(tones(left["pinyin"]) + tones(right["pinyin"]))
    return all_tones <= {1, 3, 4}


def easy_sort(left, right, _group):
    diff = pair_diff(left, right)
    rank = {((1, 4),): 0, ((1, 3),): 1, ((3, 4),): 2}.get(diff, 3)
    return (
        rank,
        min(
            left.get("frequency_rank") or 10**9,
            right.get("frequency_rank") or 10**9,
        ),
    )


def medium_entry(entry, group):
    tone_seq = tones(entry["pinyin"])
    if entry["hsk_level"] > 4 or (entry.get("frequency_rank") or 10**9) > 8000:
        return False
    if len(tone_seq) != group["syllables"]:
        return False
    if is_yi_bu(entry):
        return False
    if group["syllables"] >= 2 and has_consecutive(tone_seq, (3, 3)):
        return False
    return True


def medium_pair(left, right, group):
    diff = pair_diff(left, right)
    if diff is None:
        return False
    if any(pair in ((2, 3), (3, 2)) for pair in diff):
        return False

    if group["syllables"] == 2:
        all_tones = tones(left["pinyin"]) + tones(right["pinyin"])
        if 3 in all_tones or not set(all_tones) <= {1, 2, 4}:
            return False

    return True


def medium_sort(left, right, group):
    diff = pair_diff(left, right) or ()
    has_t2 = any(2 in pair for pair in diff)
    if group["syllables"] == 1 and has_t2:
        category = 0
    elif group["syllables"] == 1:
        category = 1
    else:
        category = 2

    return (
        category,
        min(
            left.get("frequency_rank") or 10**9,
            right.get("frequency_rank") or 10**9,
        ),
    )


def hard_entry(entry, group):
    tone_seq = tones(entry["pinyin"])
    if entry["hsk_level"] < 2 or entry["hsk_level"] > 6:
        return False
    if (entry.get("frequency_rank") or 10**9) > 20000:
        return False
    return len(tone_seq) == group["syllables"]


def hard_pair(left, right, _group):
    return pair_diff(left, right) is not None


def hard_sort(left, right, group):
    diff = pair_diff(left, right) or ()
    has_t2_t3 = any(pair in ((2, 3), (3, 2)) for pair in diff)
    left_tones = tones(left["pinyin"])
    right_tones = tones(right["pinyin"])
    has_sandhi = has_consecutive(left_tones, (3, 3)) or has_consecutive(right_tones, (3, 3))
    has_t3 = 3 in (left_tones + right_tones)

    if has_t2_t3:
        category = 0
    elif has_sandhi and group["syllables"] == 2:
        category = 1
    elif group["syllables"] == 2:
        category = 2
    else:
        category = 3

    return (
        category,
        -int(has_t3),
        min(
            left.get("frequency_rank") or 10**9,
            right.get("frequency_rank") or 10**9,
        ),
    )


def expert_entry(entry, _group):
    return entry["hsk_level"] >= 6


def expert_pair(left, right, group):
    if syllable_forms(left["pinyin"]) != syllable_forms(right["pinyin"]):
        return False
    left_tones = tones(left["pinyin"])
    right_tones = tones(right["pinyin"])
    if not left_tones and not right_tones:
        return False
    return True


def expert_sort(left, right, group):
    left_tones = tones(left["pinyin"])
    right_tones = tones(right["pinyin"])
    has_neutral = (
        len(left_tones) < group["syllables"]
        or len(right_tones) < group["syllables"]
        or len(left_tones) != len(right_tones)
    )
    has_sandhi = (
        has_consecutive(left_tones, (3, 3))
        or has_consecutive(right_tones, (3, 3))
        or is_yi_bu(left)
        or is_yi_bu(right)
    )
    return (
        -int(has_neutral),
        -int(has_sandhi),
        -int(group["syllables"] >= 2),
        -min(left["hsk_level"], right["hsk_level"]),
        -min(
            left.get("frequency_rank") or 0,
            right.get("frequency_rank") or 0,
        ),
    )


def contrast_summary(selected):
    counts = Counter()
    for _score, _group, left, right in selected:
        diff = pair_diff(left, right)
        if diff is None:
            counts["neutral/other"] += 1
        else:
            counts["/".join(f"T{a}-T{b}" for a, b in diff)] += 1
    return dict(sorted(counts.items()))


def main():
    groups = load_groups()
    builder = PoolBuilder(groups)
    target_groups = WORDS_PER_LEVEL // 2

    easy_words, easy_groups = builder.build(
        "easy", target_groups, easy_entry, easy_pair, easy_sort
    )
    medium_words, medium_groups = builder.build(
        "medium",
        target_groups,
        medium_entry,
        medium_pair,
        medium_sort,
        prefer_mix={0: 20, 1: 10, 2: 20},
    )
    hard_words, hard_groups = builder.build(
        "hard",
        target_groups,
        hard_entry,
        hard_pair,
        hard_sort,
        prefer_mix={0: 25, 1: 10, 2: 10, 3: 5},
    )
    expert_words, expert_groups = builder.build(
        "expert", target_groups, expert_entry, expert_pair, expert_sort
    )

    levels = {
        "easy": {
            "label": "Easy",
            "description": "High-frequency single syllables with clear tone contrasts.",
            "focus": "Tone 1 vs Tone 4 anchors, plus Tone 1/Tone 3 and Tone 3/Tone 4.",
            "tone_contrasts": contrast_summary(easy_groups),
            "words": easy_words,
        },
        "medium": {
            "label": "Medium",
            "description": "Adds Tone 2 and high-frequency two-syllable contrasts.",
            "focus": "Tone 2 vs Tone 1/Tone 4, with high-frequency disyllables; no Tone 2/Tone 3 yet.",
            "tone_contrasts": contrast_summary(medium_groups),
            "words": medium_words,
        },
        "hard": {
            "label": "Hard",
            "description": "Mid-frequency words including the hardest tonal contrasts.",
            "focus": "Tone 2 vs Tone 3 minimal pairs, multiple tone contrasts, and Tone 3 sandhi patterns.",
            "tone_contrasts": contrast_summary(hard_groups),
            "words": hard_words,
        },
        "expert": {
            "label": "Expert",
            "description": "Advanced, lower-frequency words with neutral tones and connected-speech changes.",
            "focus": "Neutral tone, Tone 3 sandhi, 一/不 sandhi, and subtle advanced contrasts.",
            "tone_contrasts": contrast_summary(expert_groups),
            "words": expert_words,
        },
    }

    output = {
        "version": 1,
        "source": "priv/data/hsk_words.json",
        "generated_by": "scripts/generate_tone_pools.py",
        "words_per_level": WORDS_PER_LEVEL,
        "research_basis": [
            "Kiriloff (1969), Wang et al. (1999), Gottfried & Suiter (1997): T1/T4 are easiest and T2/T3 is the most-confused contrast.",
            "Chao (1968), Xu (1997): neutral tone and connected-speech sandhi weaken or shift pitch cues.",
            "Pool design follows perceptual ease -> difficulty: T1/T4 anchors -> add T2 -> add T2/T3 and T3 sandhi -> neutral tone, sandhi, advanced low-frequency words.",
        ],
        "levels": levels,
    }

    for key, level in levels.items():
        assert len(level["words"]) == WORDS_PER_LEVEL, (key, len(level["words"]))
        assert len({(w["simplified"], w["pinyin"]) for w in level["words"]}) == WORDS_PER_LEVEL

    OUTPUT.write_text(json.dumps(output, ensure_ascii=False, indent=2) + "\n")
    print(f"Wrote {OUTPUT}")
    for key, level in levels.items():
        print(
            f"  {key}: {len(level['words'])} words, contrasts: {level['tone_contrasts']}"
        )


if __name__ == "__main__":
    main()
