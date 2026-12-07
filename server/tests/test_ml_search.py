from pathlib import Path
import sys

from fastapi.testclient import TestClient

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from app.main import app
from app.routes import campus as campus_routes
from app.services.ml_search import MODEL_PATH, search_campus_with_model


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
BUILDING_TYPES = {1: "College", 2: "Administration"}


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


def test_campus_search_endpoint_returns_ml_results(monkeypatch):
    def fake_routing_rows(table, columns, order):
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
    resp = client.post(
        "/campus/search",
        json={
            "query": "Where can I pay my tuition?",
            "origin": {"latitude": 16.7205, "longitude": 121.6905},
        },
    )
    assert resp.status_code == 200
    payload = resp.json()
    assert payload["target"] == "cashier"
    assert payload["results"][0]["roomId"] == "20"
    assert payload["results"][0]["buildingId"] == "2"
