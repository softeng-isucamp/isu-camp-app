"""Standalone read-only model + Supabase location test. Does not import app routes."""

import argparse
import os
from pathlib import Path
import sys

import joblib
from dotenv import load_dotenv
from supabase import create_client

BASE = Path(__file__).resolve().parent
sys.path.insert(0, str(BASE.parent))

from app.services.ml_search import (  # noqa: E402
    MODEL_PATH,
    contains,
    distance_meters,
    find_locations,
    normalize,
)


def read_all(client, table, order):
    rows = []
    # These are public campus location tables only; never read user/auth tables.
    columns = {
        "building": "building_id,building_name,building_code,type_id,latitude,longitude,status",
        "location": "location_id,building_id,location_name,location_code,type_id,floor_id,latitude,longitude,status",
        "floor": "floor_id,floor_number",
        "location_type": "type_id,type_name",
        "building_type": "type_id,type_name",
    }[table]
    while True:
        page = client.table(table).select(columns).order(order).range(len(rows), len(rows) + 499).execute().data or []
        rows.extend(page)
        if len(page) < 500:
            return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("query", nargs="?")
    parser.add_argument("--model", type=Path, default=MODEL_PATH)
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
        building_types = {r["type_id"]: r["type_name"] for r in read_all(client, "building_type", "type_id")}
    except Exception as error:
        parser.exit(1, f"Could not read Supabase ({type(error).__name__}). Check network and permissions.\n")
    by_id = {b["building_id"]: b for b in buildings}
    origin = (args.lat, args.lon) if args.lat is not None else None

    def show(query):
        if not query.strip():
            return
        scores = model.predict_proba([query])[0]
        index = int(scores.argmax())
        target = str(model.classes_[index])
        confidence = float(scores[index])
        print(f"\nModel target: {target}; score: {confidence:.3f} (uncalibrated)")
        matches, scope = find_locations(
            query,
            target,
            buildings,
            locations,
            types,
            building_types=building_types,
            confidence=confidence,
        )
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
            meters, approximate = distance_meters(origin, row, building) if origin else (None, False)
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
