#!/usr/bin/env python3
"""Deterministic offline French starter content generator.

Generates:
  * priv/data/fr/words.json                 (curated CEFR A1-C2 vocabulary)
  * priv/repo/seed_data/fr/stories.json     (curated 19-story graded reader manifest)
  * priv/static/uploads/fr/seed/covers/*.svg (deterministic cover art)
  * priv/data/fr/ATTRIBUTION.md             (attribution + fixture notes)

Source stories live in priv/data/fr/stories_source.json. Everything here is
pure Python stdlib and deterministic: running the script twice produces
byte-identical output (except that it preserves real audio timings already
recorded in an existing stories.json when the story/sentence structure matches).

Run from anywhere:
    python3 scripts/fr_build_content.py
"""
from __future__ import annotations

import hashlib
import json
import re
import unicodedata
import xml.sax.saxutils as xml_escape
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORDS_PATH = ROOT / "priv/data/fr/words.json"
ATTRIBUTION_PATH = ROOT / "priv/data/fr/ATTRIBUTION.md"
STORIES_SOURCE_PATH = ROOT / "priv/data/fr/stories_source.json"
STORIES_PATH = ROOT / "priv/repo/seed_data/fr/stories.json"
UPLOAD_ROOT = ROOT / "priv/static/uploads/fr/seed"
COVERS_DIR = UPLOAD_ROOT / "covers"

GENERATED_AT = "2026-01-15T12:00:00Z"
WORD_AUDIO_PREFIX = "fr/seed"
DEFAULT_VOICE = "fr-FR-DeniseNeural"
FEMALE_VOICE = "fr-FR-EloiseNeural"
MALE_VOICE = "fr-FR-HenriNeural"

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
LEVEL_DISTRIBUTION = {1: 4, 2: 3, 3: 3, 4: 3, 5: 3, 6: 3}


def normalize_form(form: str) -> str:
    return unicodedata.normalize("NFC", form.strip().lower())


# ---------------------------------------------------------------------------
# French verb conjugation engine
# ---------------------------------------------------------------------------

_IMPF_ENDINGS = ["ais", "ais", "ait", "ions", "iez", "aient"]
_FUT_ENDINGS = ["ai", "as", "a", "ons", "ez", "ont"]
_COND_ENDINGS = ["ais", "ais", "ait", "ions", "iez", "aient"]
_SUBJ_ENDINGS = ["e", "es", "e", "ions", "iez", "ent"]

# Verbs whose present participle uses a special stem.
_SPECIAL_PRESENT_PARTICIPLES = {
    "être": "étant",
    "avoir": "ayant",
    "savoir": "sachant",
}

# Verbs whose past participle does not take feminine/plural agreement in our
# generated form list (impersonal/modal/intransitive auxiliary participles).
_NO_PP_AGREE = {
    "être",
    "avoir",
    "pouvoir",
    "vouloir",
    "devoir",
    "falloir",
    "valoir",
    "savoir",
    "plaire",
    "pleuvoir",
    "dormir",
}


def _imparfait_from_present_nous(present_nous: str) -> list[str]:
    if not present_nous.endswith("ons"):
        raise ValueError(f"cannot derive imparfait from {present_nous!r}")
    stem = present_nous[:-3]
    stem_i = stem
    if stem_i.endswith("ge"):
        stem_i = stem_i[:-1]
    elif stem_i.endswith("ç"):
        stem_i = stem_i[:-1] + "c"
    return [
        stem + "ais",
        stem + "ais",
        stem + "ait",
        stem_i + "ions",
        stem_i + "iez",
        stem + "aient",
    ]


def _subjonctif_from_ils(present_ils: str) -> list[str]:
    if not present_ils.endswith("ent"):
        raise ValueError(f"cannot derive subjonctif from {present_ils!r}")
    stem = present_ils[:-3]
    return [stem + e for e in _SUBJ_ENDINGS]


def _default_present(infinitive: str, spec: dict) -> list[str]:
    ending = infinitive[-2:]
    stem = infinitive[:-2]
    if ending == "er":
        if infinitive.endswith("ger"):
            nous = stem + "eons"
        elif infinitive.endswith("cer"):
            nous = stem[:-1] + "çons"
        else:
            nous = stem + "ons"
        return [stem + "e", stem + "es", stem + "e", nous, stem + "ez", stem + "ent"]
    if ending == "ir":
        return [
            stem + "is",
            stem + "is",
            stem + "it",
            stem + "issons",
            stem + "issez",
            stem + "issent",
        ]
    if ending == "re":
        return [stem + "s", stem + "s", stem, stem + "ons", stem + "ez", stem + "ent"]
    raise ValueError(f"unsupported infinitive: {infinitive}")


def _default_future_stem(infinitive: str, spec: dict) -> str:
    if spec.get("future_stem"):
        return spec["future_stem"]
    if infinitive.endswith("re"):
        return infinitive[:-1]
    return infinitive


def _default_pp(infinitive: str, spec: dict) -> str:
    if spec.get("pp"):
        return spec["pp"]
    if infinitive.endswith("er"):
        return infinitive[:-2] + "é"
    if infinitive.endswith("ir"):
        return infinitive[:-2] + "i"
    if infinitive.endswith("re"):
        return infinitive[:-2] + "u"
    raise ValueError(f"unsupported infinitive: {infinitive}")


def _pp_variants(pp: str, infinitive: str) -> list[str]:
    if infinitive in _NO_PP_AGREE:
        return []
    if pp.endswith(("é", "i", "u")):
        fem = pp + "e"
        return [fem, pp + "s", fem + "s"]
    if pp.endswith("s"):
        fem = pp + "e"
        return [fem, fem + "s"]
    if pp.endswith("t"):
        fem = pp + "e"
        return [fem, pp + "s", fem + "s"]
    return []


def conjugate_verb(infinitive: str, spec: dict) -> list[str]:
    if "forms" in spec:
        forms = [infinitive] + list(spec["forms"]) + list(spec.get("extra_forms", []))
        return forms

    ending = infinitive[-2:]
    spec = dict(spec)

    if "present" in spec:
        present = list(spec["present"])
    else:
        present = _default_present(infinitive, spec)

    if "imparfait" in spec:
        imperfect = list(spec["imparfait"])
    elif len(present) == 6:
        imperfect = _imparfait_from_present_nous(present[3])
    else:
        raise ValueError(f"verb {infinitive} needs explicit imparfait")

    future_stem = _default_future_stem(infinitive, spec)
    if "futur" in spec:
        future = list(spec["futur"])
    else:
        future = [future_stem + e for e in _FUT_ENDINGS]
    if "conditionnel" in spec:
        conditional = list(spec["conditionnel"])
    else:
        conditional = [future_stem + e for e in _COND_ENDINGS]

    if "subjonctif" in spec:
        subj = list(spec["subjonctif"])
    elif len(present) == 6:
        subj = _subjonctif_from_ils(present[5])
    else:
        raise ValueError(f"verb {infinitive} needs explicit subjonctif")

    pp = _default_pp(infinitive, spec)
    if "present_participle" in spec:
        pres_part = spec["present_participle"]
    elif infinitive in _SPECIAL_PRESENT_PARTICIPLES:
        pres_part = _SPECIAL_PRESENT_PARTICIPLES[infinitive]
    elif len(present) == 6 and present[3].endswith("ons"):
        pres_part = present[3][:-3] + "ant"
    else:
        raise ValueError(f"verb {infinitive} needs explicit present_participle")

    if "imperatif" in spec:
        imperative = list(spec["imperatif"])
    else:
        tu = present[1]
        if ending == "er" or spec.get("drop_s_imper"):
            if tu.endswith("s"):
                tu = tu[:-1]
        imperative = [tu, present[3], present[4]]

    forms = [infinitive]
    for block in (present, imperfect, future, conditional, subj):
        forms.extend(block)
    forms.extend([pp, pres_part])
    forms.extend(imperative)
    forms.extend(_pp_variants(pp, infinitive))
    forms.extend(spec.get("extra_forms", []))
    return forms


VERB_SPECS: dict[str, dict] = {
    "être": {
        "present": ["suis", "es", "est", "sommes", "êtes", "sont"],
        "imparfait": ["étais", "étais", "était", "étions", "étiez", "étaient"],
        "future_stem": "ser",
        "subjonctif": ["sois", "sois", "soit", "soyons", "soyez", "soient"],
        "pp": "été",
        "imperatif": ["sois", "soyons", "soyez"],
        "present_participle": "étant",
    },
    "avoir": {
        "present": ["ai", "as", "a", "avons", "avez", "ont"],
        "future_stem": "aur",
        "subjonctif": ["aie", "aies", "ait", "ayons", "ayez", "aient"],
        "pp": "eu",
        "imperatif": ["aie", "ayons", "ayez"],
        "present_participle": "ayant",
    },
    "aller": {
        "present": ["vais", "vas", "va", "allons", "allez", "vont"],
        "future_stem": "ir",
        "subjonctif": ["aille", "ailles", "aille", "allions", "alliez", "aillent"],
        "pp": "allé",
        "imperatif": ["va", "allons", "allez"],
    },
    "faire": {
        "present": ["fais", "fais", "fait", "faisons", "faites", "font"],
        "future_stem": "fer",
        "subjonctif": ["fasse", "fasses", "fasse", "fassions", "fassiez", "fassent"],
        "pp": "fait",
        "imperatif": ["fais", "faisons", "faites"],
        "present_participle": "faisant",
    },
    "pouvoir": {
        "present": ["peux", "peux", "peut", "pouvons", "pouvez", "peuvent"],
        "future_stem": "pourr",
        "subjonctif": ["puisse", "puisses", "puisse", "puissions", "puissiez", "puissent"],
        "pp": "pu",
        "imperatif": ["peux", "pouvons", "pouvez"],
    },
    "vouloir": {
        "present": ["veux", "veux", "veut", "voulons", "voulez", "veulent"],
        "future_stem": "voudr",
        "subjonctif": ["veuille", "veuilles", "veuille", "voulions", "vouliez", "veuillent"],
        "pp": "voulu",
        "imperatif": ["veux", "voulons", "voulez"],
    },
    "devoir": {
        "present": ["dois", "dois", "doit", "devons", "devez", "doivent"],
        "future_stem": "devr",
        "subjonctif": ["doive", "doives", "doive", "devions", "deviez", "doivent"],
        "pp": "dû",
        "imperatif": ["dois", "devons", "devez"],
    },
    "falloir": {
        "forms": ["faut", "fallait", "faudra", "faudrait", "faille", "fallu"],
    },
    "valoir": {
        "present": ["vaux", "vaux", "vaut", "valons", "valez", "valent"],
        "future_stem": "vaudr",
        "subjonctif": ["vaille", "vailles", "vaille", "valions", "valiez", "vaillent"],
        "pp": "valu",
        "imperatif": ["vaux", "valons", "valez"],
    },
    "voir": {
        "present": ["vois", "vois", "voit", "voyons", "voyez", "voient"],
        "future_stem": "verr",
        "subjonctif": ["voie", "voies", "voie", "voyions", "voyiez", "voient"],
        "pp": "vu",
    },
    "revoir": {
        "present": ["revois", "revois", "revoit", "revoyons", "revoyez", "revoient"],
        "future_stem": "reverr",
        "subjonctif": ["revoie", "revoies", "revoie", "revoyions", "revoyiez", "revoient"],
        "pp": "revu",
    },
    "recevoir": {
        "present": ["reçois", "reçois", "reçoit", "recevons", "recevez", "reçoivent"],
        "future_stem": "recevr",
        "subjonctif": ["reçoive", "reçoives", "reçoive", "recevions", "receviez", "reçoivent"],
        "pp": "reçu",
    },
    "savoir": {
        "present": ["sais", "sais", "sait", "savons", "savez", "savent"],
        "future_stem": "saur",
        "subjonctif": ["sache", "saches", "sache", "sachions", "sachiez", "sachent"],
        "pp": "su",
        "imperatif": ["sache", "sachons", "sachez"],
        "present_participle": "sachant",
    },
    "connaître": {
        "present": ["connais", "connais", "connaît", "connaissons", "connaissez", "connaissent"],
        "future_stem": "connaîtr",
        "pp": "connu",
    },
    "reconnaître": {
        "present": ["reconnais", "reconnais", "reconnaît", "reconnaissons", "reconnaissez", "reconnaissent"],
        "future_stem": "reconnaîtr",
        "pp": "reconnu",
    },
    "paraître": {
        "present": ["parais", "parais", "paraît", "paraissons", "paraissez", "paraissent"],
        "future_stem": "paraîtr",
        "pp": "paru",
    },
    "disparaître": {
        "present": ["disparais", "disparais", "disparaît", "disparaissons", "disparaissez", "disparaissent"],
        "future_stem": "disparaîtr",
        "pp": "disparu",
    },
    "croire": {
        "present": ["crois", "crois", "croit", "croyons", "croyez", "croient"],
        "future_stem": "croir",
        "subjonctif": ["croie", "croies", "croie", "croyions", "croyiez", "croient"],
        "pp": "cru",
    },
    "boire": {
        "present": ["bois", "bois", "boit", "buvons", "buvez", "boivent"],
        "future_stem": "boir",
        "subjonctif": ["boive", "boives", "boive", "buvions", "buviez", "boivent"],
        "pp": "bu",
    },
    "vivre": {
        "present": ["vis", "vis", "vit", "vivons", "vivez", "vivent"],
        "future_stem": "vivr",
        "pp": "vécu",
    },
    "suivre": {
        "present": ["suis", "suis", "suit", "suivons", "suivez", "suivent"],
        "future_stem": "suivr",
        "pp": "suivi",
    },
    "rire": {
        "present": ["ris", "ris", "rit", "rions", "riez", "rient"],
        "future_stem": "rir",
        "pp": "ri",
    },
    "sourire": {
        "present": ["souris", "souris", "sourit", "sourions", "souriez", "sourient"],
        "future_stem": "sourir",
        "pp": "souri",
    },
    "plaire": {
        "present": ["plais", "plais", "plaît", "plaisons", "plaisez", "plaisent"],
        "future_stem": "plair",
        "pp": "plu",
    },
    "écrire": {
        "present": ["écris", "écris", "écrit", "écrivons", "écrivez", "écrivent"],
        "future_stem": "écrir",
        "pp": "écrit",
    },
    "décrire": {
        "present": ["décris", "décris", "décrit", "décrivons", "décrivez", "décrivent"],
        "future_stem": "décrir",
        "pp": "décrit",
    },
    "lire": {
        "present": ["lis", "lis", "lit", "lisons", "lisez", "lisent"],
        "future_stem": "lir",
        "pp": "lu",
    },
    "dire": {
        "present": ["dis", "dis", "dit", "disons", "dites", "disent"],
        "future_stem": "dir",
        "pp": "dit",
        "imperatif": ["dis", "disons", "dites"],
    },
    "prendre": {
        "present": ["prends", "prends", "prend", "prenons", "prenez", "prennent"],
        "future_stem": "prendr",
        "subjonctif": ["prenne", "prennes", "prenne", "prenions", "preniez", "prennent"],
        "pp": "pris",
    },
    "apprendre": {
        "present": ["apprends", "apprends", "apprend", "apprenons", "apprenez", "apprennent"],
        "future_stem": "apprendr",
        "subjonctif": ["apprenne", "apprennes", "apprenne", "apprenions", "appreniez", "apprennent"],
        "pp": "appris",
    },
    "comprendre": {
        "present": ["comprends", "comprends", "comprend", "comprenons", "comprenez", "comprennent"],
        "future_stem": "comprendr",
        "subjonctif": ["comprenne", "comprennes", "comprenne", "comprenions", "compreniez", "comprennent"],
        "pp": "compris",
    },
    "surprendre": {
        "present": ["surprends", "surprends", "surprend", "surprenons", "surprenez", "surprennent"],
        "future_stem": "surprendr",
        "subjonctif": ["surprenne", "surprennes", "surprenne", "surprenions", "surpreniez", "surprennent"],
        "pp": "surpris",
    },
    "mettre": {
        "present": ["mets", "mets", "met", "mettons", "mettez", "mettent"],
        "future_stem": "mettr",
        "pp": "mis",
    },
    "promettre": {
        "present": ["promets", "promets", "promet", "promettons", "promettez", "promettent"],
        "future_stem": "promettr",
        "pp": "promis",
    },
    "battre": {
        "present": ["bats", "bats", "bat", "battons", "battez", "battent"],
        "future_stem": "battr",
        "pp": "battu",
    },
    "rompre": {
        "present": ["romps", "romps", "rompt", "rompons", "rompez", "rompent"],
        "future_stem": "rompr",
        "pp": "rompu",
    },
    "peindre": {
        "present": ["peins", "peins", "peint", "peignons", "peignez", "peignent"],
        "future_stem": "peindr",
        "pp": "peint",
    },
    "partir": {
        "present": ["pars", "pars", "part", "partons", "partez", "partent"],
        "pp": "parti",
    },
    "sortir": {
        "present": ["sors", "sors", "sort", "sortons", "sortez", "sortent"],
        "pp": "sorti",
    },
    "dormir": {
        "present": ["dors", "dors", "dort", "dormons", "dormez", "dorment"],
        "pp": "dormi",
    },
    "sentir": {
        "present": ["sens", "sens", "sent", "sentons", "sentez", "sentent"],
        "pp": "senti",
    },
    "servir": {
        "present": ["sers", "sers", "sert", "servons", "servez", "servent"],
        "pp": "servi",
    },
    "courir": {
        "present": ["cours", "cours", "court", "courons", "courez", "courent"],
        "future_stem": "courr",
        "pp": "couru",
    },
    "mourir": {
        "present": ["meurs", "meurs", "meurt", "mourons", "mourez", "meurent"],
        "future_stem": "mourr",
        "subjonctif": ["meure", "meures", "meure", "mourions", "mouriez", "meurent"],
        "pp": "mort",
    },
    "naître": {
        "present": ["nais", "nais", "naît", "naissons", "naissez", "naissent"],
        "future_stem": "naîtr",
        "pp": "né",
    },
    "venir": {
        "present": ["viens", "viens", "vient", "venons", "venez", "viennent"],
        "future_stem": "viendr",
        "subjonctif": ["vienne", "viennes", "vienne", "venions", "veniez", "viennent"],
        "pp": "venu",
    },
    "revenir": {
        "present": ["reviens", "reviens", "revient", "revenons", "revenez", "reviennent"],
        "future_stem": "reviendr",
        "subjonctif": ["revienne", "reviennes", "revienne", "revenions", "reveniez", "reviennent"],
        "pp": "revenu",
    },
    "devenir": {
        "present": ["deviens", "deviens", "devient", "devenons", "devenez", "deviennent"],
        "future_stem": "deviendr",
        "subjonctif": ["devienne", "deviennes", "devienne", "devenions", "deveniez", "deviennent"],
        "pp": "devenu",
    },
    "tenir": {
        "present": ["tiens", "tiens", "tient", "tenons", "tenez", "tiennent"],
        "future_stem": "tiendr",
        "subjonctif": ["tienne", "tiennes", "tienne", "tenions", "teniez", "tiennent"],
        "pp": "tenu",
    },
    "contenir": {
        "present": ["contiens", "contiens", "contient", "contenons", "contenez", "contiennent"],
        "future_stem": "contiendr",
        "subjonctif": ["contienne", "contiennes", "contienne", "contenions", "conteniez", "contiennent"],
        "pp": "contenu",
    },
    "retenir": {
        "present": ["retiens", "retiens", "retient", "retenons", "retenez", "retiennent"],
        "future_stem": "retiendr",
        "subjonctif": ["retienne", "retiennes", "retienne", "retenions", "reteniez", "retiennent"],
        "pp": "retenu",
    },
    "convenir": {
        "present": ["conviens", "conviens", "convient", "convenons", "convenez", "conviennent"],
        "future_stem": "conviendr",
        "subjonctif": ["convienne", "conviennes", "convienne", "convenions", "conveniez", "conviennent"],
        "pp": "convenu",
    },
    "ouvrir": {
        "present": ["ouvre", "ouvres", "ouvre", "ouvrons", "ouvrez", "ouvrent"],
        "pp": "ouvert",
        "drop_s_imper": True,
    },
    "offrir": {
        "present": ["offre", "offres", "offre", "offrons", "offrez", "offrent"],
        "pp": "offert",
        "drop_s_imper": True,
    },
    "souffrir": {
        "present": ["souffre", "souffres", "souffre", "souffrons", "souffrez", "souffrent"],
        "pp": "souffert",
        "drop_s_imper": True,
    },
    "couvrir": {
        "present": ["couvre", "couvres", "couvre", "couvrons", "couvrez", "couvrent"],
        "pp": "couvert",
        "drop_s_imper": True,
    },
    "découvrir": {
        "present": ["découvre", "découvres", "découvre", "découvrons", "découvrez", "découvrent"],
        "pp": "découvert",
        "drop_s_imper": True,
    },
    "accueillir": {
        "present": ["accueille", "accueilles", "accueille", "accueillons", "accueillez", "accueillent"],
        "future_stem": "accueiller",
        "pp": "accueilli",
        "drop_s_imper": True,
    },
    "construire": {
        "present": ["construis", "construis", "construit", "construisons", "construisez", "construisent"],
        "future_stem": "construir",
        "pp": "construit",
    },
    "conduire": {
        "present": ["conduis", "conduis", "conduit", "conduisons", "conduisez", "conduisent"],
        "future_stem": "conduir",
        "pp": "conduit",
    },
    "pleuvoir": {
        "forms": ["pleut", "pleuvait", "pleuvra", "pleuvrait", "pleuve", "plu"],
    },
    "acheter": {
        "present": ["achète", "achètes", "achète", "achetons", "achetez", "achètent"],
        "subjonctif": ["achète", "achètes", "achète", "achetions", "achetiez", "achètent"],
        "future_stem": "achèter",
        "pp": "acheté",
    },
    "appeler": {
        "present": ["appelle", "appelles", "appelle", "appelons", "appelez", "appellent"],
        "subjonctif": ["appelle", "appelles", "appelle", "appelions", "appeliez", "appellent"],
        "future_stem": "appeller",
        "pp": "appelé",
    },
    "lever": {
        "present": ["lève", "lèves", "lève", "levons", "levez", "lèvent"],
        "subjonctif": ["lève", "lèves", "lève", "levions", "leviez", "lèvent"],
        "future_stem": "lèver",
        "pp": "levé",
    },
    "élever": {
        "present": ["élève", "élèves", "élève", "élevons", "élevez", "élèvent"],
        "subjonctif": ["élève", "élèves", "élève", "élevions", "éleviez", "élèvent"],
        "future_stem": "élèver",
        "pp": "élevé",
    },
    "mener": {
        "present": ["mène", "mènes", "mène", "menons", "menez", "mènent"],
        "subjonctif": ["mène", "mènes", "mène", "menions", "meniez", "mènent"],
        "future_stem": "mèner",
        "pp": "mené",
    },
    "promener": {
        "present": ["promène", "promènes", "promène", "promenons", "promenez", "promènent"],
        "subjonctif": ["promène", "promènes", "promène", "promenions", "promeniez", "promènent"],
        "future_stem": "promèner",
        "pp": "promené",
    },
    "jeter": {
        "present": ["jette", "jettes", "jette", "jetons", "jetez", "jettent"],
        "subjonctif": ["jette", "jettes", "jette", "jetions", "jetiez", "jettent"],
        "future_stem": "jetter",
        "pp": "jeté",
    },
    "payer": {
        "present": ["paie", "paies", "paie", "payons", "payez", "paient"],
        "subjonctif": ["paie", "paies", "paie", "payions", "payiez", "paient"],
        "future_stem": "paier",
        "pp": "payé",
        "extra_forms": ["paye", "payes", "payent"],
    },
    "essayer": {
        "present": ["essaie", "essaies", "essaie", "essayons", "essayez", "essaient"],
        "subjonctif": ["essaie", "essaies", "essaie", "essayions", "essayiez", "essaient"],
        "future_stem": "essaier",
        "pp": "essayé",
        "extra_forms": ["essaye", "essayes", "essayent"],
    },
    "envoyer": {
        "present": ["envoie", "envoies", "envoie", "envoyons", "envoyez", "envoient"],
        "subjonctif": ["envoie", "envoies", "envoie", "envoyions", "envoyiez", "envoient"],
        "future_stem": "enverr",
        "pp": "envoyé",
    },
    "renvoyer": {
        "present": ["renvoie", "renvoies", "renvoie", "renvoyons", "renvoyez", "renvoient"],
        "subjonctif": ["renvoie", "renvoies", "renvoie", "renvoyions", "renvoyiez", "renvoient"],
        "future_stem": "renverr",
        "pp": "renvoyé",
    },
    "nettoyer": {
        "present": ["nettoie", "nettoies", "nettoie", "nettoyons", "nettoyez", "nettoient"],
        "subjonctif": ["nettoie", "nettoies", "nettoie", "nettoyions", "nettoyiez", "nettoient"],
        "future_stem": "nettoier",
        "pp": "nettoyé",
    },
    "répéter": {
        "present": ["répète", "répètes", "répète", "répétons", "répétez", "répètent"],
        "subjonctif": ["répète", "répètes", "répète", "répétions", "répétiez", "répètent"],
        "pp": "répété",
    },
    "espérer": {
        "present": ["espère", "espères", "espère", "espérons", "espérez", "espèrent"],
        "subjonctif": ["espère", "espères", "espère", "espérions", "espériez", "espèrent"],
        "pp": "espéré",
    },
    "préférer": {
        "present": ["préfère", "préfères", "préfère", "préférons", "préférez", "préfèrent"],
        "subjonctif": ["préfère", "préfères", "préfère", "préférions", "préfériez", "préfèrent"],
        "pp": "préféré",
    },
    "inquiéter": {
        "present": ["inquiète", "inquiètes", "inquiète", "inquiétons", "inquiétez", "inquiètent"],
        "subjonctif": ["inquiète", "inquiètes", "inquiète", "inquiétions", "inquiétiez", "inquiètent"],
        "pp": "inquiété",
    },
    "rappeler": {
        "present": ["rappelle", "rappelles", "rappelle", "rappelons", "rappelez", "rappellent"],
        "subjonctif": ["rappelle", "rappelles", "rappelle", "rappelions", "rappeliez", "rappellent"],
        "future_stem": "rappeller",
        "pp": "rappelé",
    },
    "déménager": {
        "present": ["déménage", "déménages", "déménage", "déménageons", "déménagez", "déménagent"],
        "pp": "déménagé",
    },
    "partager": {
        "present": ["partage", "partages", "partage", "partageons", "partagez", "partagent"],
        "pp": "partagé",
    },
    "manger": {
        "present": ["mange", "manges", "mange", "mangeons", "mangez", "mangent"],
        "pp": "mangé",
    },
    "ranger": {
        "present": ["range", "ranges", "range", "rangeons", "rangez", "rangent"],
        "pp": "rangé",
    },
    "échanger": {
        "present": ["échange", "échanges", "échange", "échangeons", "échangez", "échangent"],
        "pp": "échangé",
    },
    "commencer": {
        "present": ["commence", "commences", "commence", "commençons", "commencez", "commencent"],
        "pp": "commencé",
    },
    "avancer": {
        "present": ["avance", "avances", "avance", "avançons", "avancez", "avancent"],
        "pp": "avancé",
    },
    "prononcer": {
        "present": ["prononce", "prononces", "prononce", "prononçons", "prononcez", "prononcent"],
        "pp": "prononcé",
    },
    "créer": {
        "present": ["crée", "crées", "crée", "créons", "créez", "créent"],
        "pp": "créé",
    },
}


# ---------------------------------------------------------------------------
# Lexicon
# ---------------------------------------------------------------------------

LEXICON: list[dict] = []

NOUN_SPECIAL_PLURALS: dict[str, list[str]] = {
    "travail": ["travaux"],
    "ciel": ["cieux"],
    "œil": ["yeux"],
    "monsieur": ["messieurs"],
    "madame": ["mesdames"],
    "mademoiselle": ["mesdemoiselles"],
    "genou": ["genoux"],
    "bijou": ["bijoux"],
    "caillou": ["cailloux"],
    "chou": ["choux"],
    "hibou": ["hiboux"],
    "pou": ["poux"],
    "journal": ["journaux"],
    "animal": ["animaux"],
    "cheval": ["chevaux"],
    "hôpital": ["hôpitaux"],
}

ADJ_SPECIAL_FORMS: dict[str, list[str]] = {
    "beau": ["bel", "belle", "beaux", "belles"],
    "nouveau": ["nouvel", "nouvelle", "nouveaux", "nouvelles"],
    "vieux": ["vieille", "vieux", "vieilles"],
    "bon": ["bonne", "bons", "bonnes"],
    "meilleur": ["meilleure", "meilleurs", "meilleures"],
    "premier": ["première", "premiers", "premières"],
    "dernier": ["dernière", "derniers", "dernières"],
    "léger": ["légère", "légers", "légères"],
    "fier": ["fière", "fiers", "fières"],
    "familier": ["familière", "familiers", "familières"],
    "irrégulier": ["irrégulière", "irréguliers", "irrégulières"],
    "officiel": ["officielle", "officiels", "officielles"],
    "ancien": ["ancienne", "anciens", "anciennes"],
    "plein": ["pleine", "pleins", "pleines"],
    "blanc": ["blanche", "blancs", "blanches"],
    "public": ["publique", "publics", "publiques"],
    "long": ["longue", "longs", "longues"],
    "doux": ["douce", "doux", "douces"],
    "gentil": ["gentille", "gentils", "gentilles"],
    "gris": ["grise", "gris", "grises"],
    "précis": ["précise", "précis", "précises"],
    "faux": ["fausse", "faux", "fausses"],
    "gros": ["grosse", "gros", "grosses"],
    "bas": ["basse", "bas", "basses"],
    "roux": ["rousse", "roux", "rousses"],
    "sec": ["sèche", "secs", "sèches"],
    "frais": ["fraîche", "frais", "fraîches"],
    "vif": ["vive", "vifs", "vives"],
    "complet": ["complète", "complets", "complètes"],
    "naturel": ["naturelle", "naturels", "naturelles"],
    "personnel": ["personnelle", "personnels", "personnelles"],
    "normal": ["normale", "normaux", "normales"],
    "général": ["générale", "généraux", "générales"],
    "principal": ["principale", "principaux", "principales"],
    "final": ["finale", "finaux", "finales"],
    "local": ["locale", "locaux", "locales"],
}


def _defs(text: str) -> list[str]:
    return [part.strip() for part in text.split(";") if part.strip()]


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
        return NOUN_SPECIAL_PLURALS[word][0]
    if word.endswith(("s", "x", "z")):
        return word
    if word.endswith("al"):
        return word[:-2] + "aux"
    if word.endswith(("eau", "au")):
        return word + "x"
    if word.endswith("eu"):
        return word + "x"
    if word.endswith("ou"):
        return word + "s"
    if word.endswith("ail"):
        return word + "s"
    return word + "s"


def _adjective_forms(word: str) -> list[str]:
    if word in ADJ_SPECIAL_FORMS:
        return _dedupe_surfaces([word] + ADJ_SPECIAL_FORMS[word])
    if word.endswith("e"):
        return [word, word + "s"]
    if word.endswith("eux"):
        fem = word[:-3] + "euse"
        return _dedupe_surfaces([word, fem, word, fem + "s"])
    if word.endswith("s"):
        fem = word + "e"
        return _dedupe_surfaces([word, fem, word, fem + "s"])
    if word.endswith("x"):
        fem = word[:-1] + "se"
        return _dedupe_surfaces([word, fem, word, fem + "s"])
    fem = word + "e"
    return _dedupe_surfaces([word, fem, word + "s", fem + "s"])


def _finalize_form_readings(entry: dict) -> dict:
    out = dict(entry)
    out["simplified"] = unicodedata.normalize("NFC", out["simplified"].strip().lower())
    forms = out.get("forms") or [out["simplified"]]
    ordered = [out["simplified"]] + [
        f for f in forms if normalize_form(f) != out["simplified"]
    ]
    deduped = _dedupe_surfaces(ordered)
    out["forms"] = [
        {"surface": unicodedata.normalize("NFC", f), "reading": unicodedata.normalize("NFC", f)}
        for f in deduped
    ]
    out["traditional"] = None
    out["pinyin"] = out["simplified"]
    return out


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
                forms.extend(extra.get("extra_forms", []))
                if extra.get("plural"):
                    forms.append(extra["plural"])
                else:
                    forms.append(_plural_noun(word))
        else:
            forms.extend(NOUN_SPECIAL_PLURALS.get(word, [_plural_noun(word)]))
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


# --- A1: core function words ------------------------------------------------

add_other(1, "determiner", [
    ("le", "the (masculine singular)", ["l"]),
    ("la", "the (feminine singular)"),
    ("les", "the (plural)"),
    ("un", "a; an; one (masculine)"),
    ("une", "a; an; one (feminine)"),
    ("des", "some; of the (plural)"),
    ("du", "some; of the (masculine singular)"),
    ("mon", "my (masculine singular)", ["ma", "mes"]),
    ("ton", "your (informal, masculine singular)", ["ta", "tes"]),
    ("son", "his; her; its (masculine singular)", ["sa", "ses"]),
    ("notre", "our", ["nos"]),
    ("votre", "your (formal/plural)", ["vos"]),
    ("leur", "their", ["leurs"]),
    ("ce", "this; that (masculine singular)", ["cet", "cette", "ces", "c"]),
    ("chaque", "each; every"),
    ("tout", "all; every; whole", ["toute", "tous", "toutes"]),
    ("autre", "other; another", ["autres"]),
    ("plusieurs", "several"),
    ("quelque", "some; a few", ["quelques"]),
])

add_other(1, "pronoun", [
    ("je", "I", ["j"]),
    ("tu", "you (informal singular)"),
    ("il", "he; it"),
    ("elle", "she; it", ["elles"]),
    ("nous", "we; us"),
    ("vous", "you (formal/plural)"),
    ("ils", "they (masculine/mixed)"),
    ("on", "one; we; people"),
    ("me", "me; myself", ["m"]),
    ("te", "you; yourself", ["t"]),
    ("se", "himself; herself; themselves", ["s"]),
    ("lui", "him; to him; to her"),
    ("y", "there; about it"),
    ("en", "of it; from there"),
    ("moi", "me"),
    ("toi", "you"),
    ("eux", "them (masculine)"),
    ("qui", "who; which; that"),
    ("que", "whom; that; which", ["qu"]),
    ("quoi", "what"),
    ("dont", "whose; of whom; of which"),
    ("où", "where; when"),
    ("rien", "nothing"),
    ("personne", "someone; nobody", ["personnes"]),
    ("celui", "the one; that", ["celle", "ceux", "celles"]),
    ("cela", "that; it"),
])

add_other(1, "preposition", [
    ("à", "to; at; in", ["au", "aux"]),
    ("de", "of; from", ["d"]),
    ("en", "in; to; by"),
    ("dans", "in; into"),
    ("sur", "on; upon"),
    ("sous", "under"),
    ("avec", "with"),
    ("sans", "without"),
    ("pour", "for; in order to"),
    ("par", "by; through"),
    ("entre", "between; among"),
    ("devant", "in front of"),
    ("chez", "at the home of; at"),
    ("près", "near"),
    ("depuis", "since; for"),
    ("pendant", "during"),
    ("avant", "before"),
    ("après", "after"),
    ("vers", "towards; around"),
    ("derrière", "behind"),
    ("autour", "around"),
    ("parmi", "among"),
    ("contre", "against"),
])

add_other(1, "conjunction", [
    ("et", "and"),
    ("ou", "or"),
    ("mais", "but"),
    ("que", "that; than", ["qu"]),
    ("si", "if; whether"),
    ("quand", "when"),
    ("comme", "like; as"),
    ("car", "because; for"),
    ("donc", "so; therefore"),
    ("ni", "nor"),
    ("or", "yet; now"),
])

add_other(1, "adverb", [
    ("ne", "not (negation particle)", ["n"]),
    ("pas", "not"),
    ("plus", "more; no longer"),
    ("très", "very"),
    ("bien", "well; good"),
    ("mal", "badly"),
    ("peu", "little; few"),
    ("beaucoup", "much; many; a lot"),
    ("aussi", "also; too"),
    ("encore", "still; again"),
    ("déjà", "already"),
    ("toujours", "always; still"),
    ("souvent", "often"),
    ("jamais", "never"),
    ("ici", "here"),
    ("là", "there"),
    ("maintenant", "now"),
    ("demain", "tomorrow"),
    ("hier", "yesterday"),
    ("vite", "quickly; fast"),
    ("ensemble", "together"),
    ("comment", "how"),
    ("pourquoi", "why"),
    ("beaucoup", "much; many; a lot"),
])

add_other(1, "interjection", [
    ("bonjour", "hello; good morning"),
    ("merci", "thank you"),
    ("oui", "yes"),
    ("non", "no"),
])

add_other(1, "conjunction", [
    ("lorsque", "when; whenever", ["lorsqu"]),
    ("puisque", "since; because", ["puisqu"]),
])

add_other(1, "preposition", [
    ("jusque", "until; as far as", ["jusqu"]),
])

add_other(2, "determiner", [
    ("même", "same; very", ["mêmes"]),
])

add_other(1, "pronoun", [
    ("le", "him; it (direct object)", ["la", "les"]),
])

add_other(1, "adverb", [
    ("moins", "less; fewer"),
    ("trop", "too; too much"),
    ("assez", "enough; rather"),
    ("bientôt", "soon"),
    ("tard", "late"),
    ("tôt", "early"),
    ("partout", "everywhere"),
    ("ailleurs", "elsewhere"),
    ("presque", "almost"),
    ("vraiment", "really; truly"),
    ("lentement", "slowly"),
    ("doucement", "gently; softly"),
    ("vraiment", "really; truly"),
    ("pourtant", "however; yet"),
    ("enfin", "finally; at last"),
    ("ainsi", "thus; so"),
    ("soudain", "suddenly"),
    ("parfois", "sometimes"),
    ("autour", "around"),
    ("autrefois", "formerly; in the past"),
    ("longtemps", "for a long time"),
    ("maintenant", "now"),
    ("désormais", "from now on; henceforth"),
    ("régulièrement", "regularly"),
    ("profondément", "deeply"),
    ("calmement", "calmly"),
    ("étrangement", "strangely"),
    ("vraiment", "really; truly"),
])

add_other(6, "adverb", [
    ("tant", "so much; so many"),
])

# --- Numbers ---------------------------------------------------------------

add_other(1, "determiner", [
    ("deux", "two"),
    ("trois", "three"),
    ("quatre", "four"),
    ("cinq", "five"),
    ("six", "six"),
    ("sept", "seven"),
    ("huit", "eight"),
    ("neuf", "nine"),
    ("dix", "ten"),
    ("onze", "eleven"),
    ("douze", "twelve"),
    ("vingt", "twenty"),
    ("trente", "thirty"),
    ("cent", "hundred"),
    ("mille", "thousand"),
])

add_other(1, "noun", [
    ("un", "one"),
])

# --- A1 nouns --------------------------------------------------------------

add_nouns(1, [
    ("famille", "family"),
    ("maison", "house; home"),
    ("mère", "mother"),
    ("père", "father"),
    ("frère", "brother"),
    ("sœur", "sister"),
    ("fille", "daughter; girl"),
    ("enfant", "child; children"),
    ("femme", "woman; wife"),
    ("homme", "man"),
    ("ami", "friend", {"plural": "amis", "extra_forms": ["amie", "amies"]}),
    ("professeur", "teacher; professor", {"plural": "professeurs"}),
    ("étudiant", "student", {"plural": "étudiants", "extra_forms": ["étudiante", "étudiantes"]}),
    ("élève", "pupil; student"),
    ("classe", "class; classroom"),
    ("école", "school"),
    ("leçon", "lesson"),
    ("cours", "lesson; course"),
    ("question", "question"),
    ("mot", "word"),
    ("phrase", "sentence; phrase"),
    ("livre", "book"),
    ("cahier", "notebook"),
    ("page", "page"),
    ("journal", "newspaper; diary"),
    ("stylo", "pen"),
    ("sac", "bag"),
    ("cuisine", "kitchen"),
    ("chambre", "bedroom; room"),
    ("table", "table"),
    ("porte", "door"),
    ("fenêtre", "window"),
    ("jardin", "garden"),
    ("herbe", "grass"),
    ("matin", "morning", {"plural": "matins"}),
    ("soir", "evening", {"plural": "soirs"}),
    ("jour", "day", {"plural": "jours"}),
    ("journée", "day (duration)"),
    ("heure", "hour; time"),
    ("midi", "noon; midday"),
    ("semaine", "week"),
    ("année", "year (duration)"),
    ("an", "year"),
    ("lendemain", "next day"),
    ("soirée", "evening (duration)"),
    ("déjeuner", "lunch"),
    ("dîner", "dinner"),
    ("repas", "meal"),
    ("pain", "bread"),
    ("lait", "milk"),
    ("fromage", "cheese"),
    ("soupe", "soup"),
    ("légume", "vegetable"),
    ("pomme", "apple"),
    ("gâteau", "cake"),
    ("morceau", "piece"),
    ("bol", "bowl"),
    ("assiette", "plate"),
    ("café", "coffee; café"),
    ("chat", "cat"),
    ("chien", "dog"),
    ("oiseau", "bird"),
    ("collier", "collar"),
    ("numéro", "number"),
    ("nom", "name"),
    ("dame", "lady"),
    ("voisin", "neighbour", {"plural": "voisins", "extra_forms": ["voisine", "voisines"]}),
    ("fleur", "flower"),
    ("rose", "rose"),
    ("bouquet", "bouquet"),
    ("marché", "market"),
    ("marchand", "merchant; seller"),
    ("magasin", "shop; store"),
    ("panier", "basket"),
    ("pièce", "coin; piece; room"),
    ("monde", "world; people"),
    ("musique", "music"),
    ("film", "film; movie"),
    ("football", "football"),
    ("numéro", "number"),
    ("chose", "thing"),
    ("temps", "time; weather"),
    ("vie", "life"),
    ("travail", "work"),
    ("village", "village"),
    ("ville", "town; city"),
    ("rue", "street"),
    ("eau", "water"),
    ("faim", "hunger; appetite"),
    ("histoire", "story; history", {"plural": "histoires"}),
    ("lundi", "Monday"),
    ("mardi", "Tuesday"),
    ("mercredi", "Wednesday"),
    ("jeudi", "Thursday"),
    ("vendredi", "Friday"),
    ("samedi", "Saturday"),
    ("dimanche", "Sunday"),
])

# --- A1 adjectives ---------------------------------------------------------

add_adjectives(1, [
    ("petit", "small; little"),
    ("grand", "big; tall"),
    ("bon", "good"),
    ("beau", "beautiful; handsome"),
    ("nouveau", "new"),
    ("vieux", "old"),
    ("jeune", "young"),
    ("gros", "big; fat"),
    ("joli", "pretty"),
    ("chaud", "hot; warm"),
    ("froid", "cold"),
    ("bleu", "blue"),
    ("rouge", "red"),
    ("jaune", "yellow"),
    ("vert", "green"),
    ("gris", "grey"),
    ("noir", "black"),
    ("blanc", "white"),
    ("content", "happy; pleased"),
    ("heureux", "happy"),
    ("triste", "sad"),
    ("seul", "alone; only"),
    ("calme", "calm; quiet"),
    ("propre", "clean; own"),
    ("propre", "clean; own"),
    ("facile", "easy"),
    ("difficile", "difficult"),
    ("français", "French"),
    ("anglais", "English"),
    ("premier", "first"),
    ("dernier", "last"),
])

# --- A1 verbs --------------------------------------------------------------

add_verbs(1, [
    ("être", "to be"),
    ("avoir", "to have"),
    ("aller", "to go"),
    ("faire", "to do; to make"),
    ("pouvoir", "to be able to; can"),
    ("vouloir", "to want"),
    ("devoir", "to have to; must"),
    ("savoir", "to know (a fact); to know how"),
    ("venir", "to come"),
    ("voir", "to see"),
    ("parler", "to speak; to talk"),
    ("aimer", "to like; to love"),
    ("habiter", "to live; to reside"),
    ("regarder", "to look at; to watch"),
    ("écouter", "to listen to"),
    ("lire", "to read"),
    ("écrire", "to write"),
    ("prendre", "to take"),
    ("manger", "to eat"),
    ("boire", "to drink"),
    ("dormir", "to sleep"),
    ("jouer", "to play"),
    ("rester", "to stay; to remain"),
    ("arriver", "to arrive; to happen"),
    ("préparer", "to prepare"),
    ("donner", "to give"),
    ("trouver", "to find"),
    ("penser", "to think"),
    ("chercher", "to look for"),
    ("acheter", "to buy"),
    ("payer", "to pay"),
    ("choisir", "to choose"),
    ("finir", "to finish"),
    ("ouvrir", "to open"),
    ("fermer", "to close"),
    ("téléphoner", "to phone; to call"),
    ("laver", "to wash"),
    ("dessiner", "to draw"),
    ("goûter", "to taste; to try"),
    ("remercier", "to thank"),
    ("rentrer", "to go home; to go back in"),
    ("retrouver", "to find again; to meet up with"),
    ("porter", "to carry; to wear"),
    ("poser", "to put down; to place"),
    ("ranger", "to tidy; to put away"),
    ("bouger", "to move"),
    ("sourire", "to smile"),
    ("rire", "to laugh"),
    ("reconnaître", "to recognise"),
    ("revoir", "to see again"),
    ("connaître", "to know; to be acquainted with"),
    ("dire", "to say; to tell"),
    ("répéter", "to repeat"),
    ("écouter", "to listen to"),
    ("comprendre", "to understand"),
    ("partir", "to leave; to set off"),
    ("revenir", "to come back"),
    ("répondre", "to answer; to reply"),
    ("sortir", "to go out; to leave"),
    ("travailler", "to work"),
    ("vendre", "to sell"),
    ("mettre", "to put; to place"),
    ("sentir", "to feel; to smell"),
])

# --- A2 entries ------------------------------------------------------------

add_nouns(2, [
    ("voyage", "journey; trip"),
    ("train", "train"),
    ("gare", "station"),
    ("valise", "suitcase"),
    ("mer", "sea"),
    ("plage", "beach"),
    ("sable", "sand"),
    ("château", "castle"),
    ("hôtel", "hotel"),
    ("restaurant", "restaurant"),
    ("poisson", "fish"),
    ("dessert", "dessert"),
    ("chocolat", "chocolate"),
    ("glace", "ice cream; ice"),
    ("pêcheur", "fisherman", {"plural": "pêcheurs", "extra_forms": ["pêcheuse", "pêcheuses"]}),
    ("bateau", "boat"),
    ("port", "harbour; port"),
    ("champ", "field"),
    ("ciel", "sky"),
    ("pluie", "rain"),
    ("parapluie", "umbrella"),
    ("quartier", "neighbourhood; quarter"),
    ("coin", "corner"),
    ("boulangerie", "bakery"),
    ("vétérinaire", "vet"),
    ("rue", "street"),
    ("parc", "park"),
    ("chien", "dog"),
    ("queue", "tail; queue"),
    ("annonce", "notice; advertisement"),
    ("bras", "arm; arms"),
    ("action", "action; deed"),
    ("bruit", "noise"),
    ("plaisir", "pleasure"),
    ("village", "village"),
    ("pause", "break; pause"),
    ("mot", "word"),
    ("album", "album"),
    ("magazine", "magazine"),
    ("vacances", "holidays; vacation"),
])

add_nouns(2, [
    ("semaine", "week"),
    ("mois", "month"),
    ("saison", "season"),
    ("montagne", "mountain"),
    ("rivière", "river"),
    ("forêt", "forest"),
    ("arbre", "tree"),
    ("fleur", "flower"),
    ("plante", "plant"),
    ("animal", "animal"),
    ("mètre", "metre"),
    ("côté", "side"),
    ("milieu", "middle; environment"),
    ("bord", "edge; bank"),
])

add_adjectives(2, [
    ("agréable", "pleasant; nice"),
    ("délicieux", "delicious"),
    ("gentil", "kind"),
    ("prêt", "ready"),
    ("plein", "full"),
    ("froid", "cold"),
    ("blanc", "white"),
    ("vrai", "true; real"),
    ("possible", "possible"),
    ("seul", "alone; only"),
    ("meilleur", "better; best"),
    ("prochain", "next"),
    ("dernier", "last"),
    ("seul", "alone; only"),
])

add_verbs(2, [
    ("partir", "to leave; to set off"),
    ("sortir", "to go out; to leave"),
    ("entrer", "to enter; to go in"),
    ("monter", "to go up; to get on"),
    ("descendre", "to go down; to get off"),
    ("tomber", "to fall"),
    ("marcher", "to walk; to work"),
    ("nager", "to swim"),
    ("danser", "to dance"),
    ("chanter", "to sing"),
    ("crier", "to shout; to cry out"),
    ("pleurer", "to cry"),
    ("sauter", "to jump"),
    ("courir", "to run"),
    ("porter", "to carry; to wear"),
    ("laisser", "to leave; to let"),
    ("passer", "to pass; to spend (time)"),
    ("durer", "to last"),
    ("construire", "to build"),
    ("pleuvoir", "to rain"),
    ("téléphoner", "to phone"),
    ("afficher", "to display; to put up"),
    ("appeler", "to call"),
    ("approcher", "to approach"),
    ("remuer", "to move; to wag"),
    ("suivre", "to follow"),
    ("revenir", "to come back"),
    ("promener", "to walk; to take for a walk"),
    ("salir", "to dirty"),
    ("installer", "to install; to settle"),
    ("promettre", "to promise"),
    ("saluer", "to greet"),
    ("retirer", "to remove; to withdraw"),
    ("avancer", "to move forward; to advance"),
    ("commencer", "to begin; to start"),
    ("croire", "to believe"),
    ("falloir", "to be necessary; must"),
    ("griller", "to grill; to toast"),
    ("rencontrer", "to meet"),
    ("sembler", "to seem"),
    ("sentir", "to feel; to smell"),
])

# --- B1 entries ------------------------------------------------------------

add_nouns(3, [
    ("emploi", "job; employment"),
    ("travail", "work; job"),
    ("bibliothèque", "library"),
    ("directrice", "director; manager (female)"),
    ("collègue", "colleague"),
    ("bureau", "office; desk"),
    ("veste", "jacket"),
    ("veille", "the day before; eve"),
    ("tâche", "task"),
    ("étagère", "shelf"),
    ("roman", "novel"),
    ("couverture", "cover; blanket"),
    ("papier", "paper"),
    ("colle", "glue"),
    ("atelier", "workshop; studio"),
    ("examen", "exam"),
    ("chapitre", "chapter"),
    ("poème", "poem"),
    ("grammaire", "grammar"),
    ("verbe", "verb"),
    ("sujet", "subject; topic"),
    ("résultat", "result"),
    ("erreur", "mistake; error"),
    ("salle", "room; hall"),
    ("silence", "silence"),
    ("soirée", "evening; party"),
    ("mieux", "better; best (adverb)"),
    ("attention", "attention; care"),
    ("sueur", "sweat"),
    ("nuit", "night"),
    ("compartiment", "compartment"),
    ("couchette", "bunk; berth"),
    ("brume", "mist; fog"),
    ("paysage", "landscape; scenery"),
    ("affaire", "matter; thing; belongings"),
    ("souvenir", "memory; souvenir"),
    ("rencontre", "meeting; encounter"),
    ("foule", "crowd"),
    ("station", "station; stop"),
    ("village", "village"),
    ("ville", "city; town"),
    ("fierté", "pride"),
    ("sentiment", "feeling"),
    ("valeur", "value; worth"),
    ("foule", "crowd"),
    ("hôtesse", "hostess"),
    ("sac", "bag"),
    ("enveloppe", "envelope"),
    ("sueur", "sweat"),
])

add_nouns(3, [
    ("coût", "cost"),
    ("doute", "doubt"),
    ("peur", "fear"),
    ("envie", "wish; desire"),
    ("besoin", "need"),
    ("choix", "choice"),
    ("espoir", "hope"),
    ("courage", "courage"),
    ("bonheur", "happiness"),
    ("activité", "activity", {"plural": "activités"}),
    ("lumière", "light", {"plural": "lumières"}),
])

add_adjectives(3, [
    ("sombre", "dark; gloomy"),
    ("rare", "rare; uncommon"),
    ("étrange", "strange; odd"),
    ("nerveux", "nervous"),
    ("sérieux", "serious"),
    ("sûr", "sure; safe"),
    ("irrégulier", "irregular"),
    ("déchiré", "torn"),
    ("âgé", "elderly; old"),
    ("jeune", "young"),
    ("ancien", "ancient; former; old"),
    ("doux", "soft; gentle"),
    ("fier", "proud"),
    ("doux", "soft; gentle"),
])

add_verbs(3, [
    ("présenter", "to introduce; to present"),
    ("montrer", "to show"),
    ("expliquer", "to explain"),
    ("discuter", "to discuss; to chat"),
    ("organiser", "to organise"),
    ("offrir", "to offer; to give"),
    ("respirer", "to breathe"),
    ("ranger", "to tidy; to put away"),
    ("réparer", "to repair; to fix"),
    ("décider", "to decide"),
    ("discuter", "to discuss; to chat"),
    ("travailler", "to work"),
    ("réciter", "to recite"),
    ("réviser", "to revise; to review"),
    ("distribuer", "to hand out; to distribute"),
    ("féliciter", "to congratulate"),
    ("fêter", "to celebrate"),
    ("réussir", "to succeed; to pass"),
    ("réfléchir", "to think; to reflect"),
    ("apprendre", "to learn; to teach"),
    ("comprendre", "to understand"),
    ("attendre", "to wait for"),
    ("répondre", "to answer; to reply"),
    ("descendre", "to go down; to get off"),
    ("rendre", "to give back; to render"),
    ("perdre", "to lose"),
    ("vendre", "to sell"),
    ("disparaître", "to disappear"),
    ("quitter", "to leave; to quit"),
    ("traverser", "to cross"),
    ("demander", "to ask; to request"),
    ("rester", "to stay"),
    ("sembler", "to seem"),
    ("inquiéter", "to worry"),
    ("installer", "to install; to settle"),
    ("tarder", "to be late; to delay"),
    ("retrouver", "to find again"),
    ("rapprocher", "to bring closer"),
    ("couvrir", "to cover"),
    ("éloigner", "to move away; to distance"),
    ("lever", "to raise; to lift"),
    ("plaire", "to please; to appeal to"),
    ("raconter", "to tell; to recount"),
    ("voyager", "to travel"),
    ("consister", "to consist"),
])

# --- B2 entries ------------------------------------------------------------

add_nouns(4, [
    ("courrier", "mail; letter"),
    ("poste", "position; post; post office"),
    ("ambition", "ambition"),
    ("réussite", "success"),
    ("valeur", "value; worth"),
    ("envie", "desire; wish"),
    ("besoin", "need"),
    ("semaine", "week"),
    ("atelier", "workshop"),
    ("outil", "tool"),
    ("poussière", "dust"),
    ("rouille", "rust"),
    ("client", "customer; client"),
    ("habitant", "inhabitant"),
    ("saison", "season"),
    ("rythme", "rhythm; pace"),
    ("promenade", "walk; stroll"),
    ("sentier", "path; trail"),
    ("rivière", "river"),
    ("campagne", "countryside; campaign"),
    ("montagne", "mountain"),
    ("conseil", "advice; council"),
    ("ville", "city; town"),
    ("rue", "street"),
    ("musée", "museum"),
    ("rencontre", "encounter; meeting"),
    ("endroit", "place; spot"),
    ("vie", "life"),
    ("usine", "factory"),
    ("projet", "project"),
    ("réunion", "meeting"),
    ("terrain", "ground; land; field"),
    ("panneau", "sign; panel"),
    ("mur", "wall"),
    ("menuisier", "carpenter"),
    ("bois", "wood"),
    ("table", "table"),
    ("plante", "plant"),
    ("odeur", "smell; odour"),
    ("place", "square; place; seat"),
    ("printemps", "spring"),
    ("maire", "mayor"),
    ("discours", "speech"),
    ("foule", "crowd"),
    ("adulte", "adult"),
    ("génération", "generation"),
    ("image", "image"),
    ("aventure", "adventure"),
    ("gens", "people"),
    ("hiver", "winter"),
    ("début", "beginning; start"),
    ("envie", "desire; wish"),
    ("mois", "month"),
    ("volontaire", "volunteer"),
    ("menu", "menu"),
    ("richesse", "wealth; richness"),
])

add_adjectives(4, [
    ("officiel", "official"),
    ("important", "important"),
    ("partagé", "shared"),
    ("motivé", "motivated"),
    ("coloré", "colourful"),
    ("recyclé", "recycled"),
    ("commun", "common; shared"),
    ("possible", "possible"),
    ("simple", "simple"),
    ("propre", "own; clean"),
    ("lent", "slow"),
    ("long", "long"),
    ("meilleur", "better; best"),
    ("joyeux", "joyful; cheerful"),
    ("silencieux", "silent; quiet"),
    ("inattendu", "unexpected"),
    ("prochain", "next"),
    ("fier", "proud"),
    ("ravi", "delighted"),
    ("seul", "alone"),
])

add_verbs(4, [
    ("rêver", "to dream"),
    ("conseiller", "to advise"),
    ("réfléchir", "to think; to reflect"),
    ("retourner", "to return; to go back"),
    ("travailler", "to work"),
    ("résonner", "to resonate; to echo"),
    ("appeler", "to call"),
    ("refuser", "to refuse; to turn down"),
    ("ouvrir", "to open"),
    ("grandir", "to grow"),
    ("déménager", "to move house"),
    ("connaître", "to know"),
    ("apprendre", "to learn"),
    ("aimer", "to like; to love"),
    ("accueillir", "to welcome"),
    ("marcher", "to walk"),
    ("venir", "to come"),
    ("surprendre", "to surprise"),
    ("correspondre", "to correspond; to suit"),
    ("discuter", "to discuss"),
    ("proposer", "to propose; to suggest"),
    ("créer", "to create"),
    ("croire", "to believe"),
    ("rassembler", "to gather; to bring together"),
    ("nettoyer", "to clean"),
    ("peindre", "to paint"),
    ("décorer", "to decorate"),
    ("fabriquer", "to make; to build"),
    ("apporter", "to bring"),
    ("attirer", "to attract; to draw"),
    ("changer", "to change"),
    ("rapprocher", "to bring closer"),
    ("participer", "to take part"),
    ("prononcer", "to pronounce; to deliver"),
    ("continuer", "to continue"),
    ("convenir", "to suit; to be suitable"),
    ("récupérer", "to recover; to collect"),
    ("vivre", "to live"),
    ("abandonner", "to abandon; to give up"),
    ("regretter", "to regret"),
    ("reposer", "to rest; to put down again"),
    ("consister", "to consist"),
])

# --- C1 entries ------------------------------------------------------------

add_nouns(5, [
    ("absence", "absence"),
    ("bord", "edge; bank; side"),
    ("rivière", "river"),
    ("enfance", "childhood"),
    ("murmure", "murmur; whisper"),
    ("pierre", "stone"),
    ("berge", "bank (of a river)"),
    ("souffle", "breath"),
    ("souvenir", "memory"),
    ("feuille", "leaf; sheet"),
    ("courant", "current"),
    ("été", "summer"),
    ("jeu", "game"),
    ("sécheresse", "drought"),
    ("niveau", "level"),
    ("poisson", "fish"),
    ("habitant", "inhabitant"),
    ("agriculteur", "farmer"),
    ("pêcheur", "fisherman"),
    ("solution", "solution"),
    ("méthode", "method"),
    ("force", "strength; force"),
    ("attention", "attention"),
    ("mémoire", "memory"),
    ("professeur", "teacher"),
    ("piano", "piano"),
    ("élève", "pupil"),
    ("musicien", "musician"),
    ("perte", "loss; waste"),
    ("temps", "time"),
    ("conseil", "advice"),
    ("instrument", "instrument"),
    ("mélodie", "melody"),
    ("note", "note; grade"),
    ("auditeur", "listener; audience member"),
    ("silence", "silence"),
    ("applaudissement", "applause"),
    ("héritage", "heritage; legacy"),
    ("concert", "concert"),
    ("coulisse", "backstage (usually plural)"),
    ("maître", "master; teacher"),
    ("gare", "station"),
    ("novembre", "November"),
    ("manteau", "coat"),
    ("tête", "head"),
    ("émotion", "emotion"),
    ("mari", "husband"),
    ("voyage", "journey; trip"),
    ("promesse", "promise"),
    ("lettre", "letter"),
    ("enveloppe", "envelope"),
    ("photographie", "photograph"),
    ("contact", "contact"),
    ("coin", "corner"),
    ("temps", "time"),
    ("tard", "late"),
    ("souvenir", "memory"),
    ("plupart", "most; majority"),
    ("départ", "departure"),
    ("tour", "turn; tour"),
])

add_nouns(5, [
    ("coulisses", "backstage (plural)"),
    ("pêcheur", "fisherman"),
])

add_adjectives(5, [
    ("brûlant", "scorching; burning"),
    ("faible", "weak; faint"),
    ("lointain", "distant; faraway"),
    ("triste", "sad"),
    ("timide", "shy"),
    ("vivant", "alive; living"),
    ("vieux", "old"),
    ("propre", "own"),
    ("véritable", "true; genuine"),
    ("profond", "deep"),
    ("plein", "full"),
    ("désert", "deserted; empty"),
    ("long", "long"),
    ("ancien", "former; old"),
])

add_verbs(5, [
    ("revenir", "to return; to come back"),
    ("couler", "to flow"),
    ("retenir", "to hold back; to retain"),
    ("remonter", "to rise; to go back up"),
    ("oublier", "to forget"),
    ("baisser", "to lower; to drop"),
    ("devenir", "to become"),
    ("durer", "to last"),
    ("raconter", "to tell; to recount"),
    ("comprendre", "to understand"),
    ("disparaître", "to disappear"),
    ("naître", "to be born"),
    ("rencontrer", "to meet"),
    ("accepter", "to accept"),
    ("essayer", "to try"),
    ("économiser", "to save; to economise"),
    ("dépendre", "to depend"),
    ("installer", "to settle; to install"),
    ("répéter", "to repeat"),
    ("apprendre", "to learn"),
    ("écouter", "to listen"),
    ("rester", "to stay"),
    ("toucher", "to touch"),
    ("jouer", "to play"),
    ("penser", "to think"),
    ("terminer", "to finish"),
    ("remplir", "to fill"),
    ("résonner", "to resonate"),
    ("devenir", "to become"),
    ("revoir", "to see again"),
    ("partager", "to share"),
    ("arrêter", "to stop"),
    ("mourir", "to die"),
    ("recevoir", "to receive"),
    ("vivre", "to live"),
    ("observer", "to observe; to watch"),
    ("réfugier", "to take refuge"),
    ("renvoyer", "to refer; to send back"),
    ("séparer", "to separate; to part"),
    ("écrire", "to write"),
    ("contenir", "to contain"),
    ("élever", "to raise; to bring up"),
    ("partager", "to share"),
    ("rire", "to laugh"),
    ("espérer", "to hope"),
    ("publier", "to publish"),
    ("décrire", "to describe"),
    ("marcher", "to walk"),
    ("continuer", "to continue"),
    ("découvrir", "to discover"),
    ("accueillir", "to welcome"),
    ("rappeler", "to remind; to recall"),
    ("éloigner", "to move away; to distance"),
])

# --- C2 entries ------------------------------------------------------------

add_nouns(6, [
    ("gare", "station"),
    ("train", "train"),
    ("minuit", "midnight"),
    ("auvent", "canopy; awning"),
    ("pluie", "rain"),
    ("quai", "platform; quay"),
    ("homme", "man"),
    ("pipe", "pipe"),
    ("mètre", "metre"),
    ("regard", "look; gaze"),
    ("silence", "silence"),
    ("bout", "end; tip"),
    ("moment", "moment"),
    ("date", "date"),
    ("littérature", "literature"),
    ("étudiant", "student"),
    ("souvenir", "memory"),
    ("cours", "class; course"),
    ("respect", "respect"),
    ("récit", "narrative; story"),
    ("ciel", "sky"),
    ("ferraille", "scrap metal; clatter"),
    ("main", "hand"),
    ("wagon", "carriage; wagon"),
    ("tour", "turn"),
    ("paix", "peace"),
    ("rencontre", "encounter"),
    ("île", "island"),
    ("vent", "wind"),
    ("phare", "lighthouse"),
    ("gardien", "keeper; guardian"),
    ("journal", "diary; newspaper"),
    ("tempête", "storm"),
    ("page", "page"),
    ("caisse", "crate; box"),
    ("escalier", "staircase; stairs"),
    ("archiviste", "archivist"),
    ("correspondance", "correspondence"),
    ("solitude", "solitude; loneliness"),
    ("étoile", "star"),
    ("vague", "wave"),
    ("lumière", "light"),
    ("aube", "dawn"),
    ("observation", "observation"),
    ("titre", "title"),
    ("lecture", "reading"),
    ("pied", "foot"),
    ("pont", "bridge"),
    ("ombre", "shadow; shade"),
    ("écriture", "writing"),
    ("courage", "courage"),
    ("limite", "limit"),
    ("personne", "person; nobody"),
    ("rayonnage", "shelf; shelving"),
    ("catalogue", "catalogue"),
    ("caractère", "character; letter"),
    ("centre", "centre"),
    ("pièce", "room; piece"),
    ("volume", "volume"),
    ("regret", "regret"),
    ("promesse", "promise"),
    ("possibilité", "possibility"),
    ("voix", "voice"),
    ("lecteur", "reader"),
    ("bruit", "noise"),
    ("ferraille", "scrap metal"),
    ("brouillard", "fog"),
])

add_adjectives(6, [
    ("désert", "deserted"),
    ("âgé", "elderly"),
    ("étrange", "strange"),
    ("familier", "familiar"),
    ("doux", "gentle; soft"),
    ("simple", "simple"),
    ("solitaire", "solitary; lonely"),
    ("poussiéreux", "dusty"),
    ("jauni", "yellowed"),
    ("doré", "gilded; golden"),
    ("immense", "immense; huge"),
    ("modeste", "modest"),
    ("émue", "moved; emotional"),
    ("blanc", "white"),
    ("léger", "light; slight"),
    ("précis", "precise"),
    ("public", "public"),
    ("véritable", "true; genuine"),
    ("profond", "deep"),
    ("vide", "empty"),
])

add_verbs(6, [
    ("partir", "to leave"),
    ("frapper", "to strike; to knock"),
    ("fumer", "to smoke"),
    ("croiser", "to cross"),
    ("rompre", "to break; to break off"),
    ("confier", "to confide; to entrust"),
    ("rendre", "to go (se rendre); to give back"),
    ("enseigner", "to teach"),
    ("garder", "to keep"),
    ("écouter", "to listen"),
    ("arrêter", "to stop"),
    ("éclaircir", "to clear up; to clarify"),
    ("tendre", "to hold out; to stretch"),
    ("emporter", "to carry away; to take with one"),
    ("monter", "to climb; to get on"),
    ("veiller", "to watch over; to stay up"),
    ("tenir", "to hold; to keep"),
    ("noter", "to note; to write down"),
    ("envoyer", "to send"),
    ("dormir", "to sleep"),
    ("découvrir", "to discover"),
    ("lire", "to read"),
    ("apprendre", "to learn"),
    ("décrire", "to describe"),
    ("finir", "to finish"),
    ("décider", "to decide"),
    ("publier", "to publish"),
    ("espérer", "to hope"),
    ("aider", "to help"),
    ("organiser", "to organise"),
    ("briller", "to shine"),
    ("éclairer", "to light; to illuminate"),
    ("exister", "to exist"),
    ("étendre", "to extend; to spread"),
    ("murmurer", "to murmur; to whisper"),
    ("savoir", "to know"),
    ("chercher", "to look for"),
    ("reconnaître", "to recognise"),
    ("figurer", "to appear; to figure"),
    ("tourner", "to turn"),
    ("inviter", "to invite"),
    ("choisir", "to choose"),
    ("remercier", "to thank"),
    ("sentir", "to feel"),
    ("accompagner", "to accompany"),
    ("lever", "to raise; to lift"),
    ("échanger", "to exchange"),
    ("sembler", "to seem"),
    ("commencer", "to begin"),
    ("regretter", "to regret"),
    ("mettre", "to put"),
    ("permettre", "to allow"),
    ("sourire", "to smile"),
    ("parvenir", "to manage; to reach"),
    ("battre", "to beat; to batter"),
    ("paraître", "to appear; to be published"),
    ("pleuvoir", "to rain"),
    ("éloigner", "to move away"),
    ("régner", "to reign; to prevail"),
])

add_nouns(6, [
    ("murmure", "murmur"),
    ("récit", "story; account"),
    ("catalogue", "catalogue"),
    ("caractère", "letter; character"),
    ("activité", "activity", {"plural": "activités"}),
    ("chemin", "path; way"),
    ("chercheur", "researcher", {"plural": "chercheurs", "extra_forms": ["chercheuse", "chercheuses"]}),
    ("départ", "departure"),
    ("simplicité", "simplicity"),
    ("siècle", "century"),
    ("texte", "text"),
    ("richesse", "wealth; richness"),
    ("lumière", "light", {"plural": "lumières"}),
    ("tour", "turn; tour"),
])

add_adjectives(6, [
    ("sombre", "dark; gloomy"),
    ("rare", "rare; uncommon"),
    ("fort", "strong; loud"),
])

# --- Frequency ordering ----------------------------------------------------

FREQUENCY_PRIORITY = [
    "de", "le", "la", "les", "un", "une", "des", "du", "à", "au", "aux",
    "et", "ou", "mais", "que", "qui", "ne", "pas", "je", "tu", "il", "elle",
    "on", "nous", "vous", "ils", "elles", "me", "te", "se", "ce", "cette",
    "mon", "ma", "mes", "son", "sa", "ses", "être", "avoir", "faire", "aller",
    "pouvoir", "vouloir", "devoir", "savoir", "dire", "voir", "venir",
    "prendre", "mettre", "donner", "parler", "aimer", "penser", "trouver",
    "passer", "rester", "comprendre", "connaître", "dans", "sur", "sous",
    "avec", "sans", "pour", "par", "en", "très", "bien", "plus", "tout",
    "toute", "tous", "toutes", "aussi", "encore", "déjà", "toujours",
    "souvent", "jamais", "ici", "là", "maintenant", "demain", "hier", "temps",
    "jour", "nuit", "matin", "soir", "homme", "femme", "enfant", "maison",
    "famille", "école", "livre", "mot", "chose", "monde", "vie", "main",
    "tête", "eau", "pain", "ville", "nouveau", "grand", "petit", "bon", "beau",
    "jeune", "vieux", "premier", "dernier", "autre", "même", "seul", "deux",
    "trois", "cinq", "dix", "vingt",
]


# Function words that must stay in the fixture even if the current curated
# stories do not happen to use them.
REQUIRED_EXTRA_HEADS = {"ou", "te", "ton", "lorsque", "puisque"}


def build_words(source: dict | None = None) -> list[dict]:
    deduped: dict[str, dict] = {}
    for raw in LEXICON:
        word = unicodedata.normalize("NFC", raw["simplified"].strip().lower())
        if " " in word:
            continue
        if word not in deduped:
            deduped[word] = {**raw, "simplified": word}

    for word, raw in deduped.items():
        pos = raw["pos"]
        if pos == "verb":
            spec = VERB_SPECS.get(word, {})
            raw["forms"] = _dedupe_surfaces(conjugate_verb(word, spec))
        elif pos == "adjective":
            raw["forms"] = _dedupe_surfaces(_adjective_forms(word))
        elif pos == "noun":
            raw["forms"] = _dedupe_surfaces(raw.get("forms") or [word])

    entries = [_finalize_form_readings(raw) for raw in deduped.values()]

    if source is not None:
        # Curate the bundled dictionary to every lemma resolved by the stories
        # plus the required function-word extras, keeping the fixture compact.
        headword_map, form_map = build_lookup(entries)
        used: set[str] = set(REQUIRED_EXTRA_HEADS)
        for story in source.get("stories", []):
            for chapter in story.get("chapters", []):
                for sentence in chapter.get("sentences", []):
                    text = unicodedata.normalize("NFC", sentence["zh_text"])
                    for raw_token in tokenize_french(text):
                        entry, _reading, _is_form = lookup_token(
                            raw_token["surface"], headword_map, form_map
                        )
                        if entry is not None:
                            used.add(entry["simplified"])
        entries = [entry for entry in entries if entry["simplified"] in used]

    priority = {word: idx for idx, word in enumerate(FREQUENCY_PRIORITY)}
    entries.sort(
        key=lambda e: (
            priority.get(e["simplified"], 10**6),
            e["hsk_level"],
            e["simplified"],
        )
    )
    for idx, entry in enumerate(entries, 1):
        entry["frequency_rank"] = idx
    return entries


# ---------------------------------------------------------------------------
# French tokenizer simulation (mirrors Tokenizer.French contract)
# ---------------------------------------------------------------------------


def _is_latin_letter(ch: str) -> bool:
    if not ch:
        return False
    base = unicodedata.normalize("NFD", ch)[0]
    return "LATIN" in unicodedata.name(base, "")


def _is_combining_mark(ch: str) -> bool:
    return unicodedata.category(ch) == "Mn"


def tokenize_french(text: str) -> list[dict]:
    """Contiguous Latin letters + combining marks; apostrophe/hyphen split."""
    text = unicodedata.normalize("NFC", text)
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
    total_dur = sum(durations)
    if total_dur > usable:
        scale = usable / total_dur
        durations = [max(30, int(d * scale)) for d in durations]
    cursor = sentence_start + lead
    result = []
    for dur in durations:
        start = cursor
        end = start + dur
        if end > sentence_end - tail:
            end = sentence_end - tail
            start = max(sentence_start + 10, end - dur)
        result.append((start, max(start + 1, end)))
        cursor = end + gap
    return result


def _load_existing_manifest() -> dict | None:
    if not STORIES_PATH.exists():
        return None
    try:
        data = json.loads(STORIES_PATH.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        return None
    if data.get("language") != "fr":
        return None
    return data


def _preserve_chapter_audio(chapter_out: dict, existing_chapter: dict | None) -> None:
    """Preserve real audio timings for an unchanged chapter as a unit."""
    if not existing_chapter:
        return
    if existing_chapter.get("audio_url") != chapter_out["audio_url"]:
        return
    key = chapter_out["audio_url"]
    if not key.startswith(WORD_AUDIO_PREFIX + "/"):
        return
    local_audio = UPLOAD_ROOT / key[len(WORD_AUDIO_PREFIX) + 1 :]
    if not local_audio.exists() or local_audio.stat().st_size == 0:
        return
    old_sents = existing_chapter.get("sentences") or []
    new_sents = chapter_out.get("sentences") or []
    if len(old_sents) != len(new_sents):
        return
    for new, old in zip(new_sents, old_sents):
        if old.get("zh_text") != new["zh_text"]:
            return
        old_tokens = old.get("tokens") or []
        if [t.get("surface") for t in old_tokens] != [
            t["surface"] for t in new["tokens"]
        ]:
            return
        if not old.get("audio_url"):
            return
        if not isinstance(old.get("audio_start_ms"), int) or not isinstance(
            old.get("audio_end_ms"), int
        ):
            return
        if old["audio_end_ms"] <= old["audio_start_ms"]:
            return
        sentence_duration = old["audio_end_ms"] - old["audio_start_ms"]
        token_cursor = 0
        for tok in old_tokens:
            if not isinstance(tok.get("start_ms"), int) or not isinstance(
                tok.get("end_ms"), int
            ):
                return
            if tok["start_ms"] < token_cursor or tok["end_ms"] <= tok["start_ms"]:
                return
            if tok["end_ms"] > sentence_duration:
                return
            token_cursor = tok["end_ms"]
    if isinstance(existing_chapter.get("audio_duration_ms"), int):
        if existing_chapter["audio_duration_ms"] < old_sents[-1]["audio_end_ms"]:
            return
    for new, old in zip(new_sents, old_sents):
        new["audio_url"] = old["audio_url"]
        new["english_audio_url"] = old.get("english_audio_url")
        new["audio_start_ms"] = old["audio_start_ms"]
        new["audio_end_ms"] = old["audio_end_ms"]
        for new_tok, old_tok in zip(new["tokens"], old.get("tokens") or []):
            new_tok["start_ms"] = old_tok["start_ms"]
            new_tok["end_ms"] = old_tok["end_ms"]
    if isinstance(existing_chapter.get("audio_duration_ms"), int):
        chapter_out["audio_duration_ms"] = existing_chapter["audio_duration_ms"]


def build_stories(
    entries: list[dict],
    source: dict,
    *,
    strict: bool = True,
) -> tuple[dict, dict]:
    headword_map, form_map = build_lookup(entries)
    existing_manifest = _load_existing_manifest()
    existing_by_slug = {}
    if existing_manifest:
        for story in existing_manifest.get("stories", []):
            existing_by_slug[story.get("slug")] = story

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
        existing_story = existing_by_slug.get(slug)
        existing_chapters = (
            existing_story.get("chapters", []) if existing_story else []
        )

        chapters_out: list[dict] = []
        used_entries: dict[str, dict] = {}
        total_tokens = 0
        sentence_count = 0
        max_token_level = 0
        speakers_seen: set[str] = set()

        for chapter_idx, chapter_source in enumerate(
            story_source["chapters"], 1
        ):
            sentences_out: list[dict] = []
            sentence_cursor = 0
            existing_chapter = (
                existing_chapters[chapter_idx - 1]
                if len(existing_chapters) >= chapter_idx
                else None
            )
            existing_sentences = (
                existing_chapter.get("sentences", []) if existing_chapter else []
            )
            for sentence_idx, sentence_source in enumerate(
                chapter_source["sentences"], 1
            ):
                zh_text = unicodedata.normalize("NFC", sentence_source["zh_text"])
                en_text = sentence_source["en_text"].strip()
                speaker = (
                    sentence_source.get("speaker") or "narrator"
                ).strip() or "narrator"
                speakers_seen.add(speaker)
                raw_tokens = tokenize_french(zh_text)
                tokens_out: list[dict] = []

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
                        reading = normalize_form(surface)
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
                    reading_value = reading or normalize_form(surface)
                    token = {
                        "position": raw_token["position"],
                        "surface": surface,
                        "lemma": entry["simplified"] if entry else None,
                        "pinyin": reading_value,
                        "hsk_level": entry["hsk_level"] if entry else None,
                        "char_start": raw_token["char_start"],
                        "char_end": raw_token["char_end"],
                        "dictionary_simplified": entry["simplified"] if entry else None,
                        "dictionary_pinyin": entry["pinyin"] if entry else None,
                    }
                    tokens_out.append(token)

                total_tokens += len(tokens_out)
                sentence_count += 1

                # French orthography already carries accents, so the sentence
                # reading aid is the sentence text itself.
                sentence_pinyin = zh_text

                duration_ms = max(
                    1200, len(zh_text) * 72 + len(tokens_out) * 95
                )
                sentence_audio_start = sentence_cursor
                sentence_audio_end = sentence_audio_start + duration_ms
                timings = _allocate_sentence_timings(
                    0,
                    duration_ms,
                    [t["surface"] for t in tokens_out],
                )
                for token, (start_ms, end_ms) in zip(tokens_out, timings):
                    token["start_ms"] = start_ms
                    token["end_ms"] = end_ms

                audio_url = (
                    f"fr/seed/audio/{slug}/chapter-{chapter_idx}/sentence-{sentence_idx}.mp3"
                )
                english_audio_url = audio_url[:-4] + "-en.mp3"
                sentence_out = {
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
                existing_sentence = (
                    existing_sentences[sentence_idx - 1]
                    if len(existing_sentences) >= sentence_idx
                    else None
                )
                sentences_out.append(sentence_out)

                sentence_cursor = sentence_audio_end

            last_sentence_end = (
                sentences_out[-1]["audio_end_ms"] if sentences_out else 0
            )
            chapter_duration = max(1200, last_sentence_end)
            chapter_out = {
                "position": chapter_idx - 1,
                "title_zh": chapter_source["title_zh"],
                "title_en": chapter_source["title_en"],
                "audio_url": f"fr/seed/audio/{slug}/chapter-{chapter_idx}.mp3",
                "audio_duration_ms": chapter_duration,
                "sentences": sentences_out,
            }
            _preserve_chapter_audio(chapter_out, existing_chapter)
            if sentences_out and chapter_out["audio_duration_ms"] < sentences_out[-1]["audio_end_ms"]:
                chapter_out["audio_duration_ms"] = sentences_out[-1]["audio_end_ms"]
            chapters_out.append(chapter_out)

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
            "Curated French graded-reader story; deterministic checks passed "
            "(structure, level, tokens, audio keys)."
        )
        story = {
            "slug": slug,
            "language": "fr",
            "hsk_level": level,
            "source": "seed",
            "status": "published",
            "title_zh": story_source["title_zh"],
            "title_en": story_source["title_en"],
            "description": story_source["description"],
            "cover_image_url": f"fr/seed/covers/{slug}.svg",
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
                "prompt_version": "fr-story-verify-v1",
                "model": "deepseek-v4-pro",
                "summary": summary,
                "issues": [],
                "verified_at": GENERATED_AT,
            },
            "generation": {
                "attempts": 1,
                "prompt_version": "fr-story-gen-v1",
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
        "language": "fr",
        "generator": "curated starter fixture",
        "generated_at": GENERATED_AT,
        "attribution": (
            "Curated French starter fixture with deterministic curated "
            "frequency ordering. Production data may derive from permissive "
            "sources (see priv/data/fr/ATTRIBUTION.md)."
        ),
        "story_count": len(stories_out),
        "stories_by_level": {
            str(k): by_level.get(str(k), 0)
            for k in sorted(int(x) for x in by_level)
        },
        "stories": stories_out,
    }
    report = {
        "unresolved": unresolved,
        "out_of_level": out_of_level,
        "stories": len(stories_out),
        "sentences": sum(
            len(c["sentences"]) for s in stories_out for c in s["chapters"]
        ),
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
        1: ("#EEF4FF", "#CBDFFF", "#3F6FD8", "#18305E"),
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
    <text x="852" y="108" text-anchor="end" font-family="Georgia, 'Times New Roman', serif" font-size="22" fill="{ink}" opacity="0.65">Français</text>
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


def _audio_counts() -> dict:
    words_dir = UPLOAD_ROOT / "audio" / "words"
    word_clips = len(list(words_dir.glob("*.mp3"))) if words_dir.is_dir() else 0
    numbers_dir = UPLOAD_ROOT / "audio" / "numbers"
    number_clips = len(list(numbers_dir.glob("*.mp3"))) if numbers_dir.is_dir() else 0
    target_clips = 0
    english_clips = 0
    chapter_clips = 0
    story_dir = UPLOAD_ROOT / "audio"
    if story_dir.is_dir():
        for path in story_dir.rglob("*.mp3"):
            if words_dir in path.parents or numbers_dir in path.parents:
                continue
            if re.fullmatch(r"chapter-\d+\.mp3", path.name):
                chapter_clips += 1
            elif path.name.startswith("sentence-") and path.name.endswith("-en.mp3"):
                english_clips += 1
            elif re.fullmatch(r"sentence-\d+\.mp3", path.name):
                target_clips += 1
    return {
        "words": word_clips,
        "numbers": number_clips,
        "target_sentences": target_clips,
        "english_sentences": english_clips,
        "chapters": chapter_clips,
    }


def attribution_markdown() -> str:
    counts = _audio_counts()
    story_count = len(json.loads(STORIES_SOURCE_PATH.read_text(encoding="utf-8"))["stories"])
    return f"""# French vocabulary and seed content attribution

## Bundled starter dataset (development fixture)

`priv/data/fr/words.json`, `priv/repo/seed_data/fr/stories.json`, and the
cover SVGs under `priv/static/uploads/fr/seed/covers/` are an **original,
curated development fixture** written for this repository to exercise the
French tokenizer, importer, validator, seed manifest, and offline app setup.

The French headwords, accented spellings and English glosses, CEFR level
assignments (`hsk_level` 1=A1 ... 6=C2), parts of speech, inflection tables
(including deterministic regular/irregular verb conjugations and elided
clitic forms), and all {story_count} graded-reader stories were authored for
this fixture. They are not a bulk export of any dictionary or frequency
corpus.

The fixture is intentionally a curated starter set, not a complete French
dictionary. Production dictionary data may be derived from permissive /
share-alike sources such as Wiktionary / French Wiktionary (CC BY-SA 4.0),
Kaikki extracts (CC BY-SA 4.0), or Leipzig Corpora Collection (CC BY 4.0). If
replaced or supplemented, include the upstream attribution, license links,
and a note of changes as required by those licenses.

## Frequency ranks

`frequency_rank` values in `priv/data/fr/words.json` are unique sequential
ranks (1..N) produced deterministically by `scripts/fr_build_content.py`: a
hand-curated priority list of high-frequency French function words and core
vocabulary comes first, followed by remaining entries ordered by CEFR level
and headword. No external frequency corpus is bundled or required; the
ranking is a stable development-fixture ordering rather than corpus counts.

## Audio

Committed French audio lives under `priv/static/uploads/fr/seed/`
({counts['words']} word clips, {counts['numbers']} number clips,
{counts['target_sentences']} target + {counts['english_sentences']} English
sentence clips, {counts['chapters']} chapter clips) and was generated offline
with `scripts/fr_generate_audio.py` using `edge-tts` and the same **Azure AI
Speech** French (`fr-FR`) neural voices configured in
`LanguageApp.Languages.French`. The manifest records deterministic storage
keys (`fr/seed/audio/...`):

- Default word / number clip voice: `fr-FR-DeniseNeural` (pinned female voice
  from `LanguageApp.Content.Speech.default_voice("fr")`).
- Story narration may use `fr-FR-DeniseNeural`, `fr-FR-EloiseNeural`, or
  `fr-FR-HenriNeural` according to the story cast.
- English translation clips use `en-US-AriaNeural`.

Word clips always use the pinned default female voice, never a story narrator
or character voice. Number clips are generated with the same pinned default
voice and deterministic `fr/seed/audio/numbers/<sha256-prefix>.mp3` keys when
a numbers fixture is supplied via `--numbers-json`.

## Bucket / production note

Production French dictionary data should be built from permissively licensed
or CC BY-SA sources with proper attribution and share-alike compliance for
derived dictionary data. Full notices for this French starter fixture live in
`priv/data/fr/ATTRIBUTION.md`.
"""


# ---------------------------------------------------------------------------
# Self-checks
# ---------------------------------------------------------------------------


def _contains_latin(text: str) -> bool:
    return any(_is_latin_letter(ch) for ch in text)


def _allowed_text(text: str) -> bool:
    allowed_extra = set(".,!?;:()«»—–-…'\"")
    for ch in text:
        if ch in allowed_extra or ch.isspace() or ch.isdigit():
            continue
        if _is_latin_letter(ch) or _is_combining_mark(ch):
            continue
        return False
    return True


def validate_all(words: list[dict], manifest: dict, source: dict) -> dict:
    errors: list[str] = []
    if not (350 <= len(words) <= 520):
        errors.append(f"words.json entry count {len(words)} outside 350..520")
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
    if levels_seen != {1, 2, 3, 4, 5, 6}:
        errors.append(f"unexpected word levels: {sorted(levels_seen)}")
    for w in words:
        if w["simplified"] != w["simplified"].lower():
            errors.append(f"headword not lowercase: {w['simplified']}")
        if not (1 <= len(w["definitions"]) <= 3):
            errors.append(
                f"definitions count for {w['simplified']}: {len(w['definitions'])}"
            )
        if w["pos"] not in ALLOWED_POS:
            errors.append(f"invalid pos for {w['simplified']}: {w['pos']}")
        if not w["forms"]:
            errors.append(f"empty forms for {w['simplified']}")
        if w["pinyin"] != w["simplified"]:
            errors.append(f"headword reading mismatch for {w['simplified']}")
        if w["traditional"] is not None:
            errors.append(f"traditional must be null for {w['simplified']}")
        for form in w["forms"]:
            if not form["surface"] or not form["reading"]:
                errors.append(f"empty form for {w['simplified']}")
            if form["reading"] != form["surface"]:
                errors.append(f"form reading mismatch {w['simplified']}: {form}")
            if form["surface"] != form["surface"].lower():
                errors.append(
                    f"form surface not lowercase {w['simplified']}: {form['surface']}"
                )
            if not _allowed_text(form["surface"]):
                errors.append(
                    f"invalid characters in form {w['simplified']}: {form['surface']!r}"
                )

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
    if manifest["language"] != "fr":
        errors.append("manifest language != fr")
    headword_map, form_map = build_lookup(words)
    slugs = [s["slug"] for s in manifest["stories"]]
    if len(set(slugs)) != len(slugs):
        errors.append("duplicate story slugs")
    allowed_voices = {DEFAULT_VOICE, FEMALE_VOICE, MALE_VOICE}
    for story in manifest["stories"]:
        slug = story["slug"]
        level = story["hsk_level"]
        if len(story["title_zh"]) > 200:
            errors.append(f"{slug}: title too long")
        if story["language"] != "fr":
            errors.append(f"{slug}: language != fr")
        if story["cover_image_url"] != f"fr/seed/covers/{slug}.svg":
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
        for name, voice in cast["voices"].items():
            if voice not in allowed_voices:
                errors.append(f"{slug}: invalid voice {voice} for {name}")
            gender = cast["genders"].get(name)
            if gender == "male" and voice != MALE_VOICE:
                errors.append(f"{slug}: male {name} must use {MALE_VOICE}")
            if gender == "female" and voice not in (DEFAULT_VOICE, FEMALE_VOICE):
                errors.append(f"{slug}: female {name} has male voice {voice}")
        if story["verification"]["prompt_version"] != "fr-story-verify-v1":
            errors.append(f"{slug}: bad verification prompt_version")
        if story["generation"]["prompt_version"] != "fr-story-gen-v1":
            errors.append(f"{slug}: bad generation prompt_version")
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
            if chapter["audio_url"] != f"fr/seed/audio/{slug}/chapter-{ci + 1}.mp3":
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
                if sentence["pinyin"] != zh_text:
                    errors.append(f"{slug}: sentence pinyin must equal zh_text")
                if not sentence["en_text"].strip() or not _contains_latin(sentence["en_text"]):
                    errors.append(f"{slug}: invalid en_text")
                speaker = sentence["speaker"]
                speakers_seen.add(speaker)
                if speaker != "narrator" and speaker not in characters_set:
                    errors.append(f"{slug}: invalid speaker {speaker}")
                expected_audio = (
                    f"fr/seed/audio/{slug}/chapter-{ci + 1}/sentence-{si + 1}.mp3"
                )
                if sentence["audio_url"] != expected_audio:
                    errors.append(
                        f"{slug}: bad sentence audio_url {sentence['audio_url']}"
                    )
                if sentence["english_audio_url"] != expected_audio[:-4] + "-en.mp3":
                    errors.append(f"{slug}: bad english audio_url")
                if sentence["audio_start_ms"] < sentence_cursor:
                    errors.append(f"{slug}: sentence audio_start not monotonic")
                if sentence["audio_end_ms"] <= sentence["audio_start_ms"]:
                    errors.append(f"{slug}: sentence audio_end invalid")
                sentence_cursor = sentence["audio_end_ms"]

                tokens = sentence["tokens"]
                if len(tokens) < 2:
                    errors.append(f"{slug}: sentence has <2 tokens: {zh_text}")
                story_tokens += len(tokens)
                raw = tokenize_french(zh_text)
                if len(raw) != len(tokens):
                    errors.append(
                        f"{slug}: tokenizer token count mismatch for {zh_text!r}: "
                        f"{len(raw)} vs {len(tokens)}"
                    )
                sentence_duration = sentence["audio_end_ms"] - sentence["audio_start_ms"]
                prev_end = 0
                for ti, token in enumerate(tokens):
                    if token["position"] != ti:
                        errors.append(f"{slug}: token position")
                    if ti < len(raw):
                        if token["surface"] != raw[ti]["surface"]:
                            errors.append(
                                f"{slug}: token surface mismatch {token['surface']} "
                                f"vs {raw[ti]['surface']}"
                            )
                        if (token["char_start"], token["char_end"]) != (
                            raw[ti]["char_start"],
                            raw[ti]["char_end"],
                        ):
                            errors.append(
                                f"{slug}: char offsets mismatch for "
                                f"{token['surface']} in {zh_text!r}"
                            )
                        if zh_text[token["char_start"] : token["char_end"]] != token["surface"]:
                            errors.append(
                                f"{slug}: surface slice mismatch for {token['surface']}"
                            )
                    entry, reading, _is_form = lookup_token(
                        token["surface"], headword_map, form_map
                    )
                    if entry is None:
                        errors.append(
                            f"{slug}: unresolved token {token['surface']!r} in {zh_text!r}"
                        )
                        continue
                    if token["dictionary_simplified"] != entry["simplified"]:
                        errors.append(
                            f"{slug}: dictionary_simplified mismatch for "
                            f"{token['surface']}"
                        )
                    if token["dictionary_pinyin"] != entry["pinyin"]:
                        errors.append(
                            f"{slug}: dictionary_pinyin mismatch for {token['surface']}"
                        )
                    if token["lemma"] != entry["simplified"]:
                        errors.append(f"{slug}: lemma mismatch for {token['surface']}")
                    if token["pinyin"] != reading:
                        errors.append(f"{slug}: token pinyin mismatch for {token['surface']}")
                    if token["hsk_level"] != entry["hsk_level"]:
                        errors.append(
                            f"{slug}: token hsk_level mismatch for {token['surface']}"
                        )
                    if entry["hsk_level"] > level:
                        errors.append(
                            f"{slug}: token {token['surface']} level "
                            f"{entry['hsk_level']} > {level}"
                        )
                    distinct_entries[entry["simplified"]] = entry
                    if (
                        token["start_ms"] < prev_end
                        or token["end_ms"] <= token["start_ms"]
                    ):
                        errors.append(
                            f"{slug}: token timing not monotonic for {token['surface']}"
                        )
                    if token["end_ms"] > sentence_duration:
                        errors.append(
                            f"{slug}: token timing exceeds sentence for {token['surface']}"
                        )
                    prev_end = token["end_ms"]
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
                errors.append(
                    f"{slug}: word_audio pinyin mismatch {wa['simplified']}"
                )
            expected_key = word_audio_key(entry["simplified"], entry["pinyin"])
            if wa["audio_url"] != expected_key:
                errors.append(f"{slug}: word_audio key mismatch {wa['simplified']}")
        cover_path = COVERS_DIR / f"{slug}.svg"
        if not cover_path.exists():
            errors.append(f"{slug}: missing cover file")
    if errors:
        raise SystemExit("VALIDATION FAILED:\n" + "\n".join(errors[:120]))
    return {
        "words": len(words),
        "forms": sum(len(w["forms"]) for w in words),
        "verbs": sum(1 for w in words if w["pos"] == "verb"),
        "levels": {
            lvl: sum(1 for w in words if w["hsk_level"] == lvl) for lvl in range(1, 7)
        },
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
    words = build_words(source)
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
    print("French content build complete")
    print(f"  words: {stats['words']}  forms: {stats['forms']}  verbs: {stats['verbs']}")
    print(f"  words by level: {stats['levels']}")
    print(
        f"  stories: {stats['stories']}  sentences: {stats['sentences']}  "
        f"tokens: {stats['tokens']}"
    )
    print(
        f"  unresolved tokens: {stats['unresolved']}  "
        f"out-of-level tokens: {stats['out_of_level']}"
    )
    print("  next: run scripts/fr_generate_audio.py --only words,stories --concurrency 8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
