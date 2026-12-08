from pathlib import Path
import sys
import warnings

from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.main import app
from app.routes import campus as campus_routes
from app.services.ml_search import MODEL_PATH, get_search_model, search_campus_with_model


BUILDINGS = [
    {
        "building_id": 1,
        "building_name": "CCSICT Building",
        "building_code": "CCSICT",
        "type_id": 1,
        "latitude": 16.7200,
        "longitude": 121.6900,
        "status": "active",
    },
    {
        "building_id": 2,
        "building_name": "Administration Building",
        "building_code": "Admin",
        "type_id": 2,
        "latitude": 16.7210,
        "longitude": 121.6910,
        "status": "active",
    },
    {
        "building_id": 7,
        "building_name": "Main Library",
        "building_code": "LIB",
        "type_id": 4,
        "latitude": 16.7215,
        "longitude": 121.6915,
        "status": "active",
    },
    {
        "building_id": 64,
        "building_name": "College of Engineering",
        "building_code": "COE",
        "type_id": 1,
        "latitude": 16.7220,
        "longitude": 121.6920,
        "status": "active",
    },
]

LOCATIONS = [
    {
        "location_id": 10,
        "building_id": 1,
        "floor_id": 1,
        "type_id": 4,
        "location_name": "Male Restroom",
        "location_code": "CR-M1",
        "latitude": None,
        "longitude": None,
        "status": "active",
    },
    {
        "location_id": 20,
        "building_id": 2,
        "floor_id": 1,
        "type_id": 3,
        "location_name": "Cashiering Office",
        "location_code": "CASH-01",
        "latitude": 16.7211,
        "longitude": 121.6911,
        "status": "active",
    },
    {
        "location_id": 25,
        "building_id": 2,
        "floor_id": 2,
        "type_id": 3,
        "location_name": "Culture and the Arts Office",
        "location_code": "CAO-01",
        "latitude": None,
        "longitude": None,
        "status": "active",
    },
    {
        "location_id": 30,
        "building_id": 64,
        "floor_id": 2,
        "type_id": 3,
        "location_name": "Dean's Office",
        "location_code": "COE-DEAN",
        "latitude": None,
        "longitude": None,
        "status": "active",
    },
    {
        "location_id": 40,
        "building_id": 64,
        "floor_id": 2,
        "type_id": 1,
        "location_name": "New Drawing Room",
        "location_code": "COE-DRW",
        "latitude": None,
        "longitude": None,
        "status": "active",
    },
]

FLOORS = {1: 0, 2: 2}
LOCATION_TYPES = {1: "Room", 2: "Laboratory", 3: "Office", 4: "Restroom"}
BUILDING_TYPES = {1: "College", 2: "Administration", 4: "Facility"}


def test_model_loads_without_sklearn_version_warnings():
    get_search_model.cache_clear()
    with warnings.catch_warnings(record=True) as caught:
        warnings.simplefilter("always")
        get_search_model()
    assert not caught, f"Unexpected warnings loading model: {[str(w.message) for w in caught]}"


def test_model_resolves_natural_language_questions_without_keywords():
    assert MODEL_PATH.is_file()

    tuition = search_campus_with_model(
        "Where can I pay for tuition?",
        BUILDINGS,
        LOCATIONS,
        FLOORS,
        LOCATION_TYPES,
        building_types=BUILDING_TYPES,
        origin=(16.7205, 121.6905),
    )
    assert tuition["target"] == "cashier"
    assert [r["roomId"] for r in tuition["results"]] == ["20"]

    restroom = search_campus_with_model(
        "Where is the nearest CR in CCSICT?",
        BUILDINGS,
        LOCATIONS,
        FLOORS,
        LOCATION_TYPES,
        building_types=BUILDING_TYPES,
        origin=(16.7205, 121.6905),
    )
    assert restroom["target"] == "restroom"
    assert [r["roomId"] for r in restroom["results"]] == ["10"]

    dean = search_campus_with_model(
        "Where is the dean's office in COE?",
        BUILDINGS,
        LOCATIONS,
        FLOORS,
        LOCATION_TYPES,
        building_types=BUILDING_TYPES,
    )
    assert dean["target"] == "dean_office"
    assert [r["roomId"] for r in dean["results"]] == ["30"]


def test_prefix_unknown_and_generic_preposition_queries():
    lib = search_campus_with_model(
        "lib",
        BUILDINGS,
        LOCATIONS,
        FLOORS,
        LOCATION_TYPES,
        building_types=BUILDING_TYPES,
    )
    assert [r["buildingId"] for r in lib["results"]] == ["7"]

    gibberish = search_campus_with_model(
        "asdfghjkl",
        BUILDINGS,
        LOCATIONS,
        FLOORS,
        LOCATION_TYPES,
        building_types=BUILDING_TYPES,
    )
    assert gibberish["results"] == []

    in_campus = search_campus_with_model(
        "restroom in campus",
        BUILDINGS,
        LOCATIONS,
        FLOORS,
        LOCATION_TYPES,
        building_types=BUILDING_TYPES,
    )
    assert in_campus["target"] == "restroom"
    assert [r["roomId"] for r in in_campus["results"]] == ["10"]

    culture = search_campus_with_model(
        "office of culture and the arts",
        BUILDINGS,
        LOCATIONS,
        FLOORS,
        LOCATION_TYPES,
        building_types=BUILDING_TYPES,
    )
    assert [r["roomId"] for r in culture["results"]] == ["25"]


def test_direct_room_name_and_unknown_building_constraint():
    named = search_campus_with_model(
        "New Drawing Room",
        BUILDINGS,
        LOCATIONS,
        FLOORS,
        LOCATION_TYPES,
        building_types=BUILDING_TYPES,
    )
    assert [r["roomId"] for r in named["results"]] == ["40"]

    unknown = search_campus_with_model(
        "Where is the dean's office in UnknownBuilding?",
        BUILDINGS,
        LOCATIONS,
        FLOORS,
        LOCATION_TYPES,
        building_types=BUILDING_TYPES,
    )
    assert unknown["results"] == []


def test_campus_search_endpoint_uses_ttl_cache(monkeypatch):
    calls = {"count": 0}
    campus_routes._search_catalog_cache = None
    campus_routes._search_catalog_expires_at = 0.0

    def fake_routing_rows(table, columns, order):
        calls["count"] += 1
        if table == "building":
            return BUILDINGS
        if table == "location":
            return LOCATIONS
        if table == "floor":
            return [{"floor_id": k, "floor_number": v} for k, v in FLOORS.items()]
        if table == "location_type":
            return [{"type_id": k, "type_name": v} for k, v in LOCATION_TYPES.items()]
        if table == "building_type":
            return [{"type_id": k, "type_name": v} for k, v in BUILDING_TYPES.items()]
        return []

    monkeypatch.setattr(campus_routes, "routing_rows", fake_routing_rows)
    client = TestClient(app)

    r1 = client.post(
        "/campus/search",
        json={
            "query": "Where can I pay my tuition?",
            "origin": {"latitude": 16.7205, "longitude": 121.6905},
        },
    )
    assert r1.status_code == 200
    assert r1.json()["results"][0]["roomId"] == "20"
    assert calls["count"] == 5

    r2 = client.post("/campus/search", json={"query": "lib"})
    assert r2.status_code == 200
    assert r2.json()["results"][0]["buildingId"] == "7"
    # Second request uses cached catalog instead of querying 5 tables again.
    assert calls["count"] == 5
