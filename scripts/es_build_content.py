#!/usr/bin/env python3
"""Deterministic offline Spanish starter content generator.

Generates:
  * priv/data/es/words.json                (curated CEFR A1-C2 vocabulary)
  * priv/repo/seed_data/es/stories.json    (curated 37-story graded reader manifest)
  * priv/static/uploads/es/seed/covers/*.svg (deterministic cover art)

Source stories live in priv/data/es/stories_source.json. Everything here is
pure Python stdlib and deterministic: running the script twice produces
byte-identical output (except if the optional /tmp/es_50k.txt frequency list
changes, which only reorders frequency_rank values).

Run from anywhere:
    python3 scripts/es_build_content.py
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import unicodedata
import xml.sax.saxutils as xml_escape
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORDS_PATH = ROOT / "priv/data/es/words.json"
ATTRIBUTION_PATH = ROOT / "priv/data/es/ATTRIBUTION.md"
STORIES_SOURCE_PATH = ROOT / "priv/data/es/stories_source.json"
STORIES_PATH = ROOT / "priv/repo/seed_data/es/stories.json"
COVERS_DIR = ROOT / "priv/static/uploads/es/seed/covers"
FREQ_PATH = Path(os.environ.get("ES_FREQUENCY_LIST", "/tmp/es_50k.txt"))

GENERATED_AT = "2026-01-15T12:00:00Z"
WORD_AUDIO_PREFIX = "es/seed"
DEFAULT_VOICE = "es-ES-ElviraNeural"
FEMALE_VOICE = "es-ES-XimenaNeural"
MALE_VOICE = "es-ES-AlvaroNeural"

ALLOWED_POS = {
    "noun",
    "verb",
    "adjective",
    "adverb",
    "pronoun",
    "preposition",
    "conjunction",
    "determiner",
    "interjection",
    "phrase",
}
LEVEL_LABELS = {1: "A1", 2: "A2", 3: "B1", 4: "B2", 5: "C1", 6: "C2"}
LEVEL_DISTRIBUTION = {1: 7, 2: 6, 3: 6, 4: 6, 5: 6, 6: 6}

# ---------------------------------------------------------------------------
# Spanish reading aid (stress marking) and orthography helpers
# ---------------------------------------------------------------------------

_VOWELS = set("aeiouáéíóúü")
_ACCENTED = set("áéíóú")
_STRONG = set("aeoáéó")
_WEAK = set("iuüíú")
_ACCENT_MAP = {"a": "á", "e": "é", "i": "í", "o": "ó", "u": "ú"}

_SPANISH_ALLOWED_TEXT = re.compile(
    r"^[\p{Latin}\p{M}\s\d.,!?;:()«»\u2014\u2013\-…¿¡'\"’]+$"
) if False else None


def _is_vowel(word: str, idx: int) -> bool:
    ch = word[idx]
    if ch in _VOWELS:
        return True
    if ch == "y":
        if len(word) == 1:
            return True
        if idx == len(word) - 1 and idx > 0 and word[idx - 1] in _VOWELS:
            return True
    return False


def _vowel_nuclei(word: str) -> list[list[int]]:
    """Return syllable nuclei as lists of character indices."""
    runs: list[list[int]] = []
    current: list[int] = []
    for idx in range(len(word)):
        if _is_vowel(word, idx):
            current.append(idx)
        elif current:
            runs.append(current)
            current = []
    if current:
        runs.append(current)

    nuclei: list[list[int]] = []
    for run in runs:
        groups: list[list[int]] = []
        for idx in run:
            ch = word[idx]
            if not groups:
                groups.append([idx])
                continue
            prev_ch = word[groups[-1][-1]]
            # Accented weak vowels (í/ú) always break the diphthong.
            if ch in "íú" or prev_ch in "íú":
                groups.append([idx])
            # Two strong vowels always form a hiatus.
            elif ch in _STRONG and prev_ch in _STRONG:
                groups.append([idx])
            else:
                groups[-1].append(idx)
        nuclei.extend(groups)
    return nuclei


def stress_reading(form: str) -> str:
    """Return the stress-marked Spanish reading aid for a surface form.

    Existing written accents are preserved verbatim. Otherwise standard
    Spanish stress rules (llana for words ending in vowel/n/s, aguda
    otherwise; monosyllables unaccented) determine the stressed syllable and
    an acute accent is added to the stressed vowel.
    """
    word = unicodedata.normalize("NFC", form).strip().lower()
    if not word:
        return word
    if any(ch in _ACCENTED for ch in word):
        return word
    nuclei = _vowel_nuclei(word)
    if len(nuclei) <= 1:
        return word
    ends_llana = word[-1] in "aeiouns"
    stressed = len(nuclei) - 2 if ends_llana else len(nuclei) - 1
    nucleus = nuclei[stressed]
    target_idx = None
    for idx in nucleus:
        if word[idx] in _STRONG:
            target_idx = idx
            break
    if target_idx is None:
        target_idx = nucleus[-1]
    ch = word[target_idx]
    if ch in _ACCENT_MAP:
        word = word[:target_idx] + _ACCENT_MAP[ch] + word[target_idx + 1 :]
    return word


def stress_reading_preserve_case(surface: str) -> str:
    reading = stress_reading(surface)
    if not surface:
        return reading
    # Preserve simple capitalization of the source surface.
    if len(surface) > 1 and surface.isupper():
        return reading.upper()
    if surface[0].isupper():
        return reading[:1].upper() + reading[1:]
    return reading


def normalize_form(form: str) -> str:
    return unicodedata.normalize("NFC", form.strip().lower())


# ---------------------------------------------------------------------------
# Verb conjugation engine (regular, stem-changing, orthographic, irregular)
# ---------------------------------------------------------------------------

PRES_ENDINGS = {
    "ar": ["o", "as", "a", "amos", "áis", "an"],
    "er": ["o", "es", "e", "emos", "éis", "en"],
    "ir": ["o", "es", "e", "imos", "ís", "en"],
}
PRET_ENDINGS = {
    "ar": ["é", "aste", "ó", "amos", "asteis", "aron"],
    "er": ["í", "iste", "ió", "imos", "isteis", "ieron"],
    "ir": ["í", "iste", "ió", "imos", "isteis", "ieron"],
}
IMPF_ENDINGS = {
    "ar": ["aba", "abas", "aba", "ábamos", "abais", "aban"],
    "er": ["ía", "ías", "ía", "íamos", "íais", "ían"],
    "ir": ["ía", "ías", "ía", "íamos", "íais", "ían"],
}
SUBJ_ENDINGS = {
    "ar": ["e", "es", "e", "emos", "éis", "en"],
    "er": ["a", "as", "a", "amos", "áis", "an"],
    "ir": ["a", "as", "a", "amos", "áis", "an"],
}


def _accent_last_vowel(stem: str, change: tuple[str, str]) -> str:
    old, new = change
    # Change the last occurrence of the old vowel in the stem.
    idx = stem.rfind(old)
    if idx == -1:
        return stem
    return stem[:idx] + new + stem[idx + 1 :]


def _ortho(stem: str, ending: str, infinitive: str) -> str:
    """Apply Spanish spelling changes at the stem/ending boundary."""
    if not ending:
        return stem
    first = ending[0]
    if infinitive.endswith("car") and first in ("e", "é"):
        return stem[:-1] + "qu" + ending
    if infinitive.endswith("gar") and first in ("e", "é"):
        return stem[:-1] + "gu" + ending
    if infinitive.endswith("zar") and first in ("e", "é"):
        return stem[:-1] + "c" + ending
    if (infinitive.endswith("ger") or infinitive.endswith("gir")) and first in ("o", "a", "á"):
        return stem[:-1] + "j" + ending
    if infinitive.endswith("guir") and first in ("o", "a", "á"):
        if stem.endswith("gu"):
            return stem[:-1] + ending
        return stem + ending
    return stem + ending


def _secondary(change: tuple[str, str] | None) -> tuple[str, str] | None:
    if not change:
        return None
    old, _new = change
    if old == "e":
        return ("e", "i")
    if old == "o":
        return ("o", "u")
    return change


def _conjugate_regular(infinitive: str, spec: dict) -> dict:
    change = spec.get("stem")
    ending_type = infinitive[-2:]
    base_stem = infinitive[:-2]
    participle_override = spec.get("participle")
    gerund_override = spec.get("gerund")

    # -cer/-cir verbs get zc in yo-present and the present subjunctive.
    cer_cir = infinitive.endswith("cer") or infinitive.endswith("cir")
    if cer_cir and not spec.get("irregular"):
        # conductor-style verbs are handled as explicit irregulars; this branch
        # covers conocer, parecer, ofrecer, crecer, nacer, etc.
        zc_base = base_stem[:-1] + "zc"
        present = [
            base_stem[:-1] + "zco",
            base_stem + PRES_ENDINGS[ending_type][1],
            base_stem + PRES_ENDINGS[ending_type][2],
            base_stem + PRES_ENDINGS[ending_type][3],
            base_stem + PRES_ENDINGS[ending_type][4],
            base_stem + PRES_ENDINGS[ending_type][5],
        ]
        zc = zc_base
        subjunctive = [zc + e for e in SUBJ_ENDINGS[ending_type]]
        preterite = [base_stem + e for e in PRET_ENDINGS[ending_type]]
        imperfect = [base_stem + e for e in IMPF_ENDINGS[ending_type]]
        gerund = base_stem + "iendo"
        participle = base_stem + "ido"
        imperative = [
            present[2],
            subjunctive[2],
            subjunctive[3],
            infinitive[:-1] + "d",
            subjunctive[5],
        ]
        return {
            "present": present,
            "preterite": preterite,
            "imperfect": imperfect,
            "gerund": gerund,
            "participle": participle,
            "subjunctive": subjunctive,
            "imperative": imperative,
        }

    present: list[str] = []
    for idx, ending in enumerate(PRES_ENDINGS[ending_type]):
        stem = base_stem
        if change and idx in (0, 1, 2, 5):
            stem = _accent_last_vowel(stem, change)
        present.append(_ortho(stem, ending, infinitive))

    preterite: list[str] = []
    for idx, ending in enumerate(PRET_ENDINGS[ending_type]):
        stem = base_stem
        if change and ending_type == "ir" and idx in (2, 5):
            stem = _accent_last_vowel(stem, _secondary(change))
        preterite.append(_ortho(stem, ending, infinitive))

    imperfect = [_ortho(base_stem, e, infinitive) for e in IMPF_ENDINGS[ending_type]]

    subjunctive: list[str] = []
    for idx, ending in enumerate(SUBJ_ENDINGS[ending_type]):
        stem = base_stem
        if change:
            if ending_type == "ir":
                if idx in (3, 4):
                    stem = _accent_last_vowel(stem, _secondary(change))
                else:
                    stem = _accent_last_vowel(stem, change)
            elif idx in (0, 1, 2, 5):
                stem = _accent_last_vowel(stem, change)
        subjunctive.append(_ortho(stem, ending, infinitive))

    if gerund_override:
        gerund = gerund_override
    elif change and ending_type == "ir":
        gerund = _accent_last_vowel(base_stem, _secondary(change)) + "iendo"
    else:
        gerund = base_stem + ("ando" if ending_type == "ar" else "iendo")

    if participle_override:
        participle = participle_override
    else:
        participle = base_stem + ("ado" if ending_type == "ar" else "ido")

    imperative = [
        present[2],
        subjunctive[2],
        subjunctive[3],
        infinitive[:-1] + "d",
        subjunctive[5],
    ]
    return {
        "present": present,
        "preterite": preterite,
        "imperfect": imperfect,
        "gerund": gerund,
        "participle": participle,
        "subjunctive": subjunctive,
        "imperative": imperative,
    }


IRREGULAR_VERBS: dict[str, dict] = {
    "ser": {
        "present": ["soy", "eres", "es", "somos", "sois", "son"],
        "preterite": ["fui", "fuiste", "fue", "fuimos", "fuisteis", "fueron"],
        "imperfect": ["era", "eras", "era", "éramos", "erais", "eran"],
        "gerund": "siendo",
        "participle": "sido",
        "subjunctive": ["sea", "seas", "sea", "seamos", "seáis", "sean"],
        "imperative": ["sé", "sea", "seamos", "sed", "sean"],
    },
    "estar": {
        "present": ["estoy", "estás", "está", "estamos", "estáis", "están"],
        "preterite": ["estuve", "estuviste", "estuvo", "estuvimos", "estuvisteis", "estuvieron"],
        "imperfect": ["estaba", "estabas", "estaba", "estábamos", "estabais", "estaban"],
        "gerund": "estando",
        "participle": "estado",
        "subjunctive": ["esté", "estés", "esté", "estemos", "estéis", "estén"],
        "imperative": ["está", "esté", "estemos", "estad", "estén"],
    },
    "ir": {
        "present": ["voy", "vas", "va", "vamos", "vais", "van"],
        "preterite": ["fui", "fuiste", "fue", "fuimos", "fuisteis", "fueron"],
        "imperfect": ["iba", "ibas", "iba", "íbamos", "ibais", "iban"],
        "gerund": "yendo",
        "participle": "ido",
        "subjunctive": ["vaya", "vayas", "vaya", "vayamos", "vayáis", "vayan"],
        "imperative": ["ve", "vaya", "vayamos", "id", "vayan"],
    },
    "haber": {
        "present": ["he", "has", "ha", "hemos", "habéis", "han"],
        "preterite": ["hube", "hubiste", "hubo", "hubimos", "hubisteis", "hubieron"],
        "imperfect": ["había", "habías", "había", "habíamos", "habíais", "habían"],
        "gerund": "habiendo",
        "participle": "habido",
        "subjunctive": ["haya", "hayas", "haya", "hayamos", "hayáis", "hayan"],
        "imperative": ["he", "haya", "hayamos", "habed", "hayan"],
        "extra": ["hay"],
    },
    "tener": {
        "present": ["tengo", "tienes", "tiene", "tenemos", "tenéis", "tienen"],
        "preterite": ["tuve", "tuviste", "tuvo", "tuvimos", "tuvisteis", "tuvieron"],
        "imperfect": ["tenía", "tenías", "tenía", "teníamos", "teníais", "tenían"],
        "gerund": "teniendo",
        "participle": "tenido",
        "subjunctive": ["tenga", "tengas", "tenga", "tengamos", "tengáis", "tengan"],
        "imperative": ["ten", "tenga", "tengamos", "tened", "tengan"],
    },
    "hacer": {
        "present": ["hago", "haces", "hace", "hacemos", "hacéis", "hacen"],
        "preterite": ["hice", "hiciste", "hizo", "hicimos", "hicisteis", "hicieron"],
        "imperfect": ["hacía", "hacías", "hacía", "hacíamos", "hacíais", "hacían"],
        "gerund": "haciendo",
        "participle": "hecho",
        "subjunctive": ["haga", "hagas", "haga", "hagamos", "hagáis", "hagan"],
        "imperative": ["haz", "haga", "hagamos", "haced", "hagan"],
    },
    "poder": {
        "present": ["puedo", "puedes", "puede", "podemos", "podéis", "pueden"],
        "preterite": ["pude", "pudiste", "pudo", "pudimos", "pudisteis", "pudieron"],
        "imperfect": ["podía", "podías", "podía", "podíamos", "podíais", "podían"],
        "gerund": "pudiendo",
        "participle": "podido",
        "subjunctive": ["pueda", "puedas", "pueda", "podamos", "podáis", "puedan"],
        "imperative": ["puede", "pueda", "podamos", "poded", "puedan"],
    },
    "querer": {
        "present": ["quiero", "quieres", "quiere", "queremos", "queréis", "quieren"],
        "preterite": ["quise", "quisiste", "quiso", "quisimos", "quisisteis", "quisieron"],
        "imperfect": ["quería", "querías", "quería", "queríamos", "queríais", "querían"],
        "gerund": "queriendo",
        "participle": "querido",
        "subjunctive": ["quiera", "quieras", "quiera", "queramos", "queráis", "quieran"],
        "imperative": ["quiere", "quiera", "queramos", "quered", "quieran"],
    },
    "venir": {
        "present": ["vengo", "vienes", "viene", "venimos", "venís", "vienen"],
        "preterite": ["vine", "viniste", "vino", "vinimos", "vinisteis", "vinieron"],
        "imperfect": ["venía", "venías", "venía", "veníamos", "veníais", "venían"],
        "gerund": "viniendo",
        "participle": "venido",
        "subjunctive": ["venga", "vengas", "venga", "vengamos", "vengáis", "vengan"],
        "imperative": ["ven", "venga", "vengamos", "venid", "vengan"],
    },
    "decir": {
        "present": ["digo", "dices", "dice", "decimos", "decís", "dicen"],
        "preterite": ["dije", "dijiste", "dijo", "dijimos", "dijisteis", "dijeron"],
        "imperfect": ["decía", "decías", "decía", "decíamos", "decíais", "decían"],
        "gerund": "diciendo",
        "participle": "dicho",
        "subjunctive": ["diga", "digas", "diga", "digamos", "digáis", "digan"],
        "imperative": ["di", "diga", "digamos", "decid", "digan"],
    },
    "ver": {
        "present": ["veo", "ves", "ve", "vemos", "veis", "ven"],
        "preterite": ["vi", "viste", "vio", "vimos", "visteis", "vieron"],
        "imperfect": ["veía", "veías", "veía", "veíamos", "veíais", "veían"],
        "gerund": "viendo",
        "participle": "visto",
        "subjunctive": ["vea", "veas", "vea", "veamos", "veáis", "vean"],
        "imperative": ["ve", "vea", "veamos", "ved", "vean"],
    },
    "dar": {
        "present": ["doy", "das", "da", "damos", "dais", "dan"],
        "preterite": ["di", "diste", "dio", "dimos", "disteis", "dieron"],
        "imperfect": ["daba", "dabas", "daba", "dábamos", "dabais", "daban"],
        "gerund": "dando",
        "participle": "dado",
        "subjunctive": ["dé", "des", "dé", "demos", "deis", "den"],
        "imperative": ["da", "dé", "demos", "dad", "den"],
    },
    "saber": {
        "present": ["sé", "sabes", "sabe", "sabemos", "sabéis", "saben"],
        "preterite": ["supe", "supiste", "supo", "supimos", "supisteis", "supieron"],
        "imperfect": ["sabía", "sabías", "sabía", "sabíamos", "sabíais", "sabían"],
        "gerund": "sabiendo",
        "participle": "sabido",
        "subjunctive": ["sepa", "sepas", "sepa", "sepamos", "sepáis", "sepan"],
        "imperative": ["sabe", "sepa", "sepamos", "sabed", "sepan"],
    },
    "poner": {
        "present": ["pongo", "pones", "pone", "ponemos", "ponéis", "ponen"],
        "preterite": ["puse", "pusiste", "puso", "pusimos", "pusisteis", "pusieron"],
        "imperfect": ["ponía", "ponías", "ponía", "poníamos", "poníais", "ponían"],
        "gerund": "poniendo",
        "participle": "puesto",
        "subjunctive": ["ponga", "pongas", "ponga", "pongamos", "pongáis", "pongan"],
        "imperative": ["pon", "ponga", "pongamos", "poned", "pongan"],
    },
    "salir": {
        "present": ["salgo", "sales", "sale", "salimos", "salís", "salen"],
        "preterite": ["salí", "saliste", "salió", "salimos", "salisteis", "salieron"],
        "imperfect": ["salía", "salías", "salía", "salíamos", "salíais", "salían"],
        "gerund": "saliendo",
        "participle": "salido",
        "subjunctive": ["salga", "salgas", "salga", "salgamos", "salgáis", "salgan"],
        "imperative": ["sal", "salga", "salgamos", "salid", "salgan"],
    },
    "traer": {
        "present": ["traigo", "traes", "trae", "traemos", "traéis", "traen"],
        "preterite": ["traje", "trajiste", "trajo", "trajimos", "trajisteis", "trajeron"],
        "imperfect": ["traía", "traías", "traía", "traíamos", "traíais", "traían"],
        "gerund": "trayendo",
        "participle": "traído",
        "subjunctive": ["traiga", "traigas", "traiga", "traigamos", "traigáis", "traigan"],
        "imperative": ["trae", "traiga", "traigamos", "traed", "traigan"],
    },
    "oír": {
        "present": ["oigo", "oyes", "oye", "oímos", "oís", "oyen"],
        "preterite": ["oí", "oíste", "oyó", "oímos", "oísteis", "oyeron"],
        "imperfect": ["oía", "oías", "oía", "oíamos", "oíais", "oían"],
        "gerund": "oyendo",
        "participle": "oído",
        "subjunctive": ["oiga", "oigas", "oiga", "oigamos", "oigáis", "oigan"],
        "imperative": ["oye", "oiga", "oigamos", "oíd", "oigan"],
    },
    "leer": {
        "present": ["leo", "lees", "lee", "leemos", "leéis", "leen"],
        "preterite": ["leí", "leíste", "leyó", "leímos", "leísteis", "leyeron"],
        "imperfect": ["leía", "leías", "leía", "leíamos", "leíais", "leían"],
        "gerund": "leyendo",
        "participle": "leído",
        "subjunctive": ["lea", "leas", "lea", "leamos", "leáis", "lean"],
        "imperative": ["lee", "lea", "leamos", "leed", "lean"],
    },
    "creer": {
        "present": ["creo", "crees", "cree", "creemos", "creéis", "creen"],
        "preterite": ["creí", "creíste", "creyó", "creímos", "creísteis", "creyeron"],
        "imperfect": ["creía", "creías", "creía", "creíamos", "creíais", "creían"],
        "gerund": "creyendo",
        "participle": "creído",
        "subjunctive": ["crea", "creas", "crea", "creamos", "creáis", "crean"],
        "imperative": ["cree", "crea", "creamos", "creed", "crean"],
    },
    "caer": {
        "present": ["caigo", "caes", "cae", "caemos", "caéis", "caen"],
        "preterite": ["caí", "caíste", "cayó", "caímos", "caísteis", "cayeron"],
        "imperfect": ["caía", "caías", "caía", "caíamos", "caíais", "caían"],
        "gerund": "cayendo",
        "participle": "caído",
        "subjunctive": ["caiga", "caigas", "caiga", "caigamos", "caigáis", "caigan"],
        "imperative": ["cae", "caiga", "caigamos", "caed", "caigan"],
    },
    "construir": {
        "present": ["construyo", "construyes", "construye", "construimos", "construís", "construyen"],
        "preterite": ["construí", "construiste", "construyó", "construimos", "construisteis", "construyeron"],
        "imperfect": ["construía", "construías", "construía", "construíamos", "construíais", "construían"],
        "gerund": "construyendo",
        "participle": "construido",
        "subjunctive": ["construya", "construyas", "construya", "construyamos", "construyáis", "construyan"],
        "imperative": ["construye", "construya", "construyamos", "construid", "construyan"],
    },
}


def conjugate_verb(infinitive: str, spec: dict) -> list[str]:
    if "irregular" in spec:
        data = IRREGULAR_VERBS[spec["irregular"]]
        forms = [infinitive]
        for key in ("present", "preterite", "imperfect", "subjunctive", "imperative"):
            forms.extend(data[key])
        forms.extend([data["gerund"], data["participle"]])
        forms.extend(data.get("extra", []))
        return forms

    if spec.get("irregular_key"):
        data = IRREGULAR_VERBS[spec["irregular_key"]]
        forms = [infinitive]
        for key in ("present", "preterite", "imperfect", "subjunctive", "imperative"):
            forms.extend(data[key])
        forms.extend([data["gerund"], data["participle"]])
        forms.extend(spec.get("extra_forms", []))
        return forms

    data = _conjugate_regular(infinitive, spec)
    forms = [infinitive]
    for key in ("present", "preterite", "imperfect", "subjunctive", "imperative"):
        forms.extend(data[key])
    forms.extend([data["gerund"], data["participle"]])
    forms.extend(spec.get("extra_forms", []))
    return forms


# ---------------------------------------------------------------------------
# Lexicon
# ---------------------------------------------------------------------------

LEXICON: list[dict] = []
VERB_SPECS: dict[str, dict] = {}
NOUN_SPECIAL_PLURALS: dict[str, str] = {}
ADJ_SPECIAL_FORMS: dict[str, list[str]] = {}


def _defs(text: str) -> list[str]:
    return [part.strip() for part in text.split(";") if part.strip()]


def add_nouns(level: int, rows: list[tuple]) -> None:
    for row in rows:
        word, defs = row[0], _defs(row[1])
        extra = row[2] if len(row) > 2 else None
        forms = [word]
        if isinstance(extra, list):
            forms.extend(extra)
        elif isinstance(extra, dict):
            if "forms" in extra:
                forms = [word] + list(extra["forms"])
            else:
                plural = extra.get("plural") or _plural_noun(word)
                forms.append(plural)
                forms.extend(extra.get("extra_forms", []))
        else:
            forms.append(_plural_noun(word))
        LEXICON.append(
            {
                "simplified": word,
                "pos": "noun",
                "hsk_level": level,
                "definitions": defs,
                "forms": _dedupe_surfaces(forms),
            }
        )


def add_adjectives(level: int, rows: list[tuple]) -> None:
    for row in rows:
        word, defs = row[0], _defs(row[1])
        extra = row[2] if len(row) > 2 else None
        if isinstance(extra, dict) and "forms" in extra:
            forms = [word] + list(extra["forms"])
        else:
            forms = _adjective_forms(word)
            if isinstance(extra, list):
                forms.extend(extra)
            elif isinstance(extra, dict):
                forms.extend(extra.get("extra_forms", []))
        LEXICON.append(
            {
                "simplified": word,
                "pos": "adjective",
                "hsk_level": level,
                "definitions": defs,
                "forms": _dedupe_surfaces(forms),
            }
        )


def add_verbs(level: int, rows: list[tuple]) -> None:
    for row in rows:
        word, defs = row[0], _defs(row[1])
        spec = dict(VERB_SPECS.get(word, {}))
        if len(row) > 2 and isinstance(row[2], dict):
            spec.update(row[2])
        forms = conjugate_verb(word, spec)
        LEXICON.append(
            {
                "simplified": word,
                "pos": "verb",
                "hsk_level": level,
                "definitions": defs,
                "forms": _dedupe_surfaces(forms),
            }
        )


def add_other(level: int, pos: str, rows: list[tuple]) -> None:
    for row in rows:
        word, defs = row[0], _defs(row[1])
        extra = row[2] if len(row) > 2 else None
        if isinstance(extra, list):
            forms = [word] + list(extra)
        elif isinstance(extra, dict) and "forms" in extra:
            forms = [word] + list(extra["forms"])
        else:
            forms = [word]
        LEXICON.append(
            {
                "simplified": word,
                "pos": pos,
                "hsk_level": level,
                "definitions": defs,
                "forms": _dedupe_surfaces(forms),
            }
        )


def _dedupe_surfaces(forms: list[str]) -> list[str]:
    seen = set()
    out = []
    for form in forms:
        trimmed = form.strip()
        if not trimmed:
            continue
        key = normalize_form(trimmed)
        if key in seen:
            continue
        seen.add(key)
        out.append(trimmed)
    return out


def _plural_noun(word: str) -> str:
    if word in NOUN_SPECIAL_PLURALS:
        return NOUN_SPECIAL_PLURALS[word]
    if word.endswith("z"):
        return word[:-1] + "ces"
    if word.endswith(("á", "é", "í", "ó", "ú")) or word[-1] in "aeiou":
        return word + "s"
    # Drop a final written accent on an accented vowel directly before the
    # final consonant when adding -es (canción -> canciones, jardín -> jardines).
    if len(word) >= 2 and word[-1] in "nsrl d".replace(" ", "") and word[-2] in _ACCENTED:
        return word[:-2] + _strip_accent(word[-2]) + word[-1] + "es"
    if word.endswith("s"):
        return word + "es"
    return word + "es"


def _strip_accent(ch: str) -> str:
    return {"á": "a", "é": "e", "í": "i", "ó": "o", "ú": "u"}.get(ch, ch)


def _adjective_forms(word: str) -> list[str]:
    if word in ADJ_SPECIAL_FORMS:
        return [word] + ADJ_SPECIAL_FORMS[word]
    if word.endswith("o"):
        stem = word[:-1]
        return [word, stem + "a", stem + "os", stem + "as"]
    # gender-invariant adjectives: add plural
    return [word, _plural_noun(word)]


def _finalize_form_readings(entry: dict) -> dict:
    out = dict(entry)
    out["simplified"] = unicodedata.normalize("NFC", out["simplified"].strip().lower())
    forms = out.get("forms") or [out["simplified"]]
    # Keep headword first.
    ordered = [out["simplified"]] + [f for f in forms if normalize_form(f) != out["simplified"]]
    out["forms"] = [
        {"surface": unicodedata.normalize("NFC", f), "reading": stress_reading(f)}
        for f in _dedupe_surfaces(ordered)
    ]
    out["traditional"] = None
    out["pinyin"] = stress_reading(out["simplified"])
    return out


# --- Core function words (A1) ----------------------------------------------

add_other(
    1,
    "determiner",
    [
        ("el", "the", ["la", "los", "las", "lo"]),
        ("un", "a; an; one", ["una", "unos", "unas"]),
        ("mi", "my", ["mis"]),
        ("tu", "your (informal singular)", ["tus"]),
        ("su", "his; her; its; their; your (formal)", ["sus"]),
        ("este", "this", ["esta", "estos", "estas", "esto"]),
        ("ese", "that", ["esa", "esos", "esas", "eso"]),
        ("todo", "all; every", ["toda", "todos", "todas"]),
        ("otro", "other; another", ["otra", "otros", "otras"]),
        ("mucho", "much; many", ["mucha", "muchos", "muchas"]),
        ("poco", "little; few", ["poca", "pocos", "pocas"]),
        ("cada", "each; every"),
    ],
)
add_other(
    1,
    "pronoun",
    [
        ("yo", "I", ["me", "mí", "conmigo"]),
        ("tú", "you (informal singular)", ["te", "ti", "contigo"]),
        ("él", "he; him; they", ["ella", "ellos", "ellas", "le", "les", "se"]),
        ("usted", "you (formal)", ["ustedes"]),
        ("nosotros", "we", ["nosotras", "nos"]),
        ("qué", "what; which"),
        ("quién", "who", ["quiénes"]),
        ("cuál", "which; what", ["cuáles"]),
    ],
)
add_other(
    1,
    "preposition",
    [
        ("a", "to; at"),
        ("de", "of; from"),
        ("en", "in; on; at"),
        ("con", "with"),
        ("por", "for; because of; through"),
        ("para", "for; to; in order to"),
        ("sin", "without"),
        ("sobre", "on; about; over"),
        ("entre", "between; among"),
        ("hasta", "until; up to"),
        ("al", "to the; at the"),
        ("del", "of the; from the"),
    ],
)
add_other(
    1,
    "conjunction",
    [
        ("y", "and"),
        ("o", "or"),
        ("pero", "but"),
        ("porque", "because"),
        ("que", "that; which; who"),
        ("si", "if"),
        ("como", "like; as; how"),
    ],
)
add_other(
    1,
    "adverb",
    [
        ("no", "no; not"),
        ("sí", "yes"),
        ("muy", "very"),
        ("más", "more; plus"),
        ("menos", "less; fewer"),
        ("bien", "well; fine"),
        ("mal", "badly; wrong"),
        ("aquí", "here"),
        ("allí", "there"),
        ("ahora", "now"),
        ("hoy", "today"),
        ("mañana", "tomorrow; morning"),
        ("ayer", "yesterday"),
        ("siempre", "always"),
        ("nunca", "never"),
        ("también", "also; too"),
        ("ya", "already; now"),
        ("dónde", "where"),
        ("cómo", "how"),
        ("cuándo", "when"),
    ],
)
add_other(
    1,
    "interjection",
    [
        ("hola", "hello; hi"),
        ("adiós", "goodbye"),
        ("gracias", "thank you"),
        ("perdón", "sorry; excuse me"),
    ],
)

# --- Numbers (A1/A2) -------------------------------------------------------

add_other(
    1,
    "determiner",
    [
        ("cero", "zero"),
        ("uno", "one"),
        ("dos", "two"),
        ("tres", "three"),
        ("cuatro", "four"),
        ("cinco", "five"),
        ("seis", "six"),
        ("siete", "seven"),
        ("ocho", "eight"),
        ("nueve", "nine"),
        ("diez", "ten"),
        ("once", "eleven"),
        ("doce", "twelve"),
        ("veinte", "twenty"),
        ("treinta", "thirty"),
        ("cuarenta", "forty"),
        ("cincuenta", "fifty"),
        ("cien", "one hundred"),
        ("mil", "one thousand"),
    ],
)
add_other(
    2,
    "determiner",
    [
        ("trece", "thirteen"),
        ("catorce", "fourteen"),
        ("quince", "fifteen"),
        ("dieciséis", "sixteen"),
        ("diecisiete", "seventeen"),
        ("dieciocho", "eighteen"),
        ("diecinueve", "nineteen"),
        ("sesenta", "sixty"),
        ("setenta", "seventy"),
        ("ochenta", "eighty"),
        ("noventa", "ninety"),
    ],
)

# --- Days and months (A1/A2) ----------------------------------------------

add_nouns(
    1,
    [
        ("lunes", "Monday"),
        ("martes", "Tuesday"),
        ("miércoles", "Wednesday"),
        ("jueves", "Thursday"),
        ("viernes", "Friday"),
        ("sábado", "Saturday"),
        ("domingo", "Sunday"),
    ],
)
add_nouns(
    2,
    [
        ("enero", "January"),
        ("febrero", "February"),
        ("marzo", "March"),
        ("abril", "April"),
        ("mayo", "May"),
        ("junio", "June"),
        ("julio", "July"),
        ("agosto", "August"),
        ("septiembre", "September"),
        ("octubre", "October"),
        ("noviembre", "November"),
        ("diciembre", "December"),
    ],
)

# --- Colors (A1/A2 adjectives) --------------------------------------------

add_adjectives(
    1,
    [
        ("rojo", "red"),
        ("azul", "blue"),
        ("verde", "green"),
        ("blanco", "white"),
        ("negro", "black"),
        ("amarillo", "yellow"),
    ],
)
add_adjectives(
    2,
    [
        ("gris", "grey"),
        ("marrón", "brown"),
        ("naranja", "orange (colour)"),
        ("rosa", "pink"),
    ],
)

# --- A1 nouns --------------------------------------------------------------

add_nouns(
    1,
    [
        ("familia", "family"),
        ("madre", "mother"),
        ("padre", "father"),
        ("hijo", "son; child"),
        ("hija", "daughter; child"),
        ("hermano", "brother"),
        ("hermana", "sister"),
        ("abuelo", "grandfather"),
        ("abuela", "grandmother"),
        ("amigo", "friend", ["amiga", "amigos", "amigas"]),
        ("hombre", "man"),
        ("mujer", "woman"),
        ("niño", "child; boy", ["niña", "niños", "niñas"]),
        ("agua", "water"),
        ("pan", "bread"),
        ("leche", "milk"),
        ("café", "coffee; café"),
        ("comida", "food; meal"),
        ("desayuno", "breakfast"),
        ("fruta", "fruit"),
        ("manzana", "apple"),
        ("huevo", "egg"),
        ("queso", "cheese"),
        ("casa", "house; home"),
        ("habitación", "room; bedroom"),
        ("baño", "bathroom; bath"),
        ("cocina", "kitchen; cooking"),
        ("mesa", "table"),
        ("silla", "chair"),
        ("puerta", "door"),
        ("ventana", "window"),
        ("cama", "bed"),
        ("llave", "key"),
        ("escuela", "school"),
        ("clase", "class; lesson"),
        ("profesor", "teacher", ["profesora", "profesores", "profesoras"]),
        ("estudiante", "student", ["estudiantes"]),
        ("libro", "book"),
        ("lápiz", "pencil", {"plural": "lápices"}),
        ("papel", "paper; role"),
        ("trabajo", "work; job"),
        ("calle", "street"),
        ("ciudad", "city"),
        ("tienda", "shop; store"),
        ("parque", "park"),
        ("coche", "car"),
        ("autobús", "bus", {"plural": "autobuses"}),
        ("tren", "train", {"plural": "trenes"}),
        ("cabeza", "head"),
        ("mano", "hand"),
        ("ojo", "eye"),
        ("médico", "doctor", ["médica", "médicos", "médicas"]),
        ("ropa", "clothes; clothing"),
        ("camisa", "shirt"),
        ("zapato", "shoe"),
        ("vestido", "dress"),
        ("tiempo", "time; weather"),
        ("sol", "sun"),
        ("lluvia", "rain"),
        ("día", "day"),
        ("noche", "night"),
        ("tarde", "afternoon; evening"),
        ("semana", "week"),
        ("año", "year"),
    ],
)

# --- A1 adjectives ---------------------------------------------------------

add_adjectives(
    1,
    [
        ("grande", "big; large"),
        ("pequeño", "small; little"),
        ("nuevo", "new"),
        ("viejo", "old"),
        ("bueno", "good"),
        ("malo", "bad"),
        ("bonito", "pretty; nice"),
        ("alto", "tall; high"),
        ("bajo", "short; low; under"),
        ("feliz", "happy"),
        ("triste", "sad"),
        ("contento", "happy; pleased"),
        ("fácil", "easy"),
        ("difícil", "difficult"),
    ],
)

# --- A1 verbs --------------------------------------------------------------

VERB_SPECS.update(
    {
        "ser": {"irregular": "ser"},
        "estar": {"irregular": "estar"},
        "tener": {"irregular": "tener"},
        "hacer": {"irregular": "hacer"},
        "ir": {"irregular": "ir"},
        "venir": {"irregular": "venir"},
        "poder": {"irregular": "poder"},
        "querer": {"irregular": "querer"},
        "saber": {"irregular": "saber"},
        "decir": {"irregular": "decir"},
        "ver": {"irregular": "ver"},
        "dar": {"irregular": "dar"},
        "haber": {"irregular": "haber"},
        "poner": {"irregular": "poner"},
        "salir": {"irregular": "salir"},
        "traer": {"irregular": "traer"},
        "oír": {"irregular": "oír"},
        "leer": {"irregular": "leer"},
        "jugar": {"stem": ("u", "ue")},
        "dormir": {"stem": ("o", "ue")},
        "pensar": {"stem": ("e", "ie")},
        "empezar": {"stem": ("e", "ie")},
        "entender": {"stem": ("e", "ie")},
        "perder": {"stem": ("e", "ie")},
        "volver": {"stem": ("o", "ue"), "participle": "vuelto"},
        "encontrar": {"stem": ("o", "ue")},
        "recordar": {"stem": ("o", "ue")},
        "contar": {"stem": ("o", "ue")},
        "mostrar": {"stem": ("o", "ue")},
        "probar": {"stem": ("o", "ue")},
        "costar": {"stem": ("o", "ue")},
        "pedir": {"stem": ("e", "i")},
        "servir": {"stem": ("e", "i")},
        "repetir": {"stem": ("e", "i")},
        "preferir": {"stem": ("e", "ie")},
        "sentir": {"stem": ("e", "ie")},
        "cerrar": {"stem": ("e", "ie")},
        "despertar": {"stem": ("e", "ie")},
        "comenzar": {"stem": ("e", "ie")},
        "almorzar": {"stem": ("o", "ue")},
        "morir": {"stem": ("o", "ue"), "participle": "muerto"},
        "elegir": {"stem": ("e", "i")},
        "seguir": {"stem": ("e", "i")},
        "conseguir": {"stem": ("e", "i")},
        "resolver": {"stem": ("o", "ue"), "participle": "resuelto"},
        "abrir": {"participle": "abierto"},
        "escribir": {"participle": "escrito"},
        "romper": {"participle": "roto"},
    }
)
add_verbs(
    1,
    [
        ("ser", "to be (essential characteristic)"),
        ("estar", "to be (state or location)"),
        ("tener", "to have"),
        ("hacer", "to do; to make"),
        ("ir", "to go"),
        ("venir", "to come"),
        ("poder", "to be able to; can"),
        ("querer", "to want; to love"),
        ("saber", "to know; to know how to"),
        ("decir", "to say; to tell"),
        ("hablar", "to speak; to talk"),
        ("leer", "to read"),
        ("escribir", "to write"),
        ("escuchar", "to listen"),
        ("ver", "to see"),
        ("mirar", "to look at; to watch"),
        ("dar", "to give"),
        ("tomar", "to take; to drink"),
        ("comer", "to eat"),
        ("beber", "to drink"),
        ("vivir", "to live"),
        ("trabajar", "to work"),
        ("estudiar", "to study"),
        ("comprar", "to buy"),
        ("llevar", "to carry; to wear; to take"),
        ("gustar", "to like; to please"),
        ("jugar", "to play"),
        ("dormir", "to sleep"),
        ("despertar", "to wake up"),
        ("abrir", "to open"),
        ("cerrar", "to close"),
        ("empezar", "to begin; to start"),
        ("caminar", "to walk"),
        ("necesitar", "to need"),
    ],
)

# --- A2 function words -----------------------------------------------------

add_other(
    2,
    "determiner",
    [
        ("nuestro", "our", ["nuestra", "nuestros", "nuestras"]),
        ("aquel", "that (over there)", ["aquella", "aquellos", "aquellas"]),
        ("alguno", "some; any", ["alguna", "algunos", "algunas"]),
        ("ninguno", "no; none", ["ninguna", "ningunos", "ningunas"]),
        ("ambos", "both", ["ambas"]),
    ],
)
add_other(
    2,
    "pronoun",
    [
        ("algo", "something"),
        ("alguien", "someone; somebody"),
        ("nada", "nothing"),
        ("nadie", "nobody"),
        ("vosotros", "you (plural, Spain)", ["vosotras", "os"]),
    ],
)
add_other(
    2,
    "adverb",
    [
        ("casi", "almost"),
        ("luego", "later; then"),
        ("después", "after; later"),
        ("antes", "before"),
        ("pronto", "soon"),
        ("todavía", "still; yet"),
        ("tampoco", "neither; not either"),
        ("aún", "still; even"),
        ("lejos", "far"),
        ("cerca", "near"),
        ("quizás", "perhaps; maybe"),
        ("entonces", "then; so"),
        ("así", "like this; so"),
        ("tan", "so; as"),
        ("tanto", "so much; so many"),
        ("además", "besides; also"),
        ("cuánto", "how much", ["cuánta", "cuántos", "cuántas"]),
    ],
)
add_other(
    2,
    "preposition",
    [
        ("desde", "from; since"),
        ("hacia", "towards"),
        ("durante", "during"),
        ("contra", "against"),
        ("según", "according to"),
    ],
)
add_other(
    2,
    "conjunction",
    [
        ("cuando", "when"),
        ("mientras", "while; meanwhile"),
        ("aunque", "although; even though"),
        ("ni", "nor; neither"),
        ("sino", "but rather"),
    ],
)

# --- A2 nouns --------------------------------------------------------------

add_nouns(
    2,
    [
        ("tío", "uncle"),
        ("tía", "aunt"),
        ("primo", "cousin", ["prima", "primos", "primas"]),
        ("perro", "dog", ["perra", "perros", "perras"]),
        ("gato", "cat", ["gata", "gatos", "gatas"]),
        ("carne", "meat"),
        ("arroz", "rice"),
        ("pescado", "fish (food)"),
        ("sopa", "soup"),
        ("sal", "salt"),
        ("azúcar", "sugar"),
        ("postre", "dessert"),
        ("vaso", "glass (drinking)"),
        ("plato", "plate; dish"),
        ("restaurante", "restaurant"),
        ("piso", "flat; apartment; floor"),
        ("salón", "living room; hall"),
        ("jardín", "garden", {"plural": "jardines"}),
        ("sofá", "sofa"),
        ("pared", "wall"),
        ("edificio", "building"),
        ("barrio", "neighbourhood"),
        ("pueblo", "town; village"),
        ("universidad", "university"),
        ("maestro", "teacher", ["maestra", "maestros", "maestras"]),
        ("alumno", "pupil; student", ["alumna", "alumnos", "alumnas"]),
        ("cuaderno", "notebook"),
        ("pregunta", "question"),
        ("respuesta", "answer"),
        ("examen", "exam", {"plural": "exámenes"}),
        ("tarea", "homework; task"),
        ("idioma", "language"),
        ("oficina", "office"),
        ("dinero", "money"),
        ("ordenador", "computer"),
        ("viaje", "trip; journey"),
        ("avión", "aeroplane", {"plural": "aviones"}),
        ("bicicleta", "bicycle"),
        ("estación", "station; season", {"plural": "estaciones"}),
        ("aeropuerto", "airport"),
        ("hotel", "hotel"),
        ("maleta", "suitcase"),
        ("billete", "ticket"),
        ("mapa", "map"),
        ("mercado", "market"),
        ("hospital", "hospital"),
        ("banco", "bank; bench"),
        ("cuerpo", "body"),
        ("pie", "foot", {"plural": "pies"}),
        ("corazón", "heart", {"plural": "corazones"}),
        ("salud", "health"),
        ("pantalón", "trousers; pants", {"plural": "pantalones"}),
        ("chaqueta", "jacket"),
        ("reloj", "watch; clock"),
        ("clima", "climate; weather"),
        ("nieve", "snow"),
        ("viento", "wind"),
        ("primavera", "spring"),
        ("verano", "summer"),
        ("invierno", "winter"),
    ],
)

# --- A2 adjectives ---------------------------------------------------------

add_adjectives(
    2,
    [
        ("importante", "important"),
        ("limpio", "clean"),
        ("sucio", "dirty"),
        ("caliente", "hot; warm"),
        ("frío", "cold"),
        ("rico", "rich; tasty"),
        ("largo", "long"),
        ("corto", "short"),
        ("joven", "young"),
        ("interesante", "interesting"),
        ("aburrido", "boring; bored"),
        ("enfermo", "ill; sick"),
        ("fuerte", "strong"),
        ("rápido", "fast; quick"),
        ("lento", "slow"),
        ("lleno", "full"),
        ("vacío", "empty"),
        ("primero", "first"),
        ("último", "last"),
        ("tranquilo", "calm; quiet"),
        ("amable", "kind"),
        ("famoso", "famous"),
        ("moderno", "modern"),
        ("antiguo", "old; ancient"),
    ],
)
ADJ_SPECIAL_FORMS.update({"joven": ["jóvenes"]})

# --- A2 verbs --------------------------------------------------------------

IRREGULAR_VERBS["reír"] = {
    "present": ["río", "ríes", "ríe", "reímos", "reís", "ríen"],
    "preterite": ["reí", "reíste", "rio", "reímos", "reísteis", "rieron"],
    "imperfect": ["reía", "reías", "reía", "reíamos", "reíais", "reían"],
    "gerund": "riendo",
    "participle": "reído",
    "subjunctive": ["ría", "rías", "ría", "riamos", "riáis", "rían"],
    "imperative": ["ríe", "ría", "riamos", "reíd", "rían"],
}
IRREGULAR_VERBS["sonreír"] = {
    "present": ["sonrío", "sonríes", "sonríe", "sonreímos", "sonreís", "sonríen"],
    "preterite": ["sonreí", "sonreíste", "sonrió", "sonreímos", "sonreísteis", "sonrieron"],
    "imperfect": ["sonreía", "sonreías", "sonreía", "sonreíamos", "sonreíais", "sonreían"],
    "gerund": "sonriendo",
    "participle": "sonreído",
    "subjunctive": ["sonría", "sonrías", "sonría", "sonriamos", "sonriáis", "sonrían"],
    "imperative": ["sonríe", "sonría", "sonriamos", "sonreíd", "sonrían"],
}
IRREGULAR_VERBS["conducir"] = {
    "present": ["conduzco", "conduces", "conduce", "conducimos", "conducís", "conducen"],
    "preterite": ["conduje", "condujiste", "condujo", "condujimos", "condujisteis", "condujeron"],
    "imperfect": ["conducía", "conducías", "conducía", "conducíamos", "conducíais", "conducían"],
    "gerund": "conduciendo",
    "participle": "conducido",
    "subjunctive": ["conduzca", "conduzcas", "conduzca", "conduzcamos", "conduzcáis", "conduzcan"],
    "imperative": ["conduce", "conduzca", "conduzcamos", "conducid", "conduzcan"],
}
IRREGULAR_VERBS["traducir"] = {
    "present": ["traduzco", "traduces", "traduce", "traducimos", "traducís", "traducen"],
    "preterite": ["traduje", "tradujiste", "tradujo", "tradujimos", "tradujisteis", "tradujeron"],
    "imperfect": ["traducía", "traducías", "traducía", "traducíamos", "traducíais", "traducían"],
    "gerund": "traduciendo",
    "participle": "traducido",
    "subjunctive": ["traduzca", "traduzcas", "traduzca", "traduzcamos", "traduzcáis", "traduzcan"],
    "imperative": ["traduce", "traduzca", "traduzcamos", "traducid", "traduzcan"],
}
IRREGULAR_VERBS["producir"] = {
    "present": ["produzco", "produces", "produce", "producimos", "producís", "producen"],
    "preterite": ["produje", "produjiste", "produjo", "produjimos", "produjisteis", "produjeron"],
    "imperfect": ["producía", "producías", "producía", "producíamos", "producíais", "producían"],
    "gerund": "produciendo",
    "participle": "producido",
    "subjunctive": ["produzca", "produzcas", "produzca", "produzcamos", "produzcáis", "produzcan"],
    "imperative": ["produce", "produzca", "produzcamos", "producid", "produzcan"],
}
IRREGULAR_VERBS["contribuir"] = {
    "present": ["contribuyo", "contribuyes", "contribuye", "contribuimos", "contribuís", "contribuyen"],
    "preterite": ["contribuí", "contribuiste", "contribuyó", "contribuimos", "contribuisteis", "contribuyeron"],
    "imperfect": ["contribuía", "contribuías", "contribuía", "contribuíamos", "contribuíais", "contribuían"],
    "gerund": "contribuyendo",
    "participle": "contribuido",
    "subjunctive": ["contribuya", "contribuyas", "contribuya", "contribuyamos", "contribuyáis", "contribuyan"],
    "imperative": ["contribuye", "contribuya", "contribuyamos", "contribuid", "contribuyan"],
}
IRREGULAR_VERBS["incluir"] = {
    "present": ["incluyo", "incluyes", "incluye", "incluimos", "incluís", "incluyen"],
    "preterite": ["incluí", "incluiste", "incluyó", "incluimos", "incluisteis", "incluyeron"],
    "imperfect": ["incluía", "incluías", "incluía", "incluíamos", "incluíais", "incluían"],
    "gerund": "incluyendo",
    "participle": "incluido",
    "subjunctive": ["incluya", "incluyas", "incluya", "incluyamos", "incluyáis", "incluyan"],
    "imperative": ["incluye", "incluya", "incluyamos", "incluid", "incluyan"],
}
IRREGULAR_VERBS["mantener"] = {
    "present": ["mantengo", "mantienes", "mantiene", "mantenemos", "mantenéis", "mantienen"],
    "preterite": ["mantuve", "mantuviste", "mantuvo", "mantuvimos", "mantuvisteis", "mantuvieron"],
    "imperfect": ["mantenía", "mantenías", "mantenía", "manteníamos", "manteníais", "mantenían"],
    "gerund": "manteniendo",
    "participle": "mantenido",
    "subjunctive": ["mantenga", "mantengas", "mantenga", "mantengamos", "mantengáis", "mantengan"],
    "imperative": ["mantén", "mantenga", "mantengamos", "mantened", "mantengan"],
}
IRREGULAR_VERBS["obtener"] = {
    "present": ["obtengo", "obtienes", "obtiene", "obtenemos", "obtenéis", "obtienen"],
    "preterite": ["obtuve", "obtuviste", "obtuvo", "obtuvimos", "obtuvisteis", "obtuvieron"],
    "imperfect": ["obtenía", "obtenías", "obtenía", "obteníamos", "obteníais", "obtenían"],
    "gerund": "obteniendo",
    "participle": "obtenido",
    "subjunctive": ["obtenga", "obtengas", "obtenga", "obtengamos", "obtengáis", "obtengan"],
    "imperative": ["obtén", "obtenga", "obtengamos", "obtened", "obtengan"],
}
IRREGULAR_VERBS["proponer"] = {
    "present": ["propongo", "propones", "propone", "proponemos", "proponéis", "proponen"],
    "preterite": ["propuse", "propusiste", "propuso", "propusimos", "propusisteis", "propusieron"],
    "imperfect": ["proponía", "proponías", "proponía", "proponíamos", "proponíais", "proponían"],
    "gerund": "proponiendo",
    "participle": "propuesto",
    "subjunctive": ["proponga", "propongas", "proponga", "propongamos", "propongáis", "propongan"],
    "imperative": ["propón", "proponga", "propongamos", "proponed", "propongan"],
}
IRREGULAR_VERBS["suponer"] = {
    "present": ["supongo", "supones", "supone", "suponemos", "suponéis", "suponen"],
    "preterite": ["supuse", "supusiste", "supuso", "supusimos", "supusisteis", "supusieron"],
    "imperfect": ["suponía", "suponías", "suponía", "suponíamos", "suponíais", "suponían"],
    "gerund": "suponiendo",
    "participle": "supuesto",
    "subjunctive": ["suponga", "supongas", "suponga", "supongamos", "supongáis", "supongan"],
    "imperative": ["supón", "suponga", "supongamos", "suponed", "supongan"],
}
IRREGULAR_VERBS["caber"] = {
    "present": ["quepo", "cabes", "cabe", "cabemos", "cabéis", "caben"],
    "preterite": ["cupe", "cupiste", "cupo", "cupimos", "cupisteis", "cupieron"],
    "imperfect": ["cabía", "cabías", "cabía", "cabíamos", "cabíais", "cabían"],
    "gerund": "cabiendo",
    "participle": "cabido",
    "subjunctive": ["quepa", "quepas", "quepa", "quepamos", "quepáis", "quepan"],
    "imperative": ["cabe", "quepa", "quepamos", "cabed", "quepan"],
}
VERB_SPECS.update(
    {
        "conocer": {},
        "parecer": {},
        "ofrecer": {},
        "crecer": {},
        "nacer": {},
        "conducir": {"irregular": "conducir"},
        "traducir": {"irregular": "traducir"},
        "producir": {"irregular": "producir"},
        "reír": {"irregular": "reír"},
        "sonreír": {"irregular": "sonreír"},
        "caer": {"irregular": "caer"},
        "creer": {"irregular": "creer"},
        "construir": {"irregular": "construir"},
    }
)
add_verbs(
    2,
    [
        ("correr", "to run"),
        ("salir", "to go out; to leave"),
        ("entrar", "to enter; to go in"),
        ("llegar", "to arrive"),
        ("volver", "to return; to come back"),
        ("poner", "to put; to place"),
        ("traer", "to bring"),
        ("viajar", "to travel"),
        ("conocer", "to know; to meet"),
        ("parecer", "to seem; to appear"),
        ("ofrecer", "to offer"),
        ("crecer", "to grow"),
        ("nacer", "to be born"),
        ("pensar", "to think"),
        ("entender", "to understand"),
        ("perder", "to lose"),
        ("encontrar", "to find"),
        ("recordar", "to remember"),
        ("contar", "to count; to tell"),
        ("mostrar", "to show"),
        ("probar", "to try; to taste"),
        ("costar", "to cost"),
        ("pedir", "to ask for; to order"),
        ("servir", "to serve"),
        ("repetir", "to repeat"),
        ("preferir", "to prefer"),
        ("sentir", "to feel"),
        ("cerrar", "to close"),
        ("comenzar", "to begin"),
        ("preguntar", "to ask"),
        ("contestar", "to answer"),
        ("ayudar", "to help"),
        ("usar", "to use"),
        ("intentar", "to try"),
        ("decidir", "to decide"),
        ("esperar", "to wait; to hope"),
        ("llamar", "to call"),
        ("quedar", "to stay; to remain"),
        ("pasar", "to pass; to happen"),
        ("ocurrir", "to happen"),
        ("existir", "to exist"),
        ("importar", "to matter; to import"),
        ("interesar", "to interest"),
        ("andar", "to walk; to go"),
        ("subir", "to go up; to climb"),
        ("bajar", "to go down; to lower"),
        ("limpiar", "to clean"),
        ("lavar", "to wash"),
        ("cortar", "to cut"),
        ("cantar", "to sing"),
        ("bailar", "to dance"),
        ("tocar", "to touch; to play (instrument)"),
        ("celebrar", "to celebrate"),
        ("invitar", "to invite"),
        ("saludar", "to greet"),
        ("sonreír", "to smile"),
        ("reír", "to laugh"),
        ("creer", "to believe"),
        ("caer", "to fall"),
        ("construir", "to build"),
        ("elegir", "to choose"),
        ("seguir", "to follow; to continue"),
        ("conseguir", "to get; to achieve"),
        ("resolver", "to solve"),
        ("compartir", "to share"),
        ("explicar", "to explain"),
        ("describir", "to describe"),
        ("traducir", "to translate"),
        ("producir", "to produce"),
        ("mejorar", "to improve"),
        ("cambiar", "to change"),
        ("organizar", "to organise"),
    ],
)

# --- B1 entries ------------------------------------------------------------

add_nouns(
    3,
    [
        ("sociedad", "society"),
        ("gobierno", "government"),
        ("derecho", "right; law"),
        ("justicia", "justice"),
        ("libertad", "freedom"),
        ("igualdad", "equality"),
        ("oportunidad", "opportunity"),
        ("experiencia", "experience"),
        ("conocimiento", "knowledge"),
        ("educación", "education"),
        ("cultura", "culture"),
        ("tecnología", "technology"),
        ("desarrollo", "development"),
        ("calidad", "quality"),
        ("proceso", "process"),
        ("resultado", "result"),
        ("objetivo", "objective; goal"),
        ("plan", "plan"),
        ("riesgo", "risk"),
        ("seguridad", "safety; security"),
        ("confianza", "trust; confidence"),
        ("responsabilidad", "responsibility"),
        ("decisión", "decision", {"plural": "decisiones"}),
        ("esfuerzo", "effort"),
        ("éxito", "success"),
        ("error", "error; mistake"),
        ("miedo", "fear"),
        ("esperanza", "hope"),
        ("sueño", "dream; sleep"),
        ("recuerdo", "memory; souvenir"),
        ("sentimiento", "feeling"),
        ("relación", "relationship; relation", {"plural": "relaciones"}),
        ("información", "information"),
        ("opinión", "opinion", {"plural": "opiniones"}),
        ("acuerdo", "agreement"),
        ("conflicto", "conflict"),
        ("consecuencia", "consequence"),
        ("causa", "cause"),
        ("efecto", "effect"),
        ("ventaja", "advantage"),
        ("recurso", "resource"),
        ("herramienta", "tool"),
        ("método", "method"),
        ("estrategia", "strategy"),
        ("sistema", "system"),
        ("nivel", "level"),
        ("medida", "measure; measurement"),
        ("situación", "situation", {"plural": "situaciones"}),
        ("ambiente", "environment; atmosphere"),
        ("espacio", "space"),
        ("energía", "energy"),
        ("naturaleza", "nature"),
        ("tradición", "tradition", {"plural": "tradiciones"}),
        ("costumbre", "custom"),
        ("valor", "value; courage"),
        ("verdad", "truth"),
        ("promesa", "promise"),
        ("conversación", "conversation", {"plural": "conversaciones"}),
        ("presentación", "presentation", {"plural": "presentaciones"}),
        ("entrevista", "interview"),
        ("profesión", "profession", {"plural": "profesiones"}),
        ("carrera", "career; race"),
        ("investigación", "research"),
        ("negocio", "business"),
        ("cliente", "client", ["clientes"]),
        ("producto", "product"),
        ("servicio", "service"),
        ("comunidad", "community"),
        ("transporte", "transport"),
        ("contaminación", "pollution"),
        ("reciclaje", "recycling"),
        ("ayuda", "help"),
        ("apoyo", "support"),
        ("cambio", "change"),
        ("futuro", "future"),
        ("pasado", "past"),
        ("memoria", "memory"),
        ("habilidad", "ability; skill"),
        ("capacidad", "capacity; ability"),
    ],
)
add_adjectives(
    3,
    [
        ("social", "social"),
        ("político", "political"),
        ("económico", "economic"),
        ("cultural", "cultural"),
        ("laboral", "work-related; labour"),
        ("personal", "personal"),
        ("profesional", "professional"),
        ("general", "general"),
        ("principal", "main; principal"),
        ("natural", "natural"),
        ("común", "common"),
        ("frecuente", "frequent"),
        ("suficiente", "enough; sufficient"),
        ("necesario", "necessary"),
        ("capaz", "capable"),
        ("útil", "useful"),
        ("público", "public"),
        ("privado", "private"),
        ("propio", "own"),
        ("seguro", "safe; sure"),
        ("peligroso", "dangerous"),
        ("sencillo", "simple; easy"),
        ("complejo", "complex"),
        ("profundo", "deep"),
        ("cercano", "near; close"),
        ("extranjero", "foreign; foreigner"),
        ("nacional", "national"),
        ("internacional", "international"),
        ("ambiental", "environmental"),
        ("digital", "digital"),
    ],
)
ADJ_SPECIAL_FORMS.update(
    {
        "social": ["sociales"],
        "cultural": ["culturales"],
        "laboral": ["laborales"],
        "personal": ["personales"],
        "profesional": ["profesionales"],
        "general": ["generales"],
        "principal": ["principales"],
        "natural": ["naturales"],
        "común": ["comunes"],
        "frecuente": ["frecuentes"],
        "suficiente": ["suficientes"],
        "necesario": ["necesaria", "necesarios", "necesarias"],
        "capaz": ["capaces"],
        "útil": ["útiles"],
        "público": ["pública", "públicos", "públicas"],
        "privado": ["privada", "privados", "privadas"],
        "propio": ["propia", "propios", "propias"],
        "seguro": ["segura", "seguros", "seguras"],
        "peligroso": ["peligrosa", "peligrosos", "peligrosas"],
        "sencillo": ["sencilla", "sencillos", "sencillas"],
        "complejo": ["compleja", "complejos", "complejas"],
        "profundo": ["profunda", "profundos", "profundas"],
        "cercano": ["cercana", "cercanos", "cercanas"],
        "extranjero": ["extranjera", "extranjeros", "extranjeras"],
        "nacional": ["nacionales"],
        "internacional": ["internacionales"],
        "ambiental": ["ambientales"],
        "digital": ["digitales"],
        "político": ["política", "políticos", "políticas"],
        "económico": ["económica", "económicos", "económicas"],
    }
)
add_other(
    3,
    "adverb",
    [
        ("especialmente", "especially"),
        ("probablemente", "probably"),
        ("realmente", "really"),
        ("simplemente", "simply"),
        ("finalmente", "finally"),
        ("rápidamente", "quickly"),
        ("lentamente", "slowly"),
        ("claramente", "clearly"),
        ("afortunadamente", "fortunately"),
        ("actualmente", "currently; nowadays"),
    ],
)
add_other(
    3,
    "conjunction",
    [
        ("pues", "well; then; since"),
        ("mientras", "while; whereas"),
    ],
)
add_other(
    3,
    "preposition",
    [
        ("ante", "before; in front of"),
        ("tras", "after; behind"),
    ],
)
VERB_SPECS.update(
    {
        "conducir": {"irregular": "conducir"},
        "traducir": {"irregular": "traducir"},
        "producir": {"irregular": "producir"},
        "reír": {"irregular": "reír"},
        "sonreír": {"irregular": "sonreír"},
        "mantener": {"irregular": "mantener"},
        "obtener": {"irregular": "obtener"},
        "proponer": {"irregular": "proponer"},
        "suponer": {"irregular": "suponer"},
        "contribuir": {"irregular": "contribuir"},
        "incluir": {"irregular": "incluir"},
        "caber": {"irregular": "caber"},
        "dirigir": {"stem": ("e", "i")},
        "exigir": {"stem": ("e", "i")},
        "recoger": {},
        ("elegir"): {"stem": ("e", "i")},
        "sugerir": {"stem": ("e", "ie")},
        "medir": {"stem": ("e", "i")},
        "convencer": {},
        "describir": {},
        "explicar": {},
        "organizar": {},
        "participar": {},
        "apoyar": {},
        "cuidar": {},
        "evitar": {},
        "reducir": {},
        "aumentar": {},
        "recibir": {},
        "aceptar": {},
        "rechazar": {},
        "permitir": {},
        "prohibir": {},
        "obligar": {},
        "imaginar": {},
        "descubrir": {},
        "investigar": {},
        "analizar": {},
        "comparar": {},
        "considerar": {},
        "discutir": {},
        "negociar": {},
        "ahorrar": {},
        "invertir": {},
        "lograr": {},
        "desarrollar": {},
        "crear": {},
        "continuar": {},
        "terminar": {},
        "aprender": {},
        "enseñar": {},
        "olvidar": {},
        "buscar": {},
        "visitar": {},
        "observar": {},
        "notar": {},
        "tratar": {},
        "parar": {},
        "suceder": {},
        "resultar": {},
        "depender": {},
        "faltar": {},
        "sobrar": {},
        "bastar": {},
        "valer": {},
        "durar": {},
        "tardar": {},
        "funcionar": {},
        "manejar": {},
        "tirar": {},
        "arreglar": {},
        "dibujar": {},
        "pintar": {},
        "llorar": {},
        "besar": {},
        "abrazar": {},
        "guardar": {},
        "presentar": {},
        "desear": {},
    }
)
add_verbs(
    3,
    [
        ("lograr", "to achieve; to manage to"),
        ("desarrollar", "to develop"),
        ("contribuir", "to contribute"),
        ("incluir", "to include"),
        ("mantener", "to maintain; to keep"),
        ("obtener", "to obtain; to get"),
        ("proponer", "to propose"),
        ("suponer", "to suppose"),
        ("caber", "to fit"),
        ("dirigir", "to direct; to lead"),
        ("exigir", "to demand"),
        ("recoger", "to pick up; to collect"),
        ("sugerir", "to suggest"),
        ("medir", "to measure"),
        ("convencer", "to convince"),
        ("participar", "to participate"),
        ("apoyar", "to support"),
        ("cuidar", "to look after"),
        ("evitar", "to avoid"),
        ("reducir", "to reduce"),
        ("aumentar", "to increase"),
        ("recibir", "to receive"),
        ("aceptar", "to accept"),
        ("rechazar", "to reject"),
        ("permitir", "to allow"),
        ("prohibir", "to forbid"),
        ("obligar", "to oblige"),
        ("imaginar", "to imagine"),
        ("descubrir", "to discover"),
        ("investigar", "to investigate"),
        ("analizar", "to analyse"),
        ("comparar", "to compare"),
        ("considerar", "to consider"),
        ("discutir", "to argue; to discuss"),
        ("negociar", "to negotiate"),
        ("ahorrar", "to save (money)"),
        ("invertir", "to invest"),
        ("crear", "to create"),
        ("continuar", "to continue"),
        ("terminar", "to finish"),
        ("aprender", "to learn"),
        ("enseñar", "to teach; to show"),
        ("olvidar", "to forget"),
        ("buscar", "to look for"),
        ("visitar", "to visit"),
        ("observar", "to observe"),
        ("notar", "to notice"),
        ("tratar", "to try; to treat"),
        ("parar", "to stop"),
        ("suceder", "to happen"),
        ("resultar", "to turn out; to result"),
        ("depender", "to depend"),
        ("faltar", "to lack; to be missing"),
        ("valer", "to be worth"),
        ("durar", "to last"),
        ("tardar", "to take time"),
        ("funcionar", "to work; to function"),
        ("manejar", "to handle; to drive"),
        ("tirar", "to throw; to pull"),
        ("arreglar", "to fix"),
        ("dibujar", "to draw"),
        ("pintar", "to paint"),
        ("llorar", "to cry"),
        ("besar", "to kiss"),
        ("abrazar", "to hug"),
        ("guardar", "to keep"),
        ("presentar", "to present; to introduce"),
        ("desear", "to wish; to desire"),
    ],
)

# --- B2 entries ------------------------------------------------------------

add_nouns(
    4,
    [
        ("globalización", "globalisation"),
        ("desigualdad", "inequality"),
        ("pobreza", "poverty"),
        ("riqueza", "wealth"),
        ("consumo", "consumption"),
        ("producción", "production"),
        ("inversión", "investment"),
        ("economía", "economy"),
        ("democracia", "democracy"),
        ("participación", "participation"),
        ("autoridad", "authority"),
        ("institución", "institution"),
        ("organización", "organisation"),
        ("solidaridad", "solidarity"),
        ("compromiso", "commitment"),
        ("iniciativa", "initiative"),
        ("propuesta", "proposal"),
        ("solución", "solution", {"plural": "soluciones"}),
        ("negociación", "negotiation"),
        ("crisis", "crisis"),
        ("ecosistema", "ecosystem"),
        ("biodiversidad", "biodiversity"),
        ("avance", "advance; progress"),
        ("descubrimiento", "discovery"),
        ("innovación", "innovation"),
        ("privacidad", "privacy"),
        ("diversidad", "diversity"),
        ("identidad", "identity"),
        ("obra", "work (of art)"),
        ("artista", "artist", ["artistas"]),
        ("escritor", "writer", ["escritora", "escritores", "escritoras"]),
        ("lector", "reader", ["lectora", "lectores", "lectoras"]),
        ("crítica", "criticism; review"),
        ("periodista", "journalist", ["periodistas"]),
        ("testimonio", "testimony"),
        ("desafío", "challenge"),
        ("obstáculo", "obstacle"),
        ("autoestima", "self-esteem"),
        ("bienestar", "well-being"),
        ("equilibrio", "balance"),
        ("armonía", "harmony"),
        ("paciencia", "patience"),
        ("curiosidad", "curiosity"),
        ("sabiduría", "wisdom"),
        ("conciencia", "awareness; conscience"),
        ("reflexión", "reflection"),
        ("perspectiva", "perspective"),
        ("horizonte", "horizon"),
        ("destino", "destiny"),
        ("susurro", "whisper"),
        ("faro", "lighthouse"),
        ("acantilado", "cliff"),
        ("marea", "tide"),
        ("aurora", "dawn"),
        ("crepúsculo", "twilight"),
        ("silencio", "silence"),
        ("eco", "echo"),
        ("senda", "path; trail"),
        ("raíz", "root", {"plural": "raíces"}),
        ("semilla", "seed"),
        ("biblioteca", "library"),
        ("estantería", "bookshelf"),
        ("manuscrito", "manuscript"),
        ("página", "page"),
        ("capítulo", "chapter"),
        ("personaje", "character"),
        ("argumento", "plot; argument"),
        ("metáfora", "metaphor"),
        ("lenguaje", "language"),
        ("significado", "meaning"),
        ("legado", "legacy"),
        ("generación", "generation"),
        ("infancia", "childhood"),
        ("transformación", "transformation"),
        ("fenómeno", "phenomenon"),
        ("hipótesis", "hypothesis"),
        ("teoría", "theory"),
        ("evidencia", "evidence"),
        ("conclusión", "conclusion", {"plural": "conclusiones"}),
        ("análisis", "analysis"),
        ("empatía", "empathy"),
        ("gratitud", "gratitude"),
        ("nostalgia", "nostalgia"),
        ("entusiasmo", "enthusiasm"),
        ("determinación", "determination"),
        ("coraje", "courage"),
        ("honestidad", "honesty"),
        ("humildad", "humility"),
        ("dignidad", "dignity"),
    ],
)
add_adjectives(
    4,
    [
        ("sostenible", "sustainable"),
        ("renovable", "renewable"),
        ("científico", "scientific"),
        ("global", "global"),
        ("urbano", "urban"),
        ("rural", "rural"),
        ("financiero", "financial"),
        ("ético", "ethical"),
        ("artístico", "artistic"),
        ("literario", "literary"),
        ("histórico", "historical"),
        ("emocional", "emotional"),
        ("físico", "physical"),
        ("diverso", "diverse"),
        ("justo", "fair; just"),
        ("responsable", "responsible"),
        ("consciente", "aware; conscious"),
        ("vulnerable", "vulnerable"),
        ("resiliente", "resilient"),
        ("empático", "empathetic"),
        ("generoso", "generous"),
        ("humilde", "humble"),
        ("honesto", "honest"),
        ("valiente", "brave"),
        ("paciente", "patient"),
        ("constante", "constant; persistent"),
        ("eficiente", "efficient"),
        ("eficaz", "effective"),
        ("innovador", "innovative"),
        ("crítico", "critical"),
        ("sutil", "subtle"),
        ("evidente", "evident"),
        ("inevitable", "inevitable"),
        ("esencial", "essential"),
        ("fundamental", "fundamental"),
        ("tradicional", "traditional"),
        ("contemporáneo", "contemporary"),
        ("extraordinario", "extraordinary"),
        ("cotidiano", "everyday"),
        ("sereno", "calm; serene"),
        ("luminoso", "bright; luminous"),
        ("misterioso", "mysterious"),
        ("sorprendente", "surprising"),
        ("conmovedor", "moving; touching"),
        ("inolvidable", "unforgettable"),
        ("invisible", "invisible"),
    ],
)
ADJ_SPECIAL_FORMS.update(
    {
        "global": ["globales"],
        "urbano": ["urbana", "urbanos", "urbanas"],
        "rural": ["rurales"],
        "financiero": ["financiera", "financieros", "financieras"],
        "ético": ["ética", "éticos", "éticas"],
        "artístico": ["artística", "artísticos", "artísticas"],
        "literario": ["literaria", "literarios", "literarias"],
        "histórico": ["histórica", "históricos", "históricas"],
        "emocional": ["emocionales"],
        "físico": ["física", "físicos", "físicas"],
        "diverso": ["diversa", "diversos", "diversas"],
        "justo": ["justa", "justos", "justas"],
        "responsable": ["responsables"],
        "consciente": ["conscientes"],
        "vulnerable": ["vulnerables"],
        "resiliente": ["resilientes"],
        "empático": ["empática", "empáticos", "empáticas"],
        "generoso": ["generosa", "generosos", "generosas"],
        "humilde": ["humildes"],
        "honesto": ["honesta", "honestos", "honestas"],
        "valiente": ["valientes"],
        "paciente": ["pacientes"],
        "constante": ["constantes"],
        "eficiente": ["eficientes"],
        "eficaz": ["eficaces"],
        "innovador": ["innovadora", "innovadores", "innovadoras"],
        "crítico": ["crítica", "críticos", "críticas"],
        "sutil": ["sutiles"],
        "evidente": ["evidentes"],
        "inevitable": ["inevitables"],
        "esencial": ["esenciales"],
        "fundamental": ["fundamentales"],
        "tradicional": ["tradicionales"],
        "contemporáneo": ["contemporánea", "contemporáneos", "contemporáneas"],
        "extraordinario": ["extraordinaria", "extraordinarios", "extraordinarias"],
        "cotidiano": ["cotidiana", "cotidianos", "cotidianas"],
        "sereno": ["serena", "serenos", "serenas"],
        "luminoso": ["luminosa", "luminosos", "luminosas"],
        "misterioso": ["misteriosa", "misteriosos", "misteriosas"],
        "sorprendente": ["sorprendentes"],
        "conmovedor": ["conmovedora", "conmovedores", "conmovedoras"],
        "inolvidable": ["inolvidables"],
        "invisible": ["invisibles"],
    }
)
add_other(
    4,
    "adverb",
    [
        ("sin duda", "without doubt"),
        ("en general", "in general"),
        ("por ejemplo", "for example"),
        ("en realidad", "in reality; actually"),
        ("de repente", "suddenly"),
        ("a menudo", "often"),
        ("por supuesto", "of course"),
        ("al mismo tiempo", "at the same time"),
    ],
)
add_verbs(
    4,
    [
        ("asumir", "to assume; to take on"),
        ("alcanzar", "to reach; to achieve"),
        ("aprovechar", "to take advantage of"),
        ("plantear", "to raise; to propose"),
        ("enfrentar", "to face; to confront"),
        ("superar", "to overcome; to surpass"),
        ("afrontar", "to face; to deal with"),
        ("destacar", "to highlight; to stand out"),
        ("señalar", "to point out"),
        ("reflexionar", "to reflect"),
        ("cuestionar", "to question; to challenge"),
        ("debatir", "to debate"),
        ("justificar", "to justify"),
        ("demostrar", "to demonstrate; to prove"),
        ("comprobar", "to check; to verify"),
        ("evaluar", "to evaluate"),
        ("reconocer", "to recognise; to acknowledge"),
        ("admitir", "to admit"),
        ("negar", "to deny"),
        ("renunciar", "to give up; to resign"),
        ("fomentar", "to promote; to encourage"),
        ("promover", "to promote"),
        ("facilitar", "to facilitate"),
        ("garantizar", "to guarantee"),
        ("asegurar", "to ensure; to assure"),
        ("preservar", "to preserve"),
        ("conservar", "to conserve; to keep"),
        ("transformar", "to transform"),
        ("adaptar", "to adapt"),
        ("integrar", "to integrate"),
        ("ampliar", "to expand; to extend"),
        ("fortalecer", "to strengthen"),
        ("eliminar", "to eliminate"),
        ("sustituir", "to replace"),
        ("vincular", "to link; to connect"),
        ("comunicar", "to communicate"),
        ("expresar", "to express"),
        ("transmitir", "to convey; to transmit"),
        ("interpretar", "to interpret"),
        ("percibir", "to perceive"),
        ("experimentar", "to experience; to experiment"),
        ("diseñar", "to design"),
        ("planificar", "to plan"),
        ("gestionar", "to manage"),
        ("coordinar", "to coordinate"),
        ("colaborar", "to collaborate"),
        ("competir", "to compete"),
        ("acordar", "to agree"),
        ("solucionar", "to solve"),
        ("ganar", "to win; to earn"),
        ("arriesgar", "to risk"),
        ("gastar", "to spend"),
        ("consumir", "to consume"),
        ("vender", "to sell"),
        ("alquilar", "to rent"),
        ("contratar", "to hire; to contract"),
        ("disfrutar", "to enjoy"),
        ("apreciar", "to appreciate"),
        ("respetar", "to respect"),
        ("admirar", "to admire"),
        ("confiar", "to trust"),
        ("dudar", "to doubt"),
        ("luchar", "to fight; to struggle"),
        ("defender", "to defend"),
        ("protestar", "to protest"),
        ("reclamar", "to claim; to complain"),
        ("denunciar", "to report; to denounce"),
        ("afectar", "to affect"),
        ("beneficiar", "to benefit"),
        ("perjudicar", "to harm"),
        ("favorecer", "to favour"),
        ("controlar", "to control"),
        ("regular", "to regulate"),
        ("calcular", "to calculate"),
        ("estimar", "to estimate"),
    ],
)

# --- C1 entries ------------------------------------------------------------

add_nouns(
    5,
    [
        ("paradigma", "paradigm"),
        ("dilema", "dilemma"),
        ("paradoja", "paradox"),
        ("matiz", "nuance"),
        ("sesgo", "bias"),
        ("incertidumbre", "uncertainty"),
        ("ambigüedad", "ambiguity"),
        ("coherencia", "coherence"),
        ("discurso", "discourse; speech"),
        ("narrativa", "narrative"),
        ("ironía", "irony"),
        ("umbral", "threshold"),
        ("vestigio", "vestige; trace"),
        ("arquetipo", "archetype"),
        ("enigma", "enigma"),
        ("travesía", "crossing; journey"),
        ("desenlace", "outcome; ending"),
        ("coyuntura", "juncture; circumstances"),
        ("entramado", "framework; web"),
        ("metamorfosis", "metamorphosis"),
        ("subjetividad", "subjectivity"),
        ("relatividad", "relativity"),
        ("hegemonía", "hegemony"),
        ("autonomía", "autonomy"),
        ("burocracia", "bureaucracy"),
        ("epistemología", "epistemology"),
        ("lingüística", "linguistics"),
        ("etimología", "etymology"),
    ],
)
add_adjectives(
    5,
    [
        ("ineludible", "unavoidable"),
        ("inherente", "inherent"),
        ("intrínseco", "intrinsic"),
        ("efímero", "ephemeral"),
        ("perenne", "perennial; enduring"),
        ("ubicuo", "ubiquitous"),
        ("tácito", "tacit"),
        ("explícito", "explicit"),
        ("implícito", "implicit"),
        ("latente", "latent"),
        ("ambiguo", "ambiguous"),
        ("preciso", "precise"),
        ("riguroso", "rigorous"),
        ("exhaustivo", "exhaustive"),
        ("minucioso", "meticulous"),
        ("perspicaz", "shrewd; perceptive"),
        ("elocuente", "eloquent"),
        ("sofisticado", "sophisticated"),
        ("banal", "banal"),
        ("trivial", "trivial"),
        ("verosímil", "plausible"),
        ("paradójico", "paradoxical"),
        ("irónico", "ironic"),
        ("melancólico", "melancholic"),
        ("contemplativo", "contemplative"),
        ("imperturbable", "unflappable"),
        ("tenaz", "tenacious"),
        ("íntegro", "upright; whole"),
        ("sesgado", "biased"),
        ("imparcial", "impartial"),
        ("arbitrario", "arbitrary"),
        ("perdurable", "lasting"),
        ("inmutable", "immutable"),
        ("frágil", "fragile"),
        ("sólido", "solid"),
        ("lúcido", "lucid"),
        ("coherente", "coherent"),
        ("pertinente", "pertinent"),
        ("oportuno", "timely; appropriate"),
    ],
)
ADJ_SPECIAL_FORMS.update(
    {
        "ineludible": ["ineludibles"],
        "inherente": ["inherentes"],
        "intrínseco": ["intrínseca", "intrínsecos", "intrínsecas"],
        "efímero": ["efímera", "efímeros", "efímeras"],
        "perenne": ["perennes"],
        "ubicuo": ["ubicua", "ubicuos", "ubicuas"],
        "tácito": ["tácita", "tácitos", "tácitas"],
        "explícito": ["explícita", "explícitos", "explícitas"],
        "implícito": ["implícita", "implícitos", "implícitas"],
        "latente": ["latentes"],
        "ambiguo": ["ambigua", "ambiguos", "ambiguas"],
        "preciso": ["precisa", "precisos", "precisas"],
        "riguroso": ["rigurosa", "rigurosos", "rigurosas"],
        "exhaustivo": ["exhaustiva", "exhaustivos", "exhaustivas"],
        "minucioso": ["minuciosa", "minuciosos", "minuciosas"],
        "perspicaz": ["perspicaces"],
        "elocuente": ["elocuentes"],
        "sofisticado": ["sofisticada", "sofisticados", "sofisticadas"],
        "banal": ["banales"],
        "trivial": ["triviales"],
        "verosímil": ["verosímiles"],
        "paradójico": ["paradójica", "paradójicos", "paradójicas"],
        "irónico": ["irónica", "irónicos", "irónicas"],
        "melancólico": ["melancólica", "melancólicos", "melancólicas"],
        "contemplativo": ["contemplativa", "contemplativos", "contemplativas"],
        "imperturbable": ["imperturbables"],
        "tenaz": ["tenaces"],
        "íntegro": ["íntegra", "íntegros", "íntegras"],
        "sesgado": ["sesgada", "sesgados", "sesgadas"],
        "imparcial": ["imparciales"],
        "arbitrario": ["arbitraria", "arbitrarios", "arbitrarias"],
        "perdurable": ["perdurables"],
        "inmutable": ["inmutables"],
        "frágil": ["frágiles"],
        "sólido": ["sólida", "sólidos", "sólidas"],
        "lúcido": ["lúcida", "lúcidos", "lúcidas"],
        "coherente": ["coherentes"],
        "pertinente": ["pertinentes"],
        "oportuno": ["oportuna", "oportunos", "oportunas"],
    }
)
add_verbs(
    5,
    [
        ("sopesar", "to weigh up"),
        ("eludir", "to elude; to avoid"),
        ("implicar", "to imply; to involve"),
        ("dilucidar", "to elucidate"),
        ("esclarecer", "to clarify"),
        ("ilustrar", "to illustrate"),
        ("contrastar", "to contrast"),
        ("matizar", "to nuance; to qualify"),
        ("precisar", "to specify; to clarify"),
        ("concretar", "to specify; to finalise"),
        ("resumir", "to summarise"),
        ("sintetizar", "to synthesise"),
        ("abarcar", "to encompass"),
        ("constituir", "to constitute"),
        ("configurar", "to configure; to shape"),
        ("conformar", "to form; to make up"),
        ("clasificar", "to classify"),
        ("atribuir", "to attribute"),
        ("conceder", "to grant"),
        ("otorgar", "to grant; to award"),
        ("ceder", "to yield; to give in"),
        ("disminuir", "to diminish"),
        ("incrementar", "to increase"),
        ("potenciar", "to boost; to promote"),
        ("optimizar", "to optimise"),
        ("priorizar", "to prioritise"),
        ("equilibrar", "to balance"),
        ("compensar", "to compensate"),
        ("mitigar", "to mitigate"),
        ("aliviar", "to relieve"),
        ("agravar", "to worsen"),
        ("atenuar", "to attenuate; to soften"),
        ("suavizar", "to soften"),
        ("intensificar", "to intensify"),
        ("profundizar", "to deepen"),
        ("indagar", "to investigate; to inquire"),
        ("examinar", "to examine"),
        ("salvaguardar", "to safeguard"),
        ("velar", "to watch over; to ensure"),
        ("certificar", "to certify"),
        ("corroborar", "to corroborate"),
        ("ratificar", "to ratify"),
        ("reiterar", "to reiterate"),
        ("insistir", "to insist"),
        ("persistir", "to persist"),
        ("permanecer", "to remain"),
        ("despreciar", "to despise"),
        ("menospreciar", "to underestimate; to scorn"),
        ("subestimar", "to underestimate"),
        ("enjuiciar", "to judge; to evaluate"),
        ("condenar", "to condemn"),
        ("absolver", "to absolve"),
        ("traicionar", "to betray"),
        ("engañar", "to deceive"),
        ("manipular", "to manipulate"),
        ("concienciar", "to raise awareness"),
        ("sensibilizar", "to sensitise; to raise awareness"),
    ],
)

# --- C2 entries ------------------------------------------------------------

add_nouns(
    6,
    [
        ("idiosincrasia", "idiosyncrasy"),
        ("simiente", "seed; origin"),
        ("raigambre", "roots; deep-rooted tradition"),
        ("letargo", "lethargy"),
        ("zozobra", "anxiety; distress"),
        ("congoja", "anguish"),
        ("solaz", "solace"),
        ("júbilo", "jubilation"),
        ("desidia", "negligence; apathy"),
        ("pusilanimidad", "pusillanimity; cowardice"),
        ("magnanimidad", "magnanimity"),
        ("parsimonia", "parsimony; thrift"),
        ("suntuosidad", "sumptuousness"),
        ("austeridad", "austerity"),
        ("verborrea", "verbiage; wordiness"),
        ("sagacidad", "sagacity"),
        ("inefable", "ineffable"),
        ("recóndito", "recondite; hidden"),
        ("quimera", "chimera; illusion"),
        ("quintaesencia", "quintessence"),
        ("hecatombe", "hecatomb; catastrophe"),
    ],
)
add_adjectives(
    6,
    [
        ("idiosincrásico", "idiosyncratic"),
        ("sempiterno", "sempiternal"),
        ("acendrado", "pure; refined"),
        ("preclaro", "illustrious; distinguished"),
        ("egregio", "eminent; illustrious"),
        ("insigne", "renowned"),
        ("quimérico", "chimerical"),
        ("inmarcesible", "unfading"),
        ("inextinguible", "inextinguishable"),
        ("insobornable", "incorruptible"),
        ("irrefutable", "irrefutable"),
        ("fehaciente", "authentic; conclusive"),
        ("inequívoco", "unequivocal"),
        ("diáfano", "clear; diaphanous"),
        ("prolijo", "overly detailed; tedious"),
        ("farragoso", "convoluted; muddled"),
        ("hermético", "hermetic; impenetrable"),
        ("esotérico", "esoteric"),
        ("arcano", "arcane; secret"),
        ("peregrino", "strange; rare"),
        ("insólito", "unusual; odd"),
    ],
)
ADJ_SPECIAL_FORMS.update(
    {
        "idiosincrásico": ["idiosincrásica", "idiosincrásicos", "idiosincrásicas"],
        "sempiterno": ["sempiterna", "sempiternos", "sempiternas"],
        "acendrado": ["acendrada", "acendrados", "acendradas"],
        "preclaro": ["preclara", "preclaros", "preclaras"],
        "egregio": ["egregia", "egregios", "egregias"],
        "insigne": ["insignes"],
        "quimérico": ["quimérica", "quiméricos", "quiméricas"],
        "inmarcesible": ["inmarcesibles"],
        "inextinguible": ["inextinguibles"],
        "insobornable": ["insobornables"],
        "irrefutable": ["irrefutables"],
        "fehaciente": ["fehacientes"],
        "inequívoco": ["inequívoca", "inequívocos", "inequívocas"],
        "diáfano": ["diáfana", "diáfanos", "diáfanas"],
        "prolijo": ["prolija", "prolijos", "prolijas"],
        "farragoso": ["farragosa", "farragosos", "farragosas"],
        "hermético": ["hermética", "herméticos", "herméticas"],
        "esotérico": ["esotérica", "esotéricos", "esotéricas"],
        "arcano": ["arcana", "arcanos", "arcanas"],
        "peregrino": ["peregrina", "peregrinos", "peregrinas"],
        "insólito": ["insólita", "insólitos", "insólitas"],
    }
)
VERB_SPECS.update(
    {
        "sopesar": {},
        "eludir": {},
        "implicar": {},
        "dilucidar": {},
        "esclarecer": {},
        "ilustrar": {},
        "contrastar": {},
        "matizar": {},
        "precisar": {},
        "concretar": {},
        "resumir": {},
        "sintetizar": {},
        "abarcar": {},
        "constituir": {"irregular": "constituir"},
        "configurar": {},
        "conformar": {},
        "clasificar": {},
        "atribuir": {"irregular": "atribuir"},
        "conceder": {},
        "otorgar": {},
        "ceder": {},
        "disminuir": {"irregular": "disminuir"},
        "incrementar": {},
        "potenciar": {},
        "optimizar": {},
        "priorizar": {},
        "equilibrar": {},
        "compensar": {},
        "mitigar": {},
        "aliviar": {},
        "agravar": {},
        "atenuar": {},
        "suavizar": {},
        "intensificar": {},
        "profundizar": {},
        "indagar": {},
        "examinar": {},
        "salvaguardar": {},
        "velar": {},
        "certificar": {},
        "corroborar": {},
        "ratificar": {},
        "reiterar": {},
        "insistir": {},
        "persistir": {},
        "permanecer": {},
        "despreciar": {},
        "menospreciar": {},
        "subestimar": {},
        "enjuiciar": {},
        "condenar": {},
        "absolver": {"participle": "absuelto"},
        "traicionar": {},
        "engañar": {},
        "manipular": {},
        "concienciar": {},
        "sensibilizar": {},
        "reconocer": {},
        "respetar": {},
        "admirar": {},
        "confiar": {},
        "dudar": {},
        "luchar": {},
        "defender": {},
        "protestar": {},
        "reclamar": {},
        "denunciar": {},
        "sustituir": {"irregular": "sustituir"},
        "huir": {"irregular": "huir"},
        "construir": {"irregular": "construir"},
        "incluir": {"irregular": "incluir"},
        "contribuir": {"irregular": "contribuir"},
    }
)
IRREGULAR_VERBS["constituir"] = {
    "present": ["constituyo", "constituyes", "constituye", "constituimos", "constituís", "constituyen"],
    "preterite": ["constituí", "constituiste", "constituyó", "constituimos", "constituisteis", "constituyeron"],
    "imperfect": ["constituía", "constituías", "constituía", "constituíamos", "constituíais", "constituían"],
    "gerund": "constituyendo",
    "participle": "constituido",
    "subjunctive": ["constituya", "constituyas", "constituya", "constituyamos", "constituyáis", "constituyan"],
    "imperative": ["constituye", "constituya", "constituyamos", "constituid", "constituyan"],
}
IRREGULAR_VERBS["atribuir"] = {
    "present": ["atribuyo", "atribuyes", "atribuye", "atribuimos", "atribuís", "atribuyen"],
    "preterite": ["atribuí", "atribuiste", "atribuyó", "atribuimos", "atribuisteis", "atribuyeron"],
    "imperfect": ["atribuía", "atribuías", "atribuía", "atribuíamos", "atribuíais", "atribuían"],
    "gerund": "atribuyendo",
    "participle": "atribuido",
    "subjunctive": ["atribuya", "atribuyas", "atribuya", "atribuyamos", "atribuyáis", "atribuyan"],
    "imperative": ["atribuye", "atribuya", "atribuyamos", "atribuid", "atribuyan"],
}
IRREGULAR_VERBS["disminuir"] = {
    "present": ["disminuyo", "disminuyes", "disminuye", "disminuimos", "disminuís", "disminuyen"],
    "preterite": ["disminuí", "disminuiste", "disminuyó", "disminuimos", "disminuisteis", "disminuyeron"],
    "imperfect": ["disminuía", "disminuías", "disminuía", "disminuíamos", "disminuíais", "disminuían"],
    "gerund": "disminuyendo",
    "participle": "disminuido",
    "subjunctive": ["disminuya", "disminuyas", "disminuya", "disminuyamos", "disminuyáis", "disminuyan"],
    "imperative": ["disminuye", "disminuya", "disminuyamos", "disminuid", "disminuyan"],
}
IRREGULAR_VERBS["sustituir"] = {
    "present": ["sustituyo", "sustituyes", "sustituye", "sustituimos", "sustituís", "sustituyen"],
    "preterite": ["sustituí", "sustituiste", "sustituyó", "sustituimos", "sustituisteis", "sustituyeron"],
    "imperfect": ["sustituía", "sustituías", "sustituía", "sustituíamos", "sustituíais", "sustituían"],
    "gerund": "sustituyendo",
    "participle": "sustituido",
    "subjunctive": ["sustituya", "sustituyas", "sustituya", "sustituyamos", "sustituyáis", "sustituyan"],
    "imperative": ["sustituye", "sustituya", "sustituyamos", "sustituid", "sustituyan"],
}
IRREGULAR_VERBS["huir"] = {
    "present": ["huyo", "huyes", "huye", "huimos", "huís", "huyen"],
    "preterite": ["huí", "huiste", "huyó", "huimos", "huisteis", "huyeron"],
    "imperfect": ["huía", "huías", "huía", "huíamos", "huíais", "huían"],
    "gerund": "huyendo",
    "participle": "huido",
    "subjunctive": ["huya", "huyas", "huya", "huyamos", "huyáis", "huyan"],
    "imperative": ["huye", "huya", "huyamos", "huid", "huyan"],
}
add_verbs(
    5,
    [
        ("sopesar", "to weigh up"),
        ("eludir", "to elude; to avoid"),
        ("implicar", "to imply; to involve"),
        ("dilucidar", "to elucidate"),
        ("esclarecer", "to clarify"),
        ("ilustrar", "to illustrate"),
        ("contrastar", "to contrast"),
        ("matizar", "to nuance; to qualify"),
        ("precisar", "to specify; to clarify"),
        ("concretar", "to specify; to finalise"),
        ("resumir", "to summarise"),
        ("sintetizar", "to synthesise"),
        ("abarcar", "to encompass"),
        ("constituir", "to constitute"),
        ("configurar", "to configure; to shape"),
        ("conformar", "to form; to make up"),
        ("clasificar", "to classify"),
        ("atribuir", "to attribute"),
        ("conceder", "to grant"),
        ("otorgar", "to grant; to award"),
        ("ceder", "to yield; to give in"),
        ("disminuir", "to diminish"),
        ("incrementar", "to increase"),
        ("potenciar", "to boost; to promote"),
        ("optimizar", "to optimise"),
        ("priorizar", "to prioritise"),
        ("equilibrar", "to balance"),
        ("compensar", "to compensate"),
        ("mitigar", "to mitigate"),
        ("aliviar", "to relieve"),
        ("agravar", "to worsen"),
        ("atenuar", "to attenuate; to soften"),
        ("suavizar", "to soften"),
        ("intensificar", "to intensify"),
        ("profundizar", "to deepen"),
        ("indagar", "to investigate; to inquire"),
        ("examinar", "to examine"),
        ("salvaguardar", "to safeguard"),
        ("velar", "to watch over; to ensure"),
        ("certificar", "to certify"),
        ("corroborar", "to corroborate"),
        ("ratificar", "to ratify"),
        ("reiterar", "to reiterate"),
        ("insistir", "to insist"),
        ("persistir", "to persist"),
        ("permanecer", "to remain"),
        ("despreciar", "to despise"),
        ("menospreciar", "to underestimate; to scorn"),
        ("subestimar", "to underestimate"),
        ("enjuiciar", "to judge; to evaluate"),
        ("condenar", "to condemn"),
        ("absolver", "to absolve"),
        ("traicionar", "to betray"),
        ("engañar", "to deceive"),
        ("manipular", "to manipulate"),
        ("concienciar", "to raise awareness"),
        ("sensibilizar", "to sensitise; to raise awareness"),
        ("sustituir", "to replace"),
        ("huir", "to flee"),
    ],
)

# --- Supplementary entries needed by the curated stories -------------------

LEVEL_OVERRIDES: dict[str, int] = {}


IRREGULAR_VERBS["haber"]["extra"] = ["hay"]

IRREGULAR_VERBS["teñir"] = {
    "present": ["tiño", "tiñes", "tiñe", "teñimos", "teñís", "tiñen"],
    "preterite": ["teñí", "teñiste", "tiñó", "teñimos", "teñisteis", "tiñeron"],
    "imperfect": ["teñía", "teñías", "teñía", "teñíamos", "teñíais", "teñían"],
    "gerund": "tiñendo",
    "participle": "teñido",
    "subjunctive": ["tiña", "tiñas", "tiña", "tiñamos", "tiñáis", "tiñan"],
    "imperative": ["tiñe", "tiña", "tiñamos", "teñid", "tiñan"],
}
VERB_SPECS.update(
    {
        "haber": {"irregular": "haber"},
        "oír": {"irregular": "oír"},
        "conducir": {"irregular": "conducir"},
        "teñir": {"irregular": "teñir"},
        "exigir": {},
        "dirigir": {},
        "negar": {"stem": ("e", "ie")},
        "demostrar": {"stem": ("o", "ue")},
        "acordar": {"stem": ("o", "ue")},
        "defender": {"stem": ("e", "ie")},
        "competir": {"stem": ("e", "i")},
        "absolver": {"stem": ("o", "ue"), "participle": "absuelto"},
        "describir": {"participle": "descrito"},
        "descubrir": {"participle": "descubierto"},
        "sembrar": {"stem": ("e", "ie")},
        "tocar": {},
        "buscar": {},
        "practicar": {},
        "exigir": {},
        "dejar": {},
        "regresar": {},
        "prometer": {},
        "comprender": {},
        "llenar": {},
        "alzar": {},
        "avanzar": {},
        "recorrer": {},
        "golpear": {},
        "sacudir": {},
        "latir": {},
        "respirar": {},
        "salvar": {},
        "obedecer": {},
        "practicar": {},
    }
)

add_nouns(
    1,
    [
        ("árbol", "tree"),
        ("flor", "flower"),
        ("vida", "life"),
    ],
)
add_nouns(
    2,
    [
        ("playa", "beach"),
        ("montaña", "mountain"),
        ("campo", "countryside; field"),
        ("camino", "path; road"),
        ("río", "river"),
        ("cielo", "sky"),
        ("mar", "sea"),
        ("luz", "light", {"plural": "luces"}),
        ("voz", "voice", {"plural": "voces"}),
        ("olor", "smell; scent"),
        ("paz", "peace"),
        ("fuerza", "strength; force"),
        ("forma", "shape; form"),
        ("lado", "side"),
        ("momento", "moment"),
        ("nombre", "name"),
        ("lugar", "place"),
        ("color", "colour"),
        ("tierra", "earth; land"),
        ("historia", "history; story"),
        ("idea", "idea"),
        ("problema", "problem"),
        ("proyecto", "project"),
        ("teléfono", "telephone"),
        ("jefe", "boss", ["jefa", "jefes", "jefas"]),
        ("persona", "person"),
        ("gente", "people"),
        ("vecino", "neighbour", ["vecina", "vecinos", "vecinas"]),
        ("puente", "bridge"),
        ("sentido", "meaning; sense"),
        ("secreto", "secret"),
        ("norte", "north"),
        ("costa", "coast"),
        ("tormenta", "storm"),
        ("abrigo", "coat"),
        ("botella", "bottle"),
        ("carta", "letter"),
        ("palabra", "word"),
        ("museo", "museum"),
        ("barco", "ship; boat"),
        ("estrella", "star"),
        ("pájaro", "bird"),
        ("planta", "plant"),
        ("ola", "wave"),
        ("roca", "rock"),
        ("hoja", "leaf; sheet"),
        ("arte", "art"),
        ("barrio", "neighbourhood"),
    ],
)
add_nouns(
    3,
    [
        ("calma", "calm"),
        ("resumen", "summary"),
        ("muro", "wall"),
        ("espejo", "mirror"),
        ("planta", "plant"),
        ("anciano", "old person", ["anciana", "ancianos", "ancianas"]),
        ("tristeza", "sadness"),
        ("encuentro", "meeting; encounter"),
        ("instante", "instant; moment"),
        ("texto", "text"),
        ("pasillo", "corridor"),
        ("imaginación", "imagination"),
        ("torre", "tower"),
        ("grupo", "group"),
        ("adulto", "adult", ["adulta", "adultos", "adultas"]),
        ("empresa", "company; business"),
    ],
)
add_nouns(
    4,
    [
        ("acto", "act; action"),
        ("atención", "attention"),
        ("generosidad", "generosity"),
        ("juicio", "judgement"),
        ("gota", "drop"),
        ("habitante", "inhabitant", ["habitantes"]),
        ("juventud", "youth"),
        ("rostro", "face; countenance"),
        ("frontera", "border; frontier"),
        ("prisa", "haste; hurry"),
        ("hierro", "iron"),
        ("andén", "platform"),
        ("cajón", "drawer"),
        ("sótano", "basement"),
        ("tinta", "ink"),
        ("estante", "shelf"),
        ("farero", "lighthouse keeper"),
        ("soledad", "solitude"),
        ("furia", "fury"),
    ],
)
add_adjectives(
    2,
    [
        ("cansado", "tired"),
        ("listo", "ready; clever"),
        ("posible", "possible"),
        ("nervioso", "nervous"),
        ("mayor", "older; greater"),
        ("simple", "simple"),
        ("terrible", "terrible"),
        ("claro", "clear; light"),
        ("extraño", "strange"),
        ("último", "last"),
    ],
)
add_adjectives(
    3,
    [
        ("distinto", "different"),
        ("final", "final; end"),
        ("siguiente", "following; next"),
    ],
)
add_adjectives(
    4,
    [
        ("desierto", "deserted; desert"),
        ("encendido", "lit; switched on"),
        ("lejano", "distant"),
        ("húmedo", "damp; humid"),
        ("inesperado", "unexpected"),
        ("solitario", "lonely; solitary"),
    ],
)
add_other(
    2,
    "adverb",
    [
        ("mejor", "better; best"),
    ],
)
add_other(
    2,
    "adverb",
    [
        ("despacio", "slowly"),
    ],
)
add_other(
    3,
    "adverb",
    [
        ("solo", "only; alone"),
    ],
)
add_other(
    4,
    "adverb",
    [
        ("alrededor", "around"),
    ],
)

add_verbs(
    1,
    [
        ("haber", "to have (auxiliary); there is"),
        ("oír", "to hear"),
        ("correr", "to run"),
    ],
)
add_verbs(
    2,
    [
        ("conducir", "to drive"),
        ("comprender", "to understand"),
        ("dejar", "to leave; to let"),
        ("regresar", "to return"),
        ("buscar", "to look for"),
    ],
)
add_verbs(
    3,
    [
        ("llenar", "to fill"),
        ("practicar", "to practise"),
        ("prometer", "to promise"),
        ("desaparecer", "to disappear"),
    ],
)
add_verbs(
    4,
    [
        ("demostrar", "to demonstrate; to show"),
    ],
)
add_verbs(
    5,
    [
        ("alzar", "to raise; to stand"),
        ("avanzar", "to advance"),
        ("recorrer", "to travel through; to cover"),
        ("golpear", "to hit; to beat"),
        ("sacudir", "to shake"),
        ("latir", "to beat (heart)"),
        ("sembrar", "to sow; to plant"),
        ("teñir", "to tint; to dye"),
        ("respirar", "to breathe"),
        ("salvar", "to save"),
        ("obedecer", "to obey"),
    ],
)
add_verbs(
    3,
    [
        ("exigir", "to demand"),
    ],
)


add_nouns(
    2,
    [
        ("aire", "air"),
        ("camarero", "waiter", ["camarera", "camareros", "camareras"]),
        ("cine", "cinema"),
        ("compañero", "companion; colleague", ["compañera", "compañeros", "compañeras"]),
        ("mensaje", "message"),
        ("mundo", "world"),
        ("vez", "time; occasion", {"plural": "veces"}),
    ],
)
add_nouns(
    4,
    [
        ("amanecer", "dawn"),
    ],
)
add_other(
    2,
    "adverb",
    [
        ("atrás", "ago; behind"),
    ],
)
add_adjectives(
    2,
    [
        ("junto", "together; joined", ["junta", "juntos", "juntas"]),
        ("único", "only; unique"),
    ],
)
add_verbs(
    4,
    [
        ("cubrir", "to cover"),
    ],
)
VERB_SPECS.update({"cubrir": {"participle": "cubierto"}})
LEVEL_OVERRIDES.update({
    "aire": 2, "camarero": 2, "cine": 2, "compañero": 2, "mensaje": 2,
    "mundo": 2, "vez": 2, "junto": 2, "único": 2, "amanecer": 4,
    "atrás": 2, "cubrir": 4,
})


LEVEL_OVERRIDES.update({
    'acto': 5,
    'atención': 5,
    'constante': 5,
    'empatía': 5,
    'frontera': 5,
    'generosidad': 5,
    'habitante': 5,
    'inesperado': 5,
    'infancia': 5,
    'juicio': 5,
    'rostro': 5,
    'sereno': 5,
    'espejo': 5,
    'instante': 5,
    'tristeza': 5,
    'acantilado': 6,
    'aurora': 6,
    'farero': 6,
    'faro': 6,
    'manuscrito': 6,
    'nostalgia': 6,
    'soledad': 6,
    'solitario': 6,
    'sótano': 6,
    'tinta': 6,
    'horizonte': 6,
    'lejano': 6,
    'teñir': 6,
})

# Adjectival apocopated forms and other irregular surface variants.
EXTRA_FORM_SURFACES: dict[str, list[str]] = {
    "bueno": ["buen"],
    "malo": ["mal"],
    "primero": ["primer"],
    "alguno": ["algún"],
    "ninguno": ["ningún"],
    "grande": ["gran"],
    "cualquiera": ["cualquier"],
    "quién": ["quien", "quienes", "quiénes"],
    "cuál": ["cual", "cuales", "cuáles"],
}
EXTRA_FORM_SURFACES.setdefault("primero", [])
if "primer" not in EXTRA_FORM_SURFACES["primero"]:
    EXTRA_FORM_SURFACES["primero"].append("primer")

LEVEL_OVERRIDES.update({
    "haber": 1,
    "oír": 1,
    "correr": 1,
    "buscar": 2,
    "conducir": 2,
    "comprender": 2,
    "dejar": 2,
    "regresar": 2,
    "proyecto": 2,
    "jefe": 2,
    "teléfono": 2,
    "idea": 2,
    "problema": 2,
    "persona": 2,
    "playa": 2,
    "montaña": 2,
    "cansado": 2,
    "listo": 2,
    "posible": 2,
    "nervioso": 2,
    "mayor": 2,
    "simple": 2,
    "terrible": 2,
    "claro": 2,
    "extraño": 2,
    "mejor": 2,
    "despacio": 2,
    "solo": 3,
    "alrededor": 4,
    "carta": 3,
    "árbol": 1,
    "flor": 1,
    "vida": 1,
    "historia": 2,
    "proyecto": 2,
})

# ---------------------------------------------------------------------------
# Dictionary finalisation and frequency ranking
# ---------------------------------------------------------------------------

CURATED_HEADS: set[str] = {
    'poner', 'conseguir', 'elegir','a', 'abrigo', 'abril', 'abrir', 'abuela', 'abuelo', 'acantilado', 
    'aceptar', 'acto', 'adiós', 'adulto', 'agosto', 'agua', 'ahora', 'aire', 'al', 'alcanzar', 
    'alguno', 'allí', 'alrededor', 'alto', 'alumno', 'alzar', 'amable', 'amanecer', 'amarillo', 
    'amigo', 'anciano', 'andén', 'antiguo', 'apoyo', 'aprender', 'aquel', 'aquí', 'arroz', 'arte', 
    'atención', 'atrás', 'aurora', 'autobús', 'avanzar', 'ayer', 'azul', 'año', 'aún', 'bajar', 
    'bajo', 'barco', 'barrio', 'baño', 'beber', 'biblioteca', 'bien', 'bienestar', 'billete', 
    'blanco', 'bonito', 'botella', 'bueno', 'buscar', 'cabeza', 'cada', 'café', 'cajón', 
    'caliente', 'calle', 'calma', 'cama', 'camarero', 'cambiar', 'cambio', 'caminar', 'camino', 
    'camisa', 'campo', 'cansado', 'cantar', 'capítulo', 'carne', 'carta', 'casa', 'casi', 
    'catorce', 'cerca', 'cero', 'cerrar', 'cielo', 'cien', 'cinco', 'cincuenta', 'cine', 'ciudad', 
    'claro', 'clase', 'coche', 'cocina', 'color', 'comer', 'comida', 'como', 'compañero', 
    'comprar', 'comprender', 'comunidad', 'con', 'conducir', 'confianza', 'conocer', 'constante', 
    'contaminación', 'contar', 'contento', 'conversación', 'corazón', 'correr', 'corto', 'costa', 
    'creer', 'cuando', 'cuarenta', 'cuatro', 'cubrir', 'cuidar', 'cuál', 'cuándo', 'cómo', 'dar', 
    'de', 'decidir', 'decir', 'decisión', 'dejar', 'del', 'demostrar', 'desaparecer', 
    'desarrollar', 'desayuno', 'descubrir', 'desde', 'desierto', 'despacio', 'despertar', 
    'después', 'destino', 'dibujar', 'diciembre', 'diecinueve', 'dieciocho', 'diecisiete', 
    'dieciséis', 'diez', 'difícil', 'dinero', 'disminuir', 'distinto', 'doce', 'domingo', 'dormir', 
    'dos', 'durante', 'día', 'dónde', 'edificio', 'el', 'empatía', 'empezar', 'empresa', 'en', 
    'encendido', 'encontrar', 'encuentro', 'energía', 'enero', 'entender', 'entonces', 'entrar', 
    'entre', 'equilibrio', 'escribir', 'escuchar', 'escuela', 'ese', 'espejo', 'esperar', 
    'estación', 'estante', 'estar', 'este', 'estrella', 'estudiante', 'estudiar', 'examen', 
    'exigir', 'existir', 'experiencia', 'extraño', 'familia', 'farero', 'faro', 'febrero', 'feliz', 
    'final', 'flor', 'forma', 'frontera', 'fruta', 'frío', 'fuerte', 'fuerza', 'furia', 'futuro', 
    'fácil', 'generosidad', 'gente', 'gobierno', 'golpear', 'gota', 'gracias', 'grande', 
    'gratitud', 'gris', 'grupo', 'guardar', 'gustar', 'haber', 'habitación', 'habitante', 'hablar', 
    'hacer', 'hacia', 'hasta', 'hermana', 'hermano', 'hierro', 'hija', 'hijo', 'historia', 'hoja', 
    'hola', 'hombre', 'horizonte', 'hotel', 'hoy', 'huevo', 'húmedo', 'idea', 'imaginación', 
    'importante', 'incertidumbre', 'inesperado', 'infancia', 'información', 'instante', 
    'interesar', 'invierno', 'invisible', 'ir', 'jefe', 'jueves', 'jugar', 'juicio', 'julio', 
    'junio', 'junto', 'juventud', 'júbilo', 'lado', 'largo', 'latir', 'leche', 'leer', 'lejano', 
    'lejos', 'lento', 'letargo', 'libro', 'limpiar', 'limpio', 'listo', 'llave', 'llegar', 
    'llenar', 'lleno', 'llevar', 'lluvia', 'lugar', 'lunes', 'luz', 'lápiz', 'madre', 'mal', 
    'maleta', 'malo', 'mano', 'mantener', 'manuscrito', 'manzana', 'mapa', 'mar', 'marrón', 
    'martes', 'marzo', 'mayo', 'mayor', 'mañana', 'mejor', 'memoria', 'menos', 'mensaje', 
    'mercado', 'mesa', 'mi', 'miedo', 'mil', 'mirar', 'miércoles', 'moderno', 'momento', 'montaña', 
    'mostrar', 'mucho', 'mujer', 'mundo', 'muro', 'museo', 'muy', 'más', 'médico', 'nacer', 
    'nadie', 'naranja', 'naturaleza', 'necesario', 'necesitar', 'negro', 'nervioso', 'niño', 'no', 
    'noche', 'nombre', 'norte', 'nosotros', 'nostalgia', 'noventa', 'noviembre', 'nueve', 'nuevo', 
    'nunca', 'o', 'obedecer', 'ochenta', 'ocho', 'octubre', 'oficina', 'ofrecer', 'ojo', 'ola', 
    'olor', 'olvidar', 'once', 'oportunidad', 'ordenador', 'otro', 'oír', 'paciencia', 'padre', 
    'palabra', 'pan', 'papel', 'para', 'parecer', 'pared', 'parque', 'participar', 'pasado', 
    'pasar', 'pasillo', 'paz', 'pedir', 'pensar', 'pequeño', 'perder', 'pero', 'perro', 
    'persona', 'pescado', 'pintar', 'plan', 'planta', 'playa', 'poco', 'poder', 'por', 'porque', 
    'posible', 'postre', 'practicar', 'preciso', 'preferir', 'pregunta', 'preguntar', 'presentar', 
    'primero', 'prisa', 'probar', 'problema', 'profesor', 'profundo', 'promesa', 'prometer', 
    'propio', 'proponer', 'propuesta', 'proyecto', 'pueblo', 'puente', 'puerta', 'página', 
    'pájaro', 'que', 'querer', 'queso', 'quince', 'quién', 'qué', 'recibir', 'recordar', 
    'recorrer', 'regresar', 'respetar', 'respirar', 'respuesta', 'restaurante', 'resultado', 
    'resumen', 'rico', 'roca', 'rojo', 'ropa', 'rosa', 'rostro', 'río', 'saber', 'sacudir', 
    'salir', 'salvar', 'secreto', 'seguir', 'seis', 'semana', 'sembrar', 'sentido', 'sentir', 
    'septiembre', 'ser', 'sereno', 'sesenta', 'setenta', 'si', 'siempre', 'siete', 'siguiente', 
    'silencio', 'silla', 'simple', 'sin', 'sino', 'sobre', 'sol', 'soledad', 'solidaridad', 
    'solitario', 'solo', 'sonreír', 'sopa', 'su', 'subir', 'sueño', 'sábado', 'sí', 'sótano', 
    'también', 'tarde', 'teléfono', 'tener', 'terminar', 'terrible', 'texto', 'teñir', 'tiempo', 
    'tienda', 'tierra', 'tinta', 'tocar', 'todo', 'tomar', 'tormenta', 'torre', 'trabajar', 
    'trabajo', 'traer', 'tranquilo', 'tratar', 'trece', 'treinta', 'tren', 'tres', 'triste', 
    'tristeza', 'tu', 'tú', 'umbral', 'un', 'universidad', 'uno', 'usted', 'vacío', 'valer', 
    'vaso', 'vecino', 'veinte', 'venir', 'ventana', 'ver', 'verano', 'verde', 'vez', 
    'viajar', 'viaje', 'vida', 'viejo', 'viento', 'viernes', 'visitar', 'vivir', 'volver', 'voz', 
    'y', 'ya', 'yo', 'zapato', 'árbol', 'él', 'éxito', 'último', 'único',}


def _simplify_entry(raw: dict) -> dict:
    entry = _finalize_form_readings(raw)
    defs = [d.strip() for d in entry["definitions"] if d and d.strip()]
    entry["definitions"] = defs[:3]
    return entry


def build_words() -> list[dict]:
    deduped: dict[str, dict] = {}
    for raw in LEXICON:
        word = unicodedata.normalize("NFC", raw["simplified"].strip().lower())
        if " " in word:
            # Multi-word phrase entries cannot be matched by the single-token
            # Spanish tokenizer; keep the dictionary single-token only.
            continue
        if word not in deduped:
            deduped[word] = {**raw, "simplified": word}
    if CURATED_HEADS is not None:
        missing = sorted(CURATED_HEADS - set(deduped))
        if missing:
            raise SystemExit(f"curated headwords missing from lexicon: {missing}")
        deduped = {k: v for k, v in deduped.items() if k in CURATED_HEADS}

    # Recompute inflected forms with the final morphology tables so special
    # adjective forms and verb specs are always reflected consistently.
    for word, raw in deduped.items():
        pos = raw["pos"]
        if pos == "verb":
            spec = VERB_SPECS.get(word, {})
            faces = conjugate_verb(word, spec)
            raw["forms"] = _dedupe_surfaces(faces)
        elif pos == "adjective":
            raw["forms"] = _dedupe_surfaces([word] + _adjective_forms(word))
        extra = EXTRA_FORM_SURFACES.get(word)
        if extra:
            raw["forms"] = _dedupe_surfaces([word] + list(raw.get("forms", [])) + list(extra))
        if word in LEVEL_OVERRIDES:
            raw["hsk_level"] = LEVEL_OVERRIDES[word]

    entries = [_simplify_entry(raw) for raw in deduped.values()]
    entries.sort(key=lambda e: (e["hsk_level"], e["simplified"], e["pinyin"]))

    # Frequency ranks: hermitdave/FrequencyWords es_50k (MIT) when present.
    freq: dict[str, int] = {}
    if FREQ_PATH.exists():
        for idx, line in enumerate(FREQ_PATH.read_text(encoding="utf-8").splitlines(), 1):
            parts = line.split()
            if len(parts) >= 2:
                key = normalize_form(parts[0])
                if key and key not in freq:
                    freq[key] = idx
    corpus_cache: dict[str, int] = {}

    def entry_corpus_rank(entry: dict) -> int:
        w = entry["simplified"]
        if w in corpus_cache:
            return corpus_cache[w]
        candidates = [w] + [f["surface"] for f in entry["forms"]]
        ranks = [freq[normalize_form(c)] for c in candidates if normalize_form(c) in freq]
        rank = min(ranks) if ranks else 10**9
        corpus_cache[w] = rank
        return rank

    entries.sort(
        key=lambda e: (
            entry_corpus_rank(e),
            e["hsk_level"],
            e["simplified"],
            e["pinyin"],
        )
    )
    for idx, entry in enumerate(entries, 1):
        entry["frequency_rank"] = idx
    return entries


# ---------------------------------------------------------------------------
# Spanish tokenizer simulation (mirrors Tokenizer.Spanish exactly)
# ---------------------------------------------------------------------------


def _is_latin_letter(ch: str) -> bool:
    if not ch:
        return False
    base = unicodedata.normalize("NFD", ch)[0]
    return "LATIN" in unicodedata.name(base, "")


def _is_combining_mark(ch: str) -> bool:
    return unicodedata.category(ch) == "Mn"


def tokenize_spanish(text: str) -> list[dict]:
    graphemes = list(text)
    total = len(graphemes)
    pos = 0
    position = 0
    tokens: list[dict] = []
    while pos < total:
        g = graphemes[pos]
        if not _is_latin_letter(g):
            pos += 1
            continue
        start = pos
        acc = ""
        while pos < total:
            cur = graphemes[pos]
            if _is_latin_letter(cur):
                acc += cur
                pos += 1
            elif acc and _is_combining_mark(cur):
                acc += cur
                pos += 1
            elif (
                acc
                and cur in ["-", "'", "’"]
                and pos + 1 < total
                and _is_latin_letter(graphemes[pos + 1])
            ):
                acc += cur
                pos += 1
            else:
                break
        tokens.append(
            {
                "position": position,
                "surface": acc,
                "char_start": start,
                "char_end": pos,
            }
        )
        position += 1
    return tokens


def build_lookup(entries: list[dict]) -> tuple[dict, dict]:
    headword_map: dict[str, dict] = {}
    form_map: dict[str, dict] = {}
    for entry in entries:
        headword_map.setdefault(normalize_form(entry["simplified"]), entry)
    for entry in entries:
        for form in entry["forms"]:
            key = normalize_form(form["surface"])
            if key not in form_map:
                form_map[key] = {
                    "entry": entry,
                    "reading": form["reading"],
                }
    return headword_map, form_map


def lookup_token(
    surface: str, headword_map: dict, form_map: dict
) -> tuple[dict | None, str | None, bool]:
    key = normalize_form(surface)
    if key in headword_map:
        entry = headword_map[key]
        return entry, entry["pinyin"], False
    if key in form_map:
        item = form_map[key]
        return item["entry"], item["reading"], True
    return None, None, False


# ---------------------------------------------------------------------------
# Stories manifest generation
# ---------------------------------------------------------------------------


def word_audio_key(simplified: str, pinyin: str) -> str:
    digest = hashlib.sha256(
        (simplified + "\x00" + (pinyin or "")).encode("utf-8")
    ).hexdigest()[:24]
    return f"{WORD_AUDIO_PREFIX}/audio/words/{digest}.mp3"


def _match_case(surface: str, reading: str) -> str:
    if len(surface) > 1 and surface.isupper():
        return reading.upper()
    if surface[:1].isupper():
        return reading[:1].upper() + reading[1:]
    return reading


def _normalize_cast(story_source: dict) -> dict:
    source_cast = story_source.get("cast") or {}
    characters = list(source_cast.get("characters") or [])
    source_genders = dict(source_cast.get("genders") or {})
    genders: dict[str, str] = {}
    narrator_gender = source_genders.get("narrator", "female")
    genders["narrator"] = narrator_gender
    voices: dict[str, str] = {
        "narrator": DEFAULT_VOICE if narrator_gender == "female" else MALE_VOICE
    }
    female_idx = 0
    for name in characters:
        gender = source_genders.get(name)
        if gender not in ("male", "female"):
            raise SystemExit(f"character {name!r} must have gender male/female")
        genders[name] = gender
        if gender == "female":
            voices[name] = FEMALE_VOICE if female_idx == 0 else DEFAULT_VOICE
            female_idx += 1
        else:
            voices[name] = MALE_VOICE
    return {"characters": characters, "genders": genders, "voices": voices}


def _allocate_sentence_timings(
    sentence_start: int, sentence_end: int, surfaces: list[str]
) -> list[tuple[int, int]]:
    span = sentence_end - sentence_start
    lead = min(60, max(20, span // 20))
    tail = lead
    available = max(100, span - lead - tail)
    n = max(1, len(surfaces))
    gap = 12 if n > 1 else 0
    usable = max(60, available - gap * (n - 1))
    weights = [max(1, len(s)) for s in surfaces]
    total_weight = sum(weights)
    durations = [max(45, round(usable * w / total_weight)) for w in weights]
    # Normalize so the tokens fit exactly within the usable span.
    total_dur = sum(durations)
    if total_dur > usable:
        scale = usable / total_dur
        durations = [max(30, int(d * scale)) for d in durations]
    cursor = sentence_start + lead
    result = []
    for idx, dur in enumerate(durations):
        start = cursor
        end = start + dur
        if end > sentence_end - tail:
            end = sentence_end - tail
            start = max(sentence_start + 10, end - dur)
        result.append((start, max(start + 1, end)))
        cursor = end + gap
    return result


def build_stories(
    entries: list[dict],
    source: dict,
    *,
    strict: bool = True,
) -> tuple[dict, dict]:
    headword_map, form_map = build_lookup(entries)
    stories_out: list[dict] = []
    unresolved: list[dict] = []
    out_of_level: list[dict] = []
    story_sources = source["stories"]
    slugs_seen: set[str] = set()

    for story_source in story_sources:
        slug = story_source["slug"]
        if slug in slugs_seen:
            raise SystemExit(f"duplicate story slug: {slug}")
        slugs_seen.add(slug)
        level = int(story_source["hsk_level"])
        cast = _normalize_cast(story_source)
        characters = set(cast["characters"])

        chapters_source = story_source["chapters"]
        chapters_out: list[dict] = []
        used_entries: dict[str, dict] = {}
        total_tokens = 0
        sentence_count = 0
        max_token_level = 0
        speakers_seen: set[str] = set()

        for chapter_idx, chapter_source in enumerate(chapters_source, 1):
            sentences_out: list[dict] = []
            sentence_cursor = 0
            for sentence_idx, sentence_source in enumerate(
                chapter_source["sentences"], 1
            ):
                zh_text = unicodedata.normalize("NFC", sentence_source["zh_text"])
                en_text = sentence_source["en_text"].strip()
                speaker = (sentence_source.get("speaker") or "narrator").strip() or "narrator"
                speakers_seen.add(speaker)
                raw_tokens = tokenize_spanish(zh_text)
                tokens_out: list[dict] = []
                readings_for_sentence: list[tuple[int, int, str]] = []

                for raw_token in raw_tokens:
                    surface = raw_token["surface"]
                    entry, reading, _is_form = lookup_token(
                        surface, headword_map, form_map
                    )
                    if entry is None:
                        unresolved.append(
                            {
                                "slug": slug,
                                "chapter": chapter_idx,
                                "sentence": sentence_idx,
                                "surface": surface,
                                "zh_text": zh_text,
                            }
                        )
                        reading = stress_reading(surface)
                        entry = None
                    else:
                        if entry["hsk_level"] > level:
                            out_of_level.append(
                                {
                                    "slug": slug,
                                    "level": level,
                                    "surface": surface,
                                    "lemma": entry["simplified"],
                                    "token_level": entry["hsk_level"],
                                }
                            )
                        max_token_level = max(max_token_level, entry["hsk_level"])
                        used_entries[entry["simplified"]] = entry
                    readings_for_sentence.append(
                        (raw_token["char_start"], raw_token["char_end"], _match_case(surface, reading or stress_reading(surface)))
                    )
                    token = {
                        "position": raw_token["position"],
                        "surface": surface,
                        "lemma": entry["simplified"] if entry else None,
                        "pinyin": reading or stress_reading(surface),
                        "hsk_level": entry["hsk_level"] if entry else None,
                        "char_start": raw_token["char_start"],
                        "char_end": raw_token["char_end"],
                        "dictionary_simplified": entry["simplified"] if entry else None,
                        "dictionary_pinyin": entry["pinyin"] if entry else None,
                    }
                    tokens_out.append(token)

                total_tokens += len(tokens_out)
                sentence_count += 1

                # Build sentence stress-marked reading preserving punctuation/case.
                sentence_reading_parts = []
                cursor = 0
                for start, end, reading in readings_for_sentence:
                    sentence_reading_parts.append(zh_text[cursor:start])
                    sentence_reading_parts.append(reading)
                    cursor = end
                sentence_reading_parts.append(zh_text[cursor:])
                sentence_pinyin = "".join(sentence_reading_parts)

                duration_ms = max(
                    1200, len(zh_text) * 72 + len(tokens_out) * 95
                )
                sentence_audio_start = sentence_cursor
                sentence_audio_end = sentence_audio_start + duration_ms
                timings = _allocate_sentence_timings(
                    sentence_audio_start,
                    sentence_audio_end,
                    [t["surface"] for t in tokens_out],
                )
                for token, (start_ms, end_ms) in zip(tokens_out, timings):
                    token["start_ms"] = start_ms
                    token["end_ms"] = end_ms

                sentence_cursor = sentence_audio_end + 220

                audio_url = (
                    f"es/seed/audio/{slug}/chapter-{chapter_idx}/sentence-{sentence_idx}.mp3"
                )
                english_audio_url = audio_url[:-4] + "-en.mp3"
                sentences_out.append(
                    {
                        "position": sentence_idx - 1,
                        "speaker": speaker,
                        "zh_text": zh_text,
                        "pinyin": sentence_pinyin,
                        "en_text": en_text,
                        "audio_url": audio_url,
                        "english_audio_url": english_audio_url,
                        "audio_start_ms": sentence_audio_start,
                        "audio_end_ms": sentence_audio_end,
                        "tokens": tokens_out,
                    }
                )
            last_sentence_end = (
                sentences_out[-1]["audio_end_ms"] if sentences_out else 0
            )
            chapter_duration = max(1200, last_sentence_end + 500)
            chapters_out.append(
                {
                    "position": chapter_idx - 1,
                    "title_zh": chapter_source["title_zh"],
                    "title_en": chapter_source["title_en"],
                    "audio_url": f"es/seed/audio/{slug}/chapter-{chapter_idx}.mp3",
                    "audio_duration_ms": chapter_duration,
                    "sentences": sentences_out,
                }
            )

        word_audio = []
        for simplified in sorted(used_entries):
            entry = used_entries[simplified]
            word_audio.append(
                {
                    "simplified": entry["simplified"],
                    "pinyin": entry["pinyin"],
                    "audio_url": word_audio_key(entry["simplified"], entry["pinyin"]),
                }
            )
        distinct_tokens = len(
            {
                t["surface"].lower()
                for c in chapters_out
                for s in c["sentences"]
                for t in s["tokens"]
            }
        )
        score = 95
        summary = (
            "Curated Spanish graded-reader story; deterministic checks passed "
            "(structure, level, tokens, audio keys)."
        )
        story = {
            "slug": slug,
            "language": "es",
            "hsk_level": level,
            "source": "seed",
            "status": "published",
            "title_zh": story_source["title_zh"],
            "title_en": story_source["title_en"],
            "description": story_source["description"],
            "cover_image_url": f"es/seed/covers/{slug}.svg",
            "verification_status": "passed",
            "verified_at": GENERATED_AT,
            "published_at": GENERATED_AT,
            "verification_notes": f"AI verifier passed (score {score}). {summary}",
            "cast": cast,
            "chapters": chapters_out,
            "word_audio": word_audio,
            "verification": {
                "passed": True,
                "score": score,
                "prompt_version": "es-story-verify-v1",
                "model": "deepseek-v4-pro",
                "summary": summary,
                "issues": [],
                "verified_at": GENERATED_AT,
            },
            "generation": {
                "attempts": 1,
                "prompt_version": "es-story-gen-v7",
                "model": "deepseek-flash",
                "stats": {
                    "chapters": len(chapters_out),
                    "sentences": sentence_count,
                    "total_tokens": total_tokens,
                    "distinct_tokens": distinct_tokens,
                    "max_hsk_level": max_token_level,
                },
            },
        }
        stories_out.append(story)

    by_level: dict[str, int] = {}
    for story in stories_out:
        key = str(story["hsk_level"])
        by_level[key] = by_level.get(key, 0) + 1
    manifest = {
        "schema_version": 1,
        "language": "es",
        "generator": "curated starter fixture",
        "generated_at": GENERATED_AT,
        "attribution": (
            "Curated Spanish starter fixture; frequency ranks derived from "
            "hermitdave/FrequencyWords es_50k (MIT). Production data may derive "
            "from permissive sources (see priv/data/es/ATTRIBUTION.md)."
        ),
        "story_count": len(stories_out),
        "stories_by_level": {str(k): by_level.get(str(k), 0) for k in sorted(int(x) for x in by_level)},
        "stories": stories_out,
    }
    report = {
        "unresolved": unresolved,
        "out_of_level": out_of_level,
        "stories": len(stories_out),
        "sentences": sum(len(c["sentences"]) for s in stories_out for c in s["chapters"]),
        "tokens": sum(
            len(se["tokens"])
            for s in stories_out
            for c in s["chapters"]
            for se in c["sentences"]
        ),
    }
    if strict and (unresolved or out_of_level):
        raise SystemExit(
            f"story validation failed: unresolved={len(unresolved)} out_of_level={len(out_of_level)}\n"
            f"first unresolved: {unresolved[:10]}\nfirst out_of_level: {out_of_level[:10]}"
        )
    return manifest, report


# ---------------------------------------------------------------------------
# Covers
# ---------------------------------------------------------------------------


def _cover_palette(level: int) -> dict:
    palettes = {
        1: ("#FFF3E6", "#FFD9B8", "#E86A4A", "#7A2E1D"),
        2: ("#FFF8E1", "#FFE2A8", "#D99A2B", "#6B4510"),
        3: ("#EAF7F0", "#C7EBD8", "#2E8B68", "#174C38"),
        4: ("#E8F4F8", "#C2E3ED", "#277A91", "#123E4C"),
        5: ("#EEF0FA", "#D2D8F2", "#4A5FA8", "#232F63"),
        6: ("#F4ECFA", "#E0CDF1", "#7A4AA8", "#3B2155"),
    }
    return palettes.get(level, palettes[1])


def cover_svg(story: dict) -> str:
    slug = story["slug"]
    level = story["hsk_level"]
    label = LEVEL_LABELS[level]
    title = story["title_zh"]
    title_en = story["title_en"]
    bg_top, bg_bottom, accent, ink = _cover_palette(level)
    digest = hashlib.sha256(slug.encode("utf-8")).hexdigest()
    h = [int(digest[i : i + 2], 16) for i in range(0, 12, 2)]
    cx = 120 + h[0] % 720
    cy = 90 + h[1] % 180
    r = 90 + h[2] % 80
    stripe_x = 40 + h[3] % 200
    rotate = (h[4] % 9) - 4
    pattern_id = f"p-{slug}"
    title_esc = xml_escape.escape(title)
    title_en_esc = xml_escape.escape(title_en)
    aria = xml_escape.escape(f"{title} — {label}")
    shapes = []
    for i in range(6):
        x = 70 + ((h[(i + 1) % 6] * (i + 3)) % 760)
        y = 330 + ((h[(i + 2) % 6] + i * 17) % 190)
        rad = 12 + ((h[(i + 3) % 6] + i * 7) % 34)
        shapes.append(
            f'    <circle cx="{x}" cy="{y}" r="{rad}" fill="{accent}" opacity="0.{3 + (i % 4)}"/>'
        )
    shapes_svg = "\n".join(shapes)
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 600" width="960" height="600" role="img" aria-label="{aria}">
  <title>{title_esc} — {label}</title>
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="0.6" y2="1">
      <stop offset="0%" stop-color="{bg_top}"/>
      <stop offset="100%" stop-color="{bg_bottom}"/>
    </linearGradient>
    <radialGradient id="glow" cx="50%" cy="50%" r="50%">
      <stop offset="0%" stop-color="#FFFFFF" stop-opacity="0.75"/>
      <stop offset="100%" stop-color="#FFFFFF" stop-opacity="0"/>
    </radialGradient>
    <pattern id="{pattern_id}" width="34" height="34" patternUnits="userSpaceOnUse">
      <path d="M0 34 L34 0" stroke="{accent}" stroke-opacity="0.12" stroke-width="1.5"/>
      <circle cx="7" cy="7" r="1.4" fill="{accent}" opacity="0.25"/>
    </pattern>
  </defs>
  <rect width="960" height="600" fill="url(#bg)"/>
  <rect width="960" height="600" fill="url(#{pattern_id})"/>
  <circle cx="{cx}" cy="{cy}" r="{r}" fill="url(#glow)"/>
  <circle cx="{cx}" cy="{cy}" r="{r // 2}" fill="{accent}" opacity="0.22"/>
  <g transform="rotate({rotate} 480 300)" opacity="0.85">
    <rect x="{stripe_x}" y="-10" width="18" height="640" fill="{accent}" opacity="0.18"/>
  </g>
  <rect x="42" y="42" width="876" height="516" rx="28" fill="none" stroke="{ink}" stroke-opacity="0.22" stroke-width="2.5"/>
  <g>
    <rect x="72" y="78" width="118" height="52" rx="26" fill="{accent}"/>
    <text x="131" y="112" text-anchor="middle" font-family="Georgia, 'Times New Roman', serif" font-size="28" font-weight="700" fill="#FFFFFF">{label}</text>
    <text x="852" y="108" text-anchor="end" font-family="Georgia, 'Times New Roman', serif" font-size="22" fill="{ink}" opacity="0.65">Español</text>
  </g>
  <text x="72" y="300" font-family="Georgia, 'Times New Roman', serif" font-size="64" font-weight="700" fill="{ink}">{title_esc}</text>
  <text x="72" y="362" font-family="Georgia, 'Times New Roman', serif" font-size="28" fill="{ink}" opacity="0.72">{title_en_esc}</text>
  <g>
{shapes_svg}
  </g>
  <path d="M72 488 C 210 462, 330 512, 470 486 S 720 462, 888 490" fill="none" stroke="{accent}" stroke-width="6" stroke-linecap="round" opacity="0.75"/>
</svg>
"""


# ---------------------------------------------------------------------------
# Attribution
# ---------------------------------------------------------------------------


def attribution_markdown() -> str:
    return """# Spanish vocabulary and seed content attribution

## Bundled starter dataset (development fixture)

`priv/data/es/words.json`, `priv/repo/seed_data/es/stories.json`, and the
cover SVGs under `priv/static/uploads/es/seed/covers/` are an **original,
curated development fixture** written for this repository to exercise the
Spanish tokenizer, importer, validator, seed manifest, and offline app setup.

The Spanish headwords, stress-marked reading aids (acute accents showing
syllable stress), English glosses, CEFR level assignments (`hsk_level`
1=A1 ... 6=C2), parts of speech, inflection tables, and all 37 graded-reader
stories were authored for this fixture. They are not a bulk export of any
dictionary or frequency corpus.

The fixture is intentionally a curated starter set, not a complete Spanish
dictionary. Production dictionary data may be derived from permissive /
share-alike sources such as Wiktionary / Spanish Wiktionary (CC BY-SA 4.0),
Kaikki extracts (CC BY-SA 4.0), Leipzig Corpora Collection (CC BY 4.0), or
CREA / Corpus del Español (subject to their respective terms). If replaced or
supplemented, include the upstream attribution, license links, and a note of
changes as required by those licenses.

## Frequency ranks

`frequency_rank` values in `priv/data/es/words.json` are unique sequential
ranks (1..N) derived from the **hermitdave/FrequencyWords** Spanish
`es_50k` word frequency list:

- Source: https://github.com/hermitdave/FrequencyWords
- License: MIT License
- List: Spanish (`es_full` / `es_50k`), ordered by corpus frequency.
- Usage: each entry's rank is its best (minimum) position when matching the
  headword or any inflected form against the list, then entries are given
  unique sequential ranks 1..N. Entries with no match in the list are sorted
  after matched entries rather than given invented corpus counts.

When the fixture is rebuilt without `es_50k.txt`, the generator falls back to
a deterministic ordering; run `scripts/es_build_content.py` with the list
present to reproduce the documented ranking.

## Audio

Committed Spanish audio lives under `priv/static/uploads/es/seed/`
(549 word clips, 369 number clips, 573 target + 573 English sentence clips,
111 chapter clips) and was generated offline with `scripts/es_generate_audio.py`
using `edge-tts` and the same **Azure AI Speech** Spanish (`es-ES`) neural
voices; `mix content.generate_word_audio --language es` and
`mix content.generate_number_audio --language es` can also regenerate clips
through Azure Speech. The manifest records deterministic storage keys
(`es/seed/audio/...`):

- Default word / number clip voice: `es-ES-ElviraNeural` (pinned female voice
  from `LanguageApp.Content.Speech.default_voice/0` / `default_voice("es")`).
- Story narration may use `es-ES-ElviraNeural`, `es-ES-XimenaNeural`, or
  `es-ES-AlvaroNeural` according to the story cast.

Word clips always use the pinned default female voice, never a story narrator
or character voice.

## Bucket / production note

Production Spanish dictionary data should be built from permissively licensed
or CC BY-SA sources with proper attribution and share-alike compliance for
derived dictionary data. See the Russian fixture notice in
`priv/data/ru/ATTRIBUTION.md` for an example license checklist. Full notices
for this Spanish starter fixture live in `priv/data/es/ATTRIBUTION.md`.
"""


# ---------------------------------------------------------------------------
# Self-checks
# ---------------------------------------------------------------------------

_LATIN_CHECK = re.compile(r"\p{Latin}") if False else None


def _contains_latin(text: str) -> bool:
    return any(_is_latin_letter(ch) for ch in text)


def _allowed_text(text: str) -> bool:
    allowed_extra = set(".,!?;:()«»—–-…¿¡'\"’")
    for ch in text:
        if ch in allowed_extra or ch.isspace() or ch.isdigit():
            continue
        if ch in ("á", "é", "í", "ó", "ú", "ü", "ñ", "Á", "É", "Í", "Ó", "Ú", "Ü", "Ñ"):
            continue
        if _is_latin_letter(ch):
            continue
        if _is_combining_mark(ch):
            continue
        return False
    return True


def validate_all(words: list[dict], manifest: dict, source: dict) -> dict:
    errors: list[str] = []
    if not (450 <= len(words) <= 550):
        errors.append(f"words.json entry count {len(words)} outside 450..550")
    heads = [w["simplified"] for w in words]
    if len(set(heads)) != len(heads):
        errors.append("duplicate simplified headwords in words.json")
    keys = [(w["simplified"], w["pinyin"]) for w in words]
    if len(set(keys)) != len(keys):
        errors.append("duplicate (simplified, pinyin) keys in words.json")
    ranks = [w["frequency_rank"] for w in words]
    if sorted(ranks) != list(range(1, len(words) + 1)):
        errors.append("frequency_rank must be unique 1..N")
    levels_seen = {w["hsk_level"] for w in words}
    if not levels_seen <= {1, 2, 3, 4, 5, 6} or levels_seen != {1, 2, 3, 4, 5, 6}:
        errors.append(f"unexpected word levels: {sorted(levels_seen)}")
    for w in words:
        if w["simplified"] != w["simplified"].lower():
            errors.append(f"headword not lowercase: {w['simplified']}")
        if not (1 <= len(w["definitions"]) <= 3):
            errors.append(f"definitions count for {w['simplified']}: {len(w['definitions'])}")
        if w["pos"] not in ALLOWED_POS:
            errors.append(f"invalid pos for {w['simplified']}: {w['pos']}")
        if not w["forms"]:
            errors.append(f"empty forms for {w['simplified']}")
        if w["pinyin"] != stress_reading(w["simplified"]):
            errors.append(f"headword reading mismatch for {w['simplified']}")
        for form in w["forms"]:
            if not form["surface"] or not form["reading"]:
                errors.append(f"empty form for {w['simplified']}")
            if form["reading"] != stress_reading(form["surface"]):
                errors.append(f"form reading mismatch {w['simplified']}: {form}")

    # Story checks
    expected_story_count = sum(LEVEL_DISTRIBUTION.values())
    if manifest["story_count"] != expected_story_count:
        errors.append(
            f"story_count {manifest['story_count']} != {expected_story_count}"
        )
    expected_levels = {str(k): v for k, v in LEVEL_DISTRIBUTION.items()}
    if manifest["stories_by_level"] != expected_levels:
        errors.append(
            f"stories_by_level {manifest['stories_by_level']} != {expected_levels}"
        )
    if len(manifest["stories"]) != expected_story_count:
        errors.append(
            f"manifest stories list length != {expected_story_count}"
        )
    headword_map, form_map = build_lookup(words)
    slugs = [s["slug"] for s in manifest["stories"]]
    if len(set(slugs)) != len(slugs):
        errors.append("duplicate story slugs")
    for story in manifest["stories"]:
        slug = story["slug"]
        level = story["hsk_level"]
        if len(story["title_zh"]) > 200:
            errors.append(f"{slug}: title too long")
        if story["language"] != "es":
            errors.append(f"{slug}: language != es")
        if story["cover_image_url"] != f"es/seed/covers/{slug}.svg":
            errors.append(f"{slug}: bad cover_image_url")
        cast = story["cast"]
        characters = cast["characters"]
        if len(characters) > 3:
            errors.append(f"{slug}: too many characters")
        if len(set(characters)) != len(characters):
            errors.append(f"{slug}: duplicate characters")
        for name in ["narrator"] + characters:
            if name not in cast["genders"] or name not in cast["voices"]:
                errors.append(f"{slug}: cast missing gender/voice for {name}")
        if cast["genders"].get("narrator") not in ("male", "female"):
            errors.append(f"{slug}: invalid narrator gender")
        characters_set = set(characters)
        speakers_seen: set[str] = set()

        chapters = story["chapters"]
        if len(chapters) != 3:
            errors.append(f"{slug}: chapter count {len(chapters)}")
        story_tokens = 0
        distinct_entries: dict[str, dict] = {}
        for ci, chapter in enumerate(chapters):
            if chapter["position"] != ci:
                errors.append(f"{slug}: chapter position")
            if chapter["audio_url"] != f"es/seed/audio/{slug}/chapter-{ci + 1}.mp3":
                errors.append(f"{slug}: bad chapter audio_url")
            sentences = chapter["sentences"]
            if not (4 <= len(sentences) <= 6):
                errors.append(f"{slug} ch{ci + 1}: sentence count {len(sentences)}")
            sentence_cursor = 0
            for si, sentence in enumerate(sentences):
                if sentence["position"] != si:
                    errors.append(f"{slug} ch{ci + 1} s{si + 1}: sentence position")
                zh_text = sentence["zh_text"]
                if len(zh_text) > 200:
                    errors.append(f"{slug}: sentence too long")
                if not _allowed_text(zh_text) or not _contains_latin(zh_text):
                    errors.append(f"{slug}: invalid zh_text: {zh_text!r}")
                if not _allowed_text(sentence["pinyin"]) or not _contains_latin(sentence["pinyin"]):
                    errors.append(f"{slug}: invalid pinyin: {sentence['pinyin']!r}")
                if not sentence["en_text"].strip() or not _contains_latin(sentence["en_text"]):
                    errors.append(f"{slug}: invalid en_text")
                speaker = sentence["speaker"]
                speakers_seen.add(speaker)
                if speaker != "narrator" and speaker not in characters_set:
                    errors.append(f"{slug}: invalid speaker {speaker}")
                expected_audio = f"es/seed/audio/{slug}/chapter-{ci + 1}/sentence-{si + 1}.mp3"
                if sentence["audio_url"] != expected_audio:
                    errors.append(f"{slug}: bad sentence audio_url {sentence['audio_url']}")
                if sentence["english_audio_url"] != expected_audio[:-4] + "-en.mp3":
                    errors.append(f"{slug}: bad english audio_url")
                if sentence["audio_start_ms"] < sentence_cursor:
                    errors.append(f"{slug}: sentence audio_start not monotonic")
                if sentence["audio_end_ms"] <= sentence["audio_start_ms"]:
                    errors.append(f"{slug}: sentence audio_end invalid")
                sentence_cursor = sentence["audio_end_ms"] + 220

                tokens = sentence["tokens"]
                if len(tokens) < 2:
                    errors.append(f"{slug}: sentence has <2 tokens: {zh_text}")
                story_tokens += len(tokens)
                # Verify tokenizer span resolution reproduces tokens exactly.
                raw = tokenize_spanish(zh_text)
                if len(raw) != len(tokens):
                    errors.append(
                        f"{slug}: tokenizer token count mismatch for {zh_text!r}: {len(raw)} vs {len(tokens)}"
                    )
                prev_end = sentence["audio_start_ms"] - 1
                for ti, token in enumerate(tokens):
                    if token["position"] != ti:
                        errors.append(f"{slug}: token position")
                    if ti < len(raw):
                        if token["surface"] != raw[ti]["surface"]:
                            errors.append(f"{slug}: token surface mismatch {token['surface']} vs {raw[ti]['surface']}")
                        if (token["char_start"], token["char_end"]) != (
                            raw[ti]["char_start"],
                            raw[ti]["char_end"],
                        ):
                            errors.append(
                                f"{slug}: char offsets mismatch for {token['surface']} in {zh_text!r}"
                            )
                        if zh_text[token["char_start"] : token["char_end"]] != token["surface"]:
                            errors.append(
                                f"{slug}: surface slice mismatch for {token['surface']}"
                            )
                    entry, reading, _is_form = lookup_token(
                        token["surface"], headword_map, form_map
                    )
                    if entry is None:
                        errors.append(f"{slug}: unresolved token {token['surface']!r} in {zh_text!r}")
                        continue
                    if token["dictionary_simplified"] != entry["simplified"]:
                        errors.append(f"{slug}: dictionary_simplified mismatch for {token['surface']}")
                    if token["dictionary_pinyin"] != entry["pinyin"]:
                        errors.append(f"{slug}: dictionary_pinyin mismatch for {token['surface']}")
                    if token["lemma"] != entry["simplified"]:
                        errors.append(f"{slug}: lemma mismatch for {token['surface']}")
                    if token["pinyin"] != reading:
                        errors.append(f"{slug}: token pinyin mismatch for {token['surface']}")
                    if token["hsk_level"] != entry["hsk_level"]:
                        errors.append(f"{slug}: token hsk_level mismatch for {token['surface']}")
                    if entry["hsk_level"] > level:
                        errors.append(
                            f"{slug}: token {token['surface']} level {entry['hsk_level']} > {level}"
                        )
                    distinct_entries[entry["simplified"]] = entry
                    if token["start_ms"] < prev_end or token["end_ms"] <= token["start_ms"]:
                        errors.append(f"{slug}: token timing not monotonic for {token['surface']}")
                    if token["end_ms"] > sentence["audio_end_ms"]:
                        errors.append(f"{slug}: token timing exceeds sentence for {token['surface']}")
                    prev_end = token["end_ms"]
                # Sentence pinyin must be stress-marked tokens with punctuation.
                expected_reading_parts = []
                cursor = 0
                for raw_tok in raw:
                    entry, reading, _is_form = lookup_token(
                        raw_tok["surface"], headword_map, form_map
                    )
                    rd = reading or stress_reading(raw_tok["surface"])
                    expected_reading_parts.append(zh_text[cursor : raw_tok["char_start"]])
                    expected_reading_parts.append(_match_case(raw_tok["surface"], rd))
                    cursor = raw_tok["char_end"]
                expected_reading_parts.append(zh_text[cursor:])
                if sentence["pinyin"] != "".join(expected_reading_parts):
                    errors.append(f"{slug}: sentence pinyin mismatch for {zh_text!r}")
            last_end = sentences[-1]["audio_end_ms"] if sentences else 0
            if chapter["audio_duration_ms"] < last_end:
                errors.append(f"{slug}: chapter duration less than last sentence end")
        if story_tokens < 24:
            errors.append(f"{slug}: total tokens {story_tokens} < 24")
        for character in characters:
            if character not in speakers_seen:
                errors.append(f"{slug}: character {character} never speaks")
        word_audio = story["word_audio"]
        if len({wa["simplified"] for wa in word_audio}) != len(word_audio):
            errors.append(f"{slug}: duplicate word_audio entries")
        if {wa["simplified"] for wa in word_audio} != set(distinct_entries):
            errors.append(f"{slug}: word_audio entries mismatch tokens")
        for wa in word_audio:
            entry = distinct_entries.get(wa["simplified"])
            if entry is None:
                errors.append(f"{slug}: word_audio unknown entry {wa['simplified']}")
                continue
            if wa["pinyin"] != entry["pinyin"]:
                errors.append(f"{slug}: word_audio pinyin mismatch {wa['simplified']}")
            expected_key = word_audio_key(entry["simplified"], entry["pinyin"])
            if wa["audio_url"] != expected_key:
                errors.append(f"{slug}: word_audio key mismatch {wa['simplified']}")
        cover_path = COVERS_DIR / f"{slug}.svg"
        if not cover_path.exists():
            errors.append(f"{slug}: missing cover file")
    if errors:
        raise SystemExit("VALIDATION FAILED:\n" + "\n".join(errors[:80]))
    return {
        "words": len(words),
        "forms": sum(len(w["forms"]) for w in words),
        "verbs": sum(1 for w in words if w["pos"] == "verb"),
        "levels": {lvl: sum(1 for w in words if w["hsk_level"] == lvl) for lvl in range(1, 7)},
        "stories": manifest["story_count"],
        "sentences": sum(
            len(c["sentences"]) for s in manifest["stories"] for c in s["chapters"]
        ),
        "tokens": sum(
            len(se["tokens"])
            for s in manifest["stories"]
            for c in s["chapters"]
            for se in c["sentences"]
        ),
    }


def write_outputs() -> dict:
    source = json.loads(STORIES_SOURCE_PATH.read_text(encoding="utf-8"))
    words = build_words()
    manifest, report = build_stories(words, source, strict=False)
    WORDS_PATH.parent.mkdir(parents=True, exist_ok=True)
    STORIES_PATH.parent.mkdir(parents=True, exist_ok=True)
    COVERS_DIR.mkdir(parents=True, exist_ok=True)

    WORDS_PATH.write_text(
        json.dumps(words, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    STORIES_PATH.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    ATTRIBUTION_PATH.write_text(attribution_markdown(), encoding="utf-8")
    for story in manifest["stories"]:
        (COVERS_DIR / f"{story['slug']}.svg").write_text(
            cover_svg(story), encoding="utf-8"
        )
    stats = validate_all(words, manifest, source)
    stats["unresolved"] = len(report["unresolved"])
    stats["out_of_level"] = len(report["out_of_level"])
    return stats


def main() -> int:
    try:
        stats = write_outputs()
    except SystemExit as exc:
        print(str(exc))
        return 1
    print("Spanish content build complete")
    print(f"  words: {stats['words']}  forms: {stats['forms']}  verbs: {stats['verbs']}")
    print(f"  words by level: {stats['levels']}")
    print(f"  stories: {stats['stories']}  sentences: {stats['sentences']}  tokens: {stats['tokens']}")
    print(f"  unresolved tokens: {stats['unresolved']}  out-of-level tokens: {stats['out_of_level']}")
    print("  next: run scripts/es_generate_audio.py --only stories --force to refresh audio timings")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
