import csv
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as f:
    rows = list(csv.DictReader(f))
print("columns:", list(rows[0].keys()) if rows else None)
print("rows:", len(rows))
for r in rows:
    print("  row:", {k: (v if len(v) < 70 else v[:67] + "...") for k, v in r.items()})

expected_cols = ["file", "method", "text", "seconds", "mem_mb", "segments", "error"]
if list(rows[0].keys()) != expected_cols:
    raise SystemExit("unexpected columns: " + str(list(rows[0].keys())))

methods = ["T2", "T6", "C4", "A1rt"]
if len(rows) != 12:
    raise SystemExit(f"expected 12 rows (4 methods x (__load__ + 2 files)), got {len(rows)}")
for i, method in enumerate(methods):
    block = rows[i * 3:(i + 1) * 3]
    if [r["file"] for r in block] != ["__load__", "1m/en_01.wav", "2m/zh_01.wav"]:
        raise SystemExit(f"{method} block files unexpected: " + str([r["file"] for r in block]))
    if any(r["method"] != method for r in block):
        raise SystemExit(f"{method} block method mismatch")
    if not block[0]["seconds"].strip():
        raise SystemExit(f"{method} __load__ missing seconds")
    if not block[0]["mem_mb"].strip():
        raise SystemExit(f"{method} __load__ missing mem_mb")

for r in rows:
    if r["file"] == "__load__":
        continue
    method = r["method"]
    if not r["mem_mb"].strip():
        raise SystemExit("missing mem_mb in " + r["file"])
    if method in ("T2", "T6"):
        if r["error"].strip():
            raise SystemExit(f"{method} unexpected error: {r['error']}")
        if not r["text"].strip():
            raise SystemExit(f"{method} empty text")
        if not r["seconds"].strip():
            raise SystemExit(f"{method} missing seconds")
        if r["segments"].strip():
            raise SystemExit(f"{method} segments should be empty")
    elif method == "C4":
        if r["error"].strip():
            raise SystemExit(f"C4 unexpected error: {r['error']}")
        if not r["seconds"].strip():
            raise SystemExit("C4 missing seconds")
        if not r["segments"].strip().isdigit():
            raise SystemExit("C4 segments should be integer: " + r["segments"])
        segs = int(r["segments"])
        if segs > 0 and not r["text"].strip():
            raise SystemExit("C4 has segments but empty text")
        if segs == 0:
            print("  note: C4 VAD produced 0 segments for", r["file"], "(empty text allowed)")
    else:
        # A1rt：模拟器上 SpeechTranscriber 可能不可用（error 非空），允许；有文字时必须带 seconds
        if r["error"].strip():
            print("  note: A1rt error row:", r["error"])
        else:
            if not r["seconds"].strip():
                raise SystemExit("A1rt missing seconds")
        if r["segments"].strip():
            raise SystemExit("A1rt segments should be empty")
print("CSV structure OK")
