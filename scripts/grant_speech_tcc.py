import os
import sqlite3
import sys
import time

udid = sys.argv[1]
bundle = sys.argv[2]
db = os.path.expanduser(
    os.path.join("~/Library/Developer/CoreSimulator/Devices", udid, "data/Library/TCC/TCC.db")
)
print("TCC db:", db, "exists:", os.path.exists(db))
if not os.path.exists(db):
    print("TCC.db not found; skipping pre-grant")
    sys.exit(0)

con = sqlite3.connect(db)
cur = con.cursor()
try:
    cols = [r[1] for r in cur.execute("PRAGMA table_info(access)")]
    print("access columns:", cols)
    now = int(time.time())
    row = {
        "service": "kTCCServiceSpeechRecognition",
        "client": bundle,
        "client_type": 0,
        "auth_value": 2,
        "auth_reason": 4,
        "auth_version": 1,
        "indirect_object_identifier": "UNUSED",
        "flags": 0,
        "last_modified": now,
    }
    row = {k: v for k, v in row.items() if k in cols}
    cols_sql = ", ".join(row.keys())
    qs = ", ".join(["?"] * len(row))
    cur.execute(f"INSERT OR REPLACE INTO access ({cols_sql}) VALUES ({qs})", list(row.values()))
    con.commit()
    print(
        "granted rows:",
        cur.execute(
            "SELECT service, client, auth_value FROM access WHERE client=?", (bundle,)
        ).fetchall(),
    )
except Exception as e:
    print("TCC insert failed:", type(e).__name__, e)
    try:
        print(
            "schema:",
            cur.execute("SELECT sql FROM sqlite_master WHERE name='access'").fetchall(),
        )
    except Exception as e2:
        print("schema err", e2)
finally:
    con.close()
