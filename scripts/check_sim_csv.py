import csv
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    rows = list(csv.DictReader(f))
print("columns:", list(rows[0].keys()) if rows else None)
print("rows:", len(rows))
for r in rows:
    print("  row:", {k: (v if len(v) < 80 else v[:77] + "...") for k, v in r.items()})
methods = sorted({r["method"] for r in rows})
files = [r["file"] for r in rows]
print("methods:", methods)
print("files:", files)
ok = [r for r in rows if not (r.get("error") or "").strip()]
err = [r for r in rows if (r.get("error") or "").strip()]
print("ok:", len(ok), "error:", len(err))
if list(rows[0].keys()) != ["file", "method", "text", "seconds", "mem_mb", "error"]:
    raise SystemExit("unexpected columns: " + str(list(rows[0].keys())))
if methods != ["F"]:
    raise SystemExit("unexpected methods: " + str(methods))
if "__load__" not in files:
    raise SystemExit("missing __load__ row")
if len(rows) != 3:
    raise SystemExit(f"expected 3 rows (__load__ + 2 files), got {len(rows)}")
for r in rows:
    if r["file"] == "__load__":
        if not r["seconds"].strip():
            raise SystemExit("__load__ missing seconds")
    else:
        if r["method"] != "F":
            raise SystemExit("non-F method row")
for r in rows:
    if not r["mem_mb"].strip():
        raise SystemExit("missing mem_mb in " + r["file"])
print("CSV structure OK")
