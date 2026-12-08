"""ML-powered campus search service using the trained query classifier.

Resolves natural-language questions and location queries against Supabase
building/location records without relying on the database `keywords` column.
"""

from functools import lru_cache
import math
from pathlib import Path
import re

import joblib

MODEL_PATH = Path(__file__).resolve().parents[2] / "ml" / "models" / "search_model.joblib"
MIN_CONFIDENCE = 0.45

ALIASES = {
    "faculty": [
        "faculty office",
        "faculty room",
        "faculty lounge",
        "faculty",
        "teachers office",
    ],
    "cashier": ["cashiering office", "cashier office", "cashier"],
    "registrar": ["office of the registrar", "registrar office", "registrar"],
    "faculty_office": ["faculty office", "faculty room"],
    "dean_office": [
        "deans office",
        "dean office",
        "office of the dean",
    ],
    "vice_dean_office": [
        "vice deans office",
        "vice dean office",
        "office of the vice dean",
    ],
    "principal_office": [
        "principals office",
        "principal office",
        "office of the principal",
    ],
    "sbo_office": ["sbo office", "sbo"],
    "vsc_office": ["vsc office", "vsc"],
    "cbapa_office": ["cbapa office", "cbapa"],
    "culture_and_the_arts_office": [
        "culture and the arts",
        "culture the arts",
    ],
    "student_lounge": ["student lounge", "lounge"],
    "central_supply": ["central supply", "supply"],
    "testing_center": ["pearson vue", "testing center"],
    "public_assistance": [
        "public assistance",
        "public assitance",
        "complaints desk",
    ],
    "accounting": ["accounting office", "accounting"],
    "campus_budget": ["campus budget office", "campus budget"],
    "commission_on_audit": ["commission on audit"],
    "internal_audit": ["internal audit"],
    "project_management": ["project management"],
    "supply_property": ["supply and property"],
    "documents_records": ["documents and record", "documents and records"],
    "eteeap": ["eteeap"],
    "human_resources": ["human resource", "human resources"],
    "ict": ["ict office", "ict"],
    "legal_land": ["land inventory"],
    "budget_finance": ["budget and finance services", "budget and finance"],
    "quality_assurance": ["quality assurance"],
    "university_board_secretary": ["university and board secretary"],
    "security_officer": ["security officer", "security post"],
    "university_legal": ["university legal office", "university legal"],
    "management_information": [
        "university management information services",
        "management information",
    ],
    "president_office": ["office of the president", "president office"],
    "vp_planning_development": ["vice president for planning and development"],
    "vp_academic_affairs": ["vice president for academic affairs"],
    "vp_research_development_extension_training": [
        "vice president for research and development",
    ],
    "vp_administration_finance": [
        "vice president for administration and finance",
    ],
    "campus_services": [
        "cashier",
        "registrar",
        "accounting",
        "administration",
        "public assistance",
        "campus services",
    ],
    "amphitheater": ["ampitheater", "amphitheater"],
    "library": ["library"],
    "food": ["canteen", "cafeteria", "food court"],
    "clinic": ["infirmary", "clinic"],
    "parking": ["parking"],
}

BUILDING_TARGETS = {"building", "college", "amphitheater", "library", "food", "clinic", "parking"}

_GENERIC_LOCATION_WORDS = {
    "campus",
    "isu",
    "university",
    "school",
    "the",
    "a",
    "an",
    "ground",
    "floor",
    "1st",
    "2nd",
    "3rd",
    "4th",
    "5th",
    "6th",
    "here",
    "near",
    "nearest",
    "closest",
    "this",
    "that",
    "front",
    "back",
    "main",
}

_SCOPED_ONLY_TARGETS = {
    "room",
    "laboratory",
    "restroom",
    "dean_office",
    "vice_dean_office",
    "faculty",
    "building",
}


def normalize(value):
    text = " ".join(re.findall(r"[a-z0-9]+", str(value or "").lower()))
    for word, number in [
        ("one", "1"),
        ("two", "2"),
        ("three", "3"),
        ("four", "4"),
        ("five", "5"),
        ("six", "6"),
    ]:
        text = re.sub(rf"\b{word}\b", number, text)
    return text


def contains(text, phrase):
    return bool(phrase) and f" {phrase} " in f" {text} "


@lru_cache(maxsize=1)
def get_search_model(model_path: Path = MODEL_PATH):
    if not model_path.is_file():
        raise FileNotFoundError(f"ML search model not found: {model_path}")
    return joblib.load(model_path)


def _building_aliases(building: dict) -> list[str]:
    name_norm = normalize(building.get("building_name"))
    code_norm = normalize(building.get("building_code"))
    aliases = [building.get("building_name"), building.get("building_code")]

    if "centrum" in name_norm:
        aliases += ["centrum", "centrum lab building"]
    if "ccsict" in name_norm or code_norm == "ccsict" or "computing studies" in name_norm:
        aliases += ["ccsict", "computing department"]
    if "new administration" in name_norm or "new admin" in name_norm:
        aliases += ["new admin", "new administration building"]
    elif "administration" in name_norm or code_norm == "admin":
        aliases += ["admin", "admin building"]
    if "college of engineering" in name_norm or code_norm == "coe":
        aliases += ["coe", "engineering", "college of engineering"]
    if "college of agriculture" in name_norm or code_norm == "ca":
        aliases += ["ca", "agri", "agriculture", "college of agriculture"]
    if "college of arts and science" in name_norm or code_norm == "cas":
        aliases += ["cas", "college of arts and sciences"]
    if "veterinary" in name_norm or code_norm in {"svm", "vetmed"}:
        aliases += ["vetmed", "svm", "veterinary medicine"]
    if "college of education" in name_norm or "teacher education" in name_norm or code_norm == "ced":
        aliases += ["ced", "education", "college of education"]
    if "cbapa" in name_norm or code_norm == "cbapa":
        aliases += ["cbapa"]
    if "ccje" in name_norm or code_norm == "ccje":
        aliases += ["ccje"]

    return [a for a in aliases if a]


def scope_for(query, buildings):
    matches = []
    for b in buildings:
        bid = b["building_id"]
        for alias in _building_aliases(b):
            phrase = normalize(alias)
            if contains(query, phrase):
                matches.append((len(phrase), bid))
    if contains(query, "centrum"):
        centrum_ids = {
            b["building_id"]
            for b in buildings
            if "centrum" in normalize(b.get("building_name"))
        }
        if centrum_ids:
            return centrum_ids
    if not matches:
        return set()
    longest = max(matches)[0]
    ids = {bid for length, bid in matches if length == longest}
    if not contains(query, "ccsict building") and not contains(query, "main ccsict"):
        ccsict_ids = {
            b["building_id"]
            for b in buildings
            if "ccsict" in normalize(b.get("building_name"))
            or normalize(b.get("building_code")) == "ccsict"
        }
        if ids and ids.issubset(ccsict_ids):
            return ccsict_ids
    return ids


def distance_meters(origin, row, building):
    def coords(source):
        if not source:
            return None
        try:
            lat, lon = float(source["latitude"]), float(source["longitude"])
            if math.isfinite(lat) and math.isfinite(lon) and -90 <= lat <= 90 and -180 <= lon <= 180:
                return lat, lon
        except (KeyError, TypeError, ValueError):
            pass
        return None

    point = coords(row)
    approximate = point is None
    point = point or coords(building)
    if point is None:
        return None, approximate
    a, b, c, d = map(math.radians, (*origin, *point))
    h = math.sin((c - a) / 2) ** 2 + math.cos(a) * math.cos(c) * math.sin((d - b) / 2) ** 2
    return 6371000 * 2 * math.asin(min(1, math.sqrt(h))), approximate


def _token_matches_text(text_norm: str, token: str) -> bool:
    if contains(text_norm, token):
        return True
    if len(token) >= 3:
        return any(word.startswith(token) for word in text_norm.split())
    return False


def _direct_name_matches(query_norm, scope, buildings, locations):
    """Match directly against building/location names and codes (no keywords)."""
    stop = {
        "where", "is", "are", "the", "a", "an", "can", "could", "you", "i",
        "me", "my", "find", "locate", "show", "please", "how", "do", "get",
        "to", "need", "want", "looking", "for", "nearest", "closest", "in",
        "inside", "at", "of", "on", "building",
    }
    tokens = [t for t in query_norm.split() if t not in stop]
    if not tokens:
        return [], []

    matched_rooms = []
    for loc in locations:
        if loc.get("status") == "inactive":
            continue
        if scope and loc["building_id"] not in scope:
            continue
        text = normalize(f"{loc.get('location_name', '')} {loc.get('location_code', '')}")
        if all(_token_matches_text(text, t) for t in tokens):
            matched_rooms.append(loc)

    matched_buildings = []
    for b in buildings:
        if b.get("status") == "inactive":
            continue
        if scope and b["building_id"] not in scope:
            continue
        text = normalize(f"{b.get('building_name', '')} {b.get('building_code', '')}")
        if all(_token_matches_text(text, t) for t in tokens):
            matched_buildings.append(b)

    return matched_rooms, matched_buildings


def _has_unresolved_building_constraint(query_norm: str, scope: set, target: str) -> bool:
    if scope or target not in _SCOPED_ONLY_TARGETS:
        return False
    for match in re.finditer(r"\b(?:in|inside|at)\s+([a-z0-9]+(?:\s+[a-z0-9]+)?)", query_norm):
        words = match.group(1).split()
        if any(w not in _GENERIC_LOCATION_WORDS for w in words):
            return True
    return False


def find_locations(
    query,
    target,
    buildings,
    locations,
    location_types,
    building_types=None,
    confidence: float = 1.0,
):
    q = normalize(query)
    scope = scope_for(q, buildings)
    if _has_unresolved_building_constraint(q, scope, target):
        return [], scope

    active_buildings = [b for b in buildings if b.get("status") != "inactive"]
    active_locations = [l for l in locations if l.get("status") != "inactive"]

    if target == "none" or confidence < MIN_CONFIDENCE:
        rooms, bldgs = _direct_name_matches(q, scope, active_buildings, active_locations)
        return bldgs + rooms, scope

    pool = active_buildings if target in BUILDING_TARGETS else active_locations
    candidates = []
    number = re.search(r"\b(?:room|classroom|lab|laboratory)(?: number)? (\d+)\b", q)
    b_types = building_types or {}

    for row in pool:
        bid = row["building_id"]
        if scope and bid not in scope:
            continue
        name = normalize(row.get("location_name", row.get("building_name")))
        if "location_name" in row:
            kind = normalize(location_types.get(row.get("type_id"), ""))
        else:
            kind = normalize(b_types.get(row.get("type_id"), ""))

        match = False
        if target == "building":
            match = bool(scope)
        elif target == "college":
            match = kind == "college" or "college" in name or "graduate school" in name
        elif target == "facilities":
            match = kind in {"facility", "facilities"} or any(
                contains(name, w)
                for w in ["gym", "amphitheater", "ampitheater", "hall", "library", "canteen", "grandstand"]
            )
        elif target == "restroom":
            match = kind == "restroom" or any(
                contains(name, w) for w in ["restroom", "toilet", "bathroom"]
            )
            if any(contains(q, w) for w in ["female", "women", "ladies"]):
                match = match and ("female" in name or "women" in name)
            elif any(contains(q, w) for w in ["male", "men"]):
                match = match and (contains(name, "male") or contains(name, "men"))
            if contains(name, "faculty") and not contains(q, "faculty"):
                match = False
        elif target in {"room", "laboratory"}:
            is_lab = contains(name, "lab") or contains(name, "laboratory") or kind == "laboratory"
            match = is_lab if target == "laboratory" else (not is_lab and (kind == "room" or contains(name, "room")))
            if number:
                match = match and bool(
                    re.search(rf"\b(?:room|classroom|lab|laboratory)(?: number)? {number[1]}\b", name)
                )
            for qualifier in ["technical", "research", "drawing"]:
                if contains(q, qualifier):
                    match = match and contains(name, qualifier)
        elif target in ALIASES:
            match = any(contains(name, normalize(a)) for a in ALIASES[target])
        else:
            target_phrase = normalize(target.replace("_", " "))
            match = contains(name, target_phrase)

        if match:
            candidates.append(row)

    if not candidates:
        rooms, bldgs = _direct_name_matches(q, scope, active_buildings, active_locations)
        candidates = bldgs + rooms
    elif scope and target in {"building", "college"} and len(candidates) > 1:
        candidates = [c for c in candidates if c["building_id"] in scope]

    return candidates, scope


def floor_label(number):
    if number is None:
        return None
    number = int(number)
    if number == 0:
        return "Ground Floor"
    suffix = (
        "th"
        if 11 <= number % 100 <= 13
        else {1: "st", 2: "nd", 3: "rd"}.get(number % 10, "th")
    )
    return f"{number}{suffix} Floor"


def search_campus_with_model(
    query: str,
    buildings: list[dict],
    locations: list[dict],
    floors: dict,
    location_types: dict,
    building_types: dict | None = None,
    origin: tuple[float, float] | None = None,
    model=None,
) -> dict:
    cleaned = (query or "").strip()
    if not cleaned:
        return {"query": "", "target": None, "confidence": 0.0, "nearest": False, "results": []}

    clf = model or get_search_model()
    scores = clf.predict_proba([cleaned])[0]
    best_idx = int(scores.argmax())
    target = str(clf.classes_[best_idx])
    confidence = float(scores[best_idx])

    matches, scope = find_locations(
        cleaned,
        target,
        buildings,
        locations,
        location_types,
        building_types=building_types,
        confidence=confidence,
    )

    q_norm = normalize(cleaned)
    nearest = not scope or any(contains(q_norm, w) for w in ["nearest", "closest"])
    by_id = {b["building_id"]: b for b in buildings}

    ranked = []
    for row in matches:
        is_room = "location_id" in row
        building = by_id.get(row["building_id"], row if not is_room else {})
        meters, approximate = distance_meters(origin, row, building) if origin else (None, False)
        ranked.append((meters, approximate, is_room, row, building))

    ranked.sort(key=lambda item: (item[0] is None, item[0] or 0.0))
    if nearest and origin is not None:
        ranked = ranked[:8]

    results = []
    for meters, approximate, is_room, row, building in ranked:
        floor_num = floors.get(row.get("floor_id")) if is_room else None
        results.append(
            {
                "buildingId": str(row["building_id"]),
                "roomId": str(row["location_id"]) if is_room else None,
                "title": row.get("location_name") if is_room else row.get("building_name"),
                "buildingName": building.get("building_name") or "",
                "floor": floor_label(floor_num),
                "meters": round(meters, 1) if meters is not None else None,
                "approximate": approximate if is_room else False,
            }
        )

    return {
        "query": cleaned,
        "target": target,
        "confidence": round(confidence, 4),
        "nearest": nearest,
        "results": results,
    }
