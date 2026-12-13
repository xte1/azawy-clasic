# يحمّل صور 360 حقيقية (CC0) من polyhaven.com أثناء البناء
# الخمس الأولى بأسماء ثابتة، ثم 25 منظراً حقيقياً يُختارون تلقائياً من قائمة Polyhaven
# (الأكثر تحميلاً في فئة المناظر الخارجية) فتصبح p1.jpg ... p25.jpg
import json, subprocess, urllib.request, os, sys

SCENES = {
    "beach": "ballito_rocky_beach",
    "sunrise": "salt_rock_beach_sunrise",
    "lake": "lake_pier",
    "stars": "qwantani_night",
    "hall": "ballroom",
}
EXTRA = 25

def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": "azawy-vision-build"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return r.read()

def fetch(name, asset):
    path = f"Environments/{name}.jpg"
    if os.path.exists(path):  # صورتك الخاصة لها الأولوية
        return True
    try:
        info = json.loads(get(f"https://api.polyhaven.com/files/{asset}"))
        with open(path, "wb") as f:
            f.write(get(info["tonemapped"]["url"]))
        subprocess.run(["sips", "-z", "2048", "4096", "-s", "formatOptions", "80", path], check=True)
        print("OK", name, asset)
        return True
    except Exception as e:  # لا نفشل البناء بسبب صورة واحدة
        print("FAIL", name, asset, e, file=sys.stderr)
        if os.path.exists(path):
            os.remove(path)
        return False

for name, asset in SCENES.items():
    fetch(name, asset)

# مناظر إضافية حقيقية
try:
    assets = json.loads(get("https://api.polyhaven.com/assets?t=hdris&c=outdoor"))
except Exception as e:
    print("FAIL list", e, file=sys.stderr)
    assets = {}
used = set(SCENES.values())
ranked = sorted(
    (k for k in assets if k not in used and "studio" not in assets[k].get("categories", [])),
    key=lambda k: -assets[k].get("download_count", 0),
)
n = 0
for asset in ranked:
    if n >= EXTRA:
        break
    if fetch(f"p{n + 1}", asset):
        n += 1
print(f"extra scenes: {n}")
