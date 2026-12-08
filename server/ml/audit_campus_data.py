"""Read-only campus metadata snapshot; excludes accounts and media contents."""
import json
import os
from pathlib import Path
from dotenv import load_dotenv
from supabase import create_client

BASE = Path(__file__).resolve().parent
load_dotenv(BASE.parent / ".env")
client = create_client(os.environ["SUPABASE_URL"], os.environ["SUPABASE_KEY"])
result = {}
for table, key in [("building", "building_id"), ("location", "location_id"),
                   ("floor", "floor_id"), ("location_type", "type_id")]:
    rows = []
    while True:
        page = client.table(table).select("*").order(key).range(len(rows), len(rows)+499).execute().data or []
        rows.extend(page)
        if len(page) < 500:
            break
    # Omit embedded images if any old schema includes them.
    result[table] = [{k: v for k, v in row.items() if k not in
                      {"content", "photo", "image", "image_data", "photo_data"}}
                     for row in rows]
out = BASE / "audit"
out.mkdir(exist_ok=True)
(out / "campus_snapshot.json").write_text(json.dumps(result, indent=2, ensure_ascii=False), encoding="utf-8")
for table, rows in result.items():
    print(table, len(rows), "columns:", list(rows[0]) if rows else [])
