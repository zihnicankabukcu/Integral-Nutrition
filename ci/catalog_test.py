"""Cross-check the production catalog without logging any source rows."""
from pathlib import Path
import decimal
import sqlite3

catalog = Path("App/Resources/food_database.sqlite")
with sqlite3.connect(catalog.resolve().as_uri() + "?mode=ro", uri=True) as db:
    assert db.execute("PRAGMA integrity_check").fetchone() == ("ok",)
    rows = db.execute("SELECT * FROM foods").fetchall()
    fields = [row[1] for row in db.execute("PRAGMA table_info(foods)")]
assert len(fields) == 42 and fields[:3] == ["ID", "DURUM", "YEMEK ADI / VERİLER"]
assert len(rows) == 2300
assert sorted(r[0] for r in rows) == [f"G{i:05d}" for i in range(1, 2301)]
assert sum(v is None for r in rows for v in r) == 9888
assert all(decimal.Decimal(v).is_finite() and decimal.Decimal(v) >= 0 for r in rows for v in r[3:] if v is not None)
assert {r[0] for r in rows if "1 KAPSÜL BAZINDA" in r[1]} == {"G01852", "G01853"}
print("PASS: 2,300 unique codes, 42 columns, 79,812 numeric values, 9,888 unknowns")
