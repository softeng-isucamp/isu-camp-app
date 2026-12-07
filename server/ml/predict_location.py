"""Standalone read-only model + Supabase location test. Does not import app routes."""

import argparse
import math
import os
import re
from pathlib import Path

import joblib
from dotenv import load_dotenv
from supabase import create_client

BASE = Path(__file__).resolve().parent
# Application labels need an explicit interpretation, independent of DB types.
ALIASES = {
    "faculty": ["faculty office", "faculty room", "faculty lounge", "faculty", "teachers office"],
    "cashier": ["cashiering office", "cashier office"],
    "registrar": ["office of the registrar", "registrar office"],
    "faculty_office": ["faculty office", "faculty room"],
    "sbo_office": ["sbo office"], "testing_center": ["pearson vue", "testing center"],
    "public_assistance": ["public assistance", "public assitance", "complaints desk"],
    "accounting": ["accounting office"], "campus_budget": ["campus budget office"],
    "commission_on_audit": ["commission on audit"],
    "internal_audit": ["internal audit"], "project_management": ["project management"],
    "supply_property": ["supply and property"],
    "documents_records": ["documents and record", "documents and records"],
    "eteeap": ["eteeap"], "human_resources": ["human resource"], "ict": ["ict office"],
    "legal_land": ["land inventory"], "budget_finance": ["budget and finance services"],
    "quality_assurance": ["quality assurance"],
    "university_board_secretary": ["university and board secretary"],
    "security_officer": ["security officer"], "university_legal": ["university legal office"],
    "management_information": ["university management information services"],
    "president_office": ["office of the president"],
    "vp_planning_development": ["vice president for planning and development"],
    "vp_academic_affairs": ["vice president for academic affairs"],
    "vp_research_development_extension_training": ["vice president for research and development"],
    "vp_administration_finance": ["vice president for administration and finance"],
    "amphitheater": ["ampitheater", "amphitheater"],
    "library": ["library"], "food": ["canteen", "cafeteria", "food court"],
    "clinic": ["infirmary"], "parking": ["parking"],
}


def normalize(value):
    text = " ".join(re.findall(r"[a-z0-9]+", str(value or "").lower()))
    for word, number in [("one", "1"), ("two", "2"), ("three", "3"),
                         ("four", "4"), ("five", "5"), ("six", "6")]:
        text = re.sub(rf"\b{word}\b", number, text)
    return text


def contains(text, phrase):
    return bool(phrase) and f" {phrase} " in f" {text} "


def read_all(client, table, order):
    rows = []
    # These are public campus location tables only; never read user/auth tables.
    columns = {
        "building": "building_id,building_name,building_code,latitude,longitude,status",
        "location": "location_id,building_id,location_name,location_code,type_id,floor_id,latitude,longitude,status",
        "floor": "floor_id,floor_number", "location_type": "type_id,type_name",
    }[table]
    while True:
        page = client.table(table).select(columns).order(order).range(len(rows), len(rows)+499).execute().data or []
        rows.extend(page)
        if len(page) < 500:
            return rows


def scope_for(query, buildings):
    matches = []
    for b in buildings:
        bid = b["building_id"]
        aliases = [b["building_name"], b.get("building_code")]
        if bid == 2:
            aliases += ["admin", "admin building"]
        if bid == 60:
            aliases += ["new admin", "new administration building"]
        if bid == 6:
            aliases += ["centrum", "centrum lab building"]
        for alias in aliases:
            phrase = normalize(alias)
            if contains(query, phrase):
                matches.append((len(phrase), bid))
    # A specific Centrum building wins over a simultaneous department reference.
    if contains(query, "centrum"):
        return {6}
    if not matches:
        return set()
    longest = max(matches)[0]
    ids = {bid for length, bid in matches if length == longest}
    if ids == {1} and not contains(query, "ccsict building") and not contains(query, "main ccsict"):
        return {1, 6}  # Department membership confirmed by the user.
    return ids


def distance(origin, row, building):
    def coords(source):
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
    h = math.sin((c-a)/2)**2 + math.cos(a)*math.cos(c)*math.sin((d-b)/2)**2
    return 6371000 * 2 * math.asin(min(1, math.sqrt(h))), approximate


def find_locations(query, target, buildings, locations, types):
    q = normalize(query)
    scope = scope_for(q, buildings)
    pool = buildings if target in {"building", "amphitheater", "library", "food", "clinic", "parking"} else locations
    candidates = []
    number = re.search(r"\b(?:room|classroom|lab|laboratory)(?: number)? (\d+)\b", q)
    for row in pool:
        bid = row["building_id"]
        if scope and bid not in scope:
            continue
        name = normalize(row.get("location_name", row.get("building_name")))
        kind = normalize(types.get(row.get("type_id"), ""))
        if target == "building":
            # Unknown building names must not turn into arbitrary global results.
            match = bool(scope)
        elif target == "restroom":
            match = kind == "restroom" or any(contains(name, w) for w in ["restroom", "toilet", "bathroom"])
            if any(contains(q, w) for w in ["female", "women", "ladies"]):
                match = match and ("female" in name or "women" in name)
            elif any(contains(q, w) for w in ["male", "men"]):
                match = match and (contains(name, "male") or contains(name, "men"))
            if contains(name, "faculty") and not contains(q, "faculty"):
                match = False  # Do not recommend a potentially restricted restroom.
        elif target in {"room", "laboratory"}:
            is_lab = contains(name, "lab") or contains(name, "laboratory") or kind == "laboratory"
            match = is_lab if target == "laboratory" else (not is_lab and (kind == "room" or contains(name, "room")))
            if number:
                match = match and bool(re.search(rf"\b(?:room|classroom|lab|laboratory)(?: number)? {number[1]}\b", name))
            for qualifier in ["technical", "research"]:
                if contains(q, qualifier):
                    match = match and contains(name, qualifier)
        elif target in ALIASES:
            # Deliberate office-name mapping avoids overlapping generic keywords.
            match = any(contains(name, normalize(a)) for a in ALIASES[target])
        else:
            raise ValueError(f"No location mapping for target '{target}'. Add it to ALIASES first.")
        if match:
            candidates.append(row)
    # Unknown explicit building constraints must never silently search globally.
    if not scope and re.search(r"\b(?:in|inside|of|at)\s+\S+", q):
        raise ValueError("Could not resolve a building/department constraint. Try its exact name or code.")
    return candidates, scope


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("query", nargs="?")
    parser.add_argument("--model", type=Path, default=BASE / "models" / "search_model.joblib")
    parser.add_argument("--lat", type=float)
    parser.add_argument("--lon", type=float)
    args = parser.parse_args()
    if (args.lat is None) != (args.lon is None):
        parser.error("Provide both --lat and --lon.")
    if args.lat is not None and not (-90 <= args.lat <= 90 and -180 <= args.lon <= 180):
        parser.error("Invalid coordinates.")
    if not args.model.is_file():
        parser.error("Model file missing. Train the model first.")
    load_dotenv(BASE.parent / ".env")
    if not os.getenv("SUPABASE_URL") or not os.getenv("SUPABASE_KEY"):
        parser.error("SUPABASE_URL and SUPABASE_KEY are required in server/.env.")
    model = joblib.load(args.model)
    client = create_client(os.environ["SUPABASE_URL"], os.environ["SUPABASE_KEY"])
    try:
        buildings = read_all(client, "building", "building_id")
        locations = read_all(client, "location", "location_id")
        floors = {r["floor_id"]: r["floor_number"] for r in read_all(client, "floor", "floor_id")}
        types = {r["type_id"]: r["type_name"] for r in read_all(client, "location_type", "type_id")}
    except Exception as error:
        parser.exit(1, f"Could not read Supabase ({type(error).__name__}). Check network and permissions.\n")
    by_id = {b["building_id"]: b for b in buildings}
    origin = (args.lat, args.lon) if args.lat is not None else None

    def show(query):
        if not query.strip():
            return
        scores = model.predict_proba([query])[0]
        index = scores.argmax()
        target = str(model.classes_[index])
        print(f"\nModel target: {target}; score: {scores[index]:.3f} (uncalibrated)")
        if target == "none":
            print("Not recognized as a supported location search.")
            return
        try:
            matches, scope = find_locations(query, target, buildings, locations, types)
        except ValueError as error:
            print(error)
            return
        if not matches:
            print("No matching location found. No global fallback was used.")
            return
        nearest = not scope or any(contains(normalize(query), w) for w in ["nearest", "closest"])
        if nearest and origin is None:
            print("Nearest results require --lat and --lon. No nearest location selected.")
            return
        ranked = []
        for row in matches:
            building = by_id.get(row["building_id"], {})
            meters, approximate = distance(origin, row, building) if origin else (None, False)
            if nearest and meters is None:
                continue
            ranked.append((meters, approximate, row, building))
        ranked.sort(key=lambda item: (item[0] is None, item[0] or 0))
        for meters, approximate, row, building in (ranked[:5] if nearest else ranked):
            name = row.get("location_name", row.get("building_name"))
            identifier = row.get("location_id", row.get("building_id"))
            floor = floors.get(row.get("floor_id"), "unknown")
            suffix = f" | {meters:.0f} m straight-line" if meters is not None else ""
            if approximate:
                suffix += " (building-coordinate estimate)"
            print(f"- {name} [ID {identifier}] | {building.get('building_name', 'Unknown building')} | floor {floor}{suffix}")
        if not ranked:
            print("No matching records have usable distance coordinates.")
        print("Read-only test; check the selected location manually, especially if model score is low.")

    if args.query is not None:
        show(args.query)
    else:
        print("Read-only location test. Type exit to stop. Model targets: " + ", ".join(model.classes_))
        while True:
            try:
                query = input("Query: ").strip()
            except (EOFError, KeyboardInterrupt):
                break
            if query.lower() in {"exit", "quit"}:
                break
            show(query)


if __name__ == "__main__":
    main()
