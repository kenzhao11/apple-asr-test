import csv
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    rows = list(csv.DictReader(f))
print("rows:", len(rows))
print("methods:", sorted({r["method"] for r in rows}))
print("files:", sorted({r["file"] for r in rows}))
ok = [r for r in rows if not (r.get("error") or "").strip()]
err = [r for r in rows if (r.get("error") or "").strip()]
print("ok:", len(ok), "error:", len(err))
for r in err[:8]:
    print("  error row:", r["file"], r["method"], (r["error"] or "")[:160])
if len(rows) != 8:
    raise SystemExit(f"expected 8 rows, got {len(rows)}")
if sorted({r["method"] for r in rows}) != ["A1", "A2", "B", "C"]:
    raise SystemExit("unexpected methods: " + str(sorted({r["method"] for r in rows})))
print("CSV structure OK")
