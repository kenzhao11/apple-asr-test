import json
import subprocess

out = subprocess.check_output(
    ["xcrun", "simctl", "list", "devices", "available", "-j"], text=True
)
data = json.loads(out)
cands = []
for runtime, devs in data["devices"].items():
    if "iOS-26" in runtime or "iOS-27" in runtime:
        for d in devs:
            if d.get("isAvailable") and d["name"].startswith("iPhone"):
                cands.append((runtime, d["name"], d["udid"]))
cands.sort()
print(cands[0][2] if cands else "")
