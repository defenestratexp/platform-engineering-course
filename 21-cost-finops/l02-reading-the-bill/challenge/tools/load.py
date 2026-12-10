#!/usr/bin/env python3
"""Loads a billing export (JSON Lines, one row per line) into a SQLite database.

    python3 tools/load.py data/billing_export.jsonl work/bill.db

Creates table `export` (one JSON document per row, column `j`) and view `billing`, whose
columns mirror the top-level fields of the Cloud Billing export to BigQuery. Nested
fields stay JSON: read them with ->> (service ->> 'description'), and expand repeated
fields with json_each (the SQLite equivalent of BigQuery's UNNEST).
"""
import os, sqlite3, sys

src, dst = sys.argv[1], sys.argv[2]
if os.path.exists(dst):
    os.remove(dst)
db = sqlite3.connect(dst)
db.execute("CREATE TABLE export (j TEXT NOT NULL)")
with open(src) as f:
    db.executemany("INSERT INTO export VALUES (?)", ((l,) for l in f if l.strip()))
cols = ["billing_account_id", "service", "sku", "usage_start_time", "usage_end_time",
        "project", "labels", "system_labels", "location", "export_time", "cost", "currency",
        "currency_conversion_rate", "usage", "credits", "invoice", "cost_type",
        "adjustment_info"]
db.execute("CREATE VIEW billing AS SELECT " +
           ", ".join(f"j -> '$.{c}' AS {c}" if c not in ("cost", "currency_conversion_rate",
                     "billing_account_id", "usage_start_time", "usage_end_time", "export_time",
                     "currency", "cost_type")
                     else f"j ->> '$.{c}' AS {c}" for c in cols) +
           " FROM export")
db.commit()
n = db.execute("SELECT COUNT(*) FROM export").fetchone()[0]
print(f"loaded {n} rows into {dst} (table export, view billing)")
