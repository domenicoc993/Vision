#!/usr/bin/env python3
"""
Builds a deduplicated video catalog and selects 5 calibration samples
from /Volumes/Lavoro B/Altro/Esportazioni for Vision's editing-style dataset.
"""
import concurrent.futures
import json
import os
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

BASE_DIR = Path("/Volumes/Lavoro B/Altro/Esportazioni")
OUT_DIR = Path(__file__).resolve().parent / "output"
OUT_DIR.mkdir(parents=True, exist_ok=True)

SHORT_ROOTS = [
    "Claudio Vitiello",
    "Clouding Studio",
    "Galiano",
    "Dueventuno",
    "Erlinda Guida",
    "Kidea",
    "Loop Studios",
]

EVENTI_ROOTS = [
    "Antonio Grillo",
    "Enzo Truppo",
    "Luigi Santonastaso",
    "Maura Gravina",
    "Pietro Magliocca",
    "Raffaele Rotondo",
]

VIDEO_EXTS = {".mp4", ".mov", ".m4v", ".mkv", ".avi", ".mxf"}

VARIANT_PATTERNS = [
    r"\bcon\s+logo\b",
    r"\bno\s+logo\b",
    r"\bsenza\s+logo\b",
    r"\blogo\b",
    r"\bsottotitolat[oaie]\b",
    r"\bsottotitoli\b",
    r"\bsubbed\b",
    r"\bsubs?\b",
    r"\borizzontale\b",
    r"\bverticale\b",
    r"\bhorizontal\b",
    r"\bvertical\b",
    r"\b16\s*x\s*9\b",
    r"\b9\s*x\s*16\b",
    r"\b1080p?\b",
    r"\b2160p?\b",
    r"\b4k\b",
    r"\buhd\b",
    r"\bhd\b",
    r"\bhq\b",
    r"\blow\s*res\b",
    r"\bweb\b",
    r"\bsocial\b",
    r"\bclean\b",
    r"\bfinal\b",
    r"\bv\d+\b",
    r"\(\s*\d+\s*\)",
]

EXTRA_RE = re.compile(r"(?:^|[\s\-_.])extra(?:$|[\s\-_.])", re.IGNORECASE)
NON_MONTAGE_RE = re.compile(
    r"(infografica|what'?s\s+in\s+my\s+bag|intervista|speech|discorso|podcast|tutorial)",
    re.IGNORECASE,
)
REEL_RE = re.compile(r"\breel\b", re.IGNORECASE)


def ffprobe_video(args):
    group, root_name, full_path = args
    rel_path = os.path.relpath(full_path, str(BASE_DIR))
    parent_rel = os.path.dirname(rel_path)
    name = os.path.basename(full_path)
    ext = os.path.splitext(name)[1].lower()
    try:
        raw = subprocess.check_output(
            [
                "ffprobe",
                "-v",
                "error",
                "-show_entries",
                "format=duration,size:stream=codec_type,codec_name,width,height,r_frame_rate,avg_frame_rate",
                "-of",
                "json",
                full_path,
            ],
            stderr=subprocess.DEVNULL,
            timeout=25,
        ).decode("utf-8", errors="replace")
        info = json.loads(raw)
        fmt = info.get("format", {})
        dur = float(fmt.get("duration") or 0.0)
        size_bytes = int(fmt.get("size") or 0)
        streams = info.get("streams", [])
        v_stream = next((s for s in streams if s.get("codec_type") == "video"), None)
        has_audio = any(s.get("codec_type") == "audio" for s in streams)
        width = int(v_stream.get("width") or 0) if v_stream else 0
        height = int(v_stream.get("height") or 0) if v_stream else 0
        fps_str = (v_stream.get("avg_frame_rate") or v_stream.get("r_frame_rate") or "25/1") if v_stream else "25/1"
        if "/" in fps_str:
            num, den = fps_str.split("/", 1)
            fps = float(num) / max(1.0, float(den))
        else:
            fps = float(fps_str)
        if fps <= 1.0 or fps > 240.0:
            fps = 25.0
        return {
            "path": full_path,
            "rel_path": rel_path,
            "parent_rel": parent_rel,
            "group": group,
            "root": root_name,
            "name": name,
            "ext": ext,
            "duration": round(dur, 3),
            "size_bytes": size_bytes,
            "width": width,
            "height": height,
            "fps": round(fps, 3),
            "video_codec": (v_stream.get("codec_name") if v_stream else None),
            "has_video": v_stream is not None and width > 0 and height > 0,
            "has_audio": has_audio,
            "probe_error": None,
        }
    except Exception as e:
        return {
            "path": full_path,
            "rel_path": rel_path,
            "parent_rel": parent_rel,
            "group": group,
            "root": root_name,
            "name": name,
            "ext": ext,
            "duration": 0.0,
            "size_bytes": 0,
            "width": 0,
            "height": 0,
            "fps": 0.0,
            "video_codec": None,
            "has_video": False,
            "has_audio": False,
            "probe_error": str(e)[:200],
        }


def normalize_stem(filename: str) -> str:
    stem = os.path.splitext(filename)[0].lower()
    stem = stem.replace("_", " ").replace("-", " ")
    for pat in VARIANT_PATTERNS:
        stem = re.sub(pat, " ", stem, flags=re.IGNORECASE)
    stem = re.sub(r"\s+", " ", stem).strip()
    return stem


def is_horizontal(item) -> bool:
    return item["width"] >= item["height"]


def has_logo_or_subs(name: str) -> bool:
    low = name.lower()
    return any(tok in low for tok in ("con logo", "sottotitol", " sub.", "_sub", "-sub"))


def is_no_logo(name: str) -> bool:
    low = name.lower()
    return "no logo" in low or "senza logo" in low


def representative_rank(item):
    """Higher tuple is better canonical representative."""
    max_dim = max(item["width"], item["height"])
    horiz_score = 1 if is_horizontal(item) else 0
    clean_score = 2 if is_no_logo(item["name"]) else (0 if has_logo_or_subs(item["name"]) else 1)
    res_score = 2 if (1000 <= max_dim <= 2000) else (1 if max_dim > 2000 else 0)
    ext_score = 1 if item["ext"] in (".mp4", ".mov") else 0
    # Prefer smaller file among same quality tier for faster decode
    size_score = -item["size_bytes"]
    return (horiz_score, clean_score, res_score, ext_score, size_score)


def assign_profile(item) -> str:
    dur = item["duration"]
    if item["group"] == "short_social":
        if dur <= 32.0 or (dur <= 38.0 and REEL_RE.search(item["name"])):
            return "reel_social"
        return "spot_recap"
    else:
        if dur <= 240.0:
            return "trailer_eventi"
        return "film_eventi"


def common_prefix_len(a: str, b: str) -> int:
    n = min(len(a), len(b))
    i = 0
    while i < n and a[i] == b[i]:
        i += 1
    return i


def dedupe_folder(items):
    """
    Union-Find clustering inside a folder:
    - Same normalized stem AND |dur_a - dur_b| <= 1.5s
    - OR one horizontal + one vertical AND |dur_a - dur_b| <= 0.25s AND matching normalized prefix (>= 8 chars or >= 55% shorter)
    """
    n = len(items)
    parent = list(range(n))

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a, b):
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[rb] = ra

    stems = [normalize_stem(it["name"]) for it in items]

    for i in range(n):
        for j in range(i + 1, n):
            a, b = items[i], items[j]
            dd = abs(a["duration"] - b["duration"])
            if dd <= 1.5 and stems[i] == stems[j] and stems[i]:
                union(i, j)
                continue
            if dd <= 0.25 and is_horizontal(a) != is_horizontal(b):
                min_len = min(len(stems[i]), len(stems[j]))
                pref = common_prefix_len(stems[i], stems[j])
                if min_len >= 4 and (pref >= 8 or pref >= 0.55 * min_len):
                    union(i, j)

    clusters = defaultdict(list)
    for idx in range(n):
        clusters[find(idx)].append(items[idx])
    return list(clusters.values())


def pick_calibration_samples(canonical):
    """
    Select 5 balanced calibration samples across all 4 profiles:
      1. reel_social from Clouding Studio / Galiano (~12-18s)
      2. reel_social from Molteni / Dueventuno (~15-28s)
      3. spot_recap (~45-65s)
      4. trailer_eventi (~90-130s)
      5. film_eventi (~15-25m)
    """
    samples = []
    used_paths = set()

    def choose(label, pool, target_dur, prefer_fn=None):
        candidates = [it for it in pool if it["path"] not in used_paths and not it.get("flagged_non_montage")]
        if not candidates:
            candidates = [it for it in pool if it["path"] not in used_paths]
        if not candidates:
            return None
        def key(it):
            p = prefer_fn(it) if prefer_fn else 0
            return (p, abs(it["duration"] - target_dur), -representative_rank(it)[0])
        chosen = sorted(candidates, key=key)[0]
        used_paths.add(chosen["path"])
        return {
            "sample_id": label,
            "profile": chosen["profile"],
            "root": chosen["root"],
            "name": chosen["name"],
            "rel_path": chosen["rel_path"],
            "path": chosen["path"],
            "duration": chosen["duration"],
            "width": chosen["width"],
            "height": chosen["height"],
            "fps": chosen["fps"],
        }

    reels = [it for it in canonical if it["profile"] == "reel_social"]
    spots = [it for it in canonical if it["profile"] == "spot_recap"]
    trailers = [it for it in canonical if it["profile"] == "trailer_eventi"]
    films = [it for it in canonical if it["profile"] == "film_eventi"]

    s1 = choose(
        "reel_fashion_1",
        [it for it in reels if it["root"] in ("Clouding Studio", "Galiano") and 11.0 <= it["duration"] <= 20.0] or reels,
        target_dur=14.0,
        prefer_fn=lambda it: 0 if ("galiano" in it["rel_path"].lower() or "shiki" in it["rel_path"].lower()) else 1,
    )
    if s1:
        samples.append(s1)

    molteni_dueventuno = [
        it for it in reels
        if ("molteni" in it["rel_path"].lower() or it["root"] == "Dueventuno") and 12.0 <= it["duration"] <= 30.0
    ]
    s2 = choose(
        "reel_event_2",
        molteni_dueventuno or reels,
        target_dur=20.0,
        prefer_fn=lambda it: 0 if "molteni" in it["rel_path"].lower() else (1 if it["root"] == "Dueventuno" else 2),
    )
    if s2:
        samples.append(s2)

    s3 = choose(
        "spot_recap_1",
        [it for it in spots if 40.0 <= it["duration"] <= 70.0] or spots,
        target_dur=55.0,
        prefer_fn=lambda it: 0 if (is_horizontal(it) and it["width"] <= 1920 and it["root"] in ("Claudio Vitiello", "Clouding Studio", "Galiano", "Loop Studios")) else 1,
    )
    if s3:
        samples.append(s3)

    s4 = choose(
        "trailer_eventi_1",
        [it for it in trailers if 85.0 <= it["duration"] <= 135.0 and "trailer" in it["name"].lower()] or trailers,
        target_dur=105.0,
        prefer_fn=lambda it: 0 if (is_horizontal(it) and it["width"] <= 1920 and it["root"] in ("Maura Gravina", "Antonio Grillo", "Raffaele Rotondo", "Pietro Magliocca")) else 1,
    )
    if s4:
        samples.append(s4)

    s5 = choose(
        "film_eventi_1",
        [it for it in films if 800.0 <= it["duration"] <= 1600.0 and "film" in it["name"].lower()] or films,
        target_dur=1150.0,
        prefer_fn=lambda it: 0 if (is_horizontal(it) and it["width"] <= 1920 and it["root"] in ("Antonio Grillo", "Maura Gravina", "Pietro Magliocca", "Luigi Santonastaso")) else 1,
    )
    if s5:
        samples.append(s5)

    return samples


def main():
    raw_cache = OUT_DIR / "raw_inventory.json"
    use_cache = ("--refresh" not in sys.argv) and raw_cache.exists()

    if use_cache:
        print(f"Loading cached raw inventory from {raw_cache}")
        with open(raw_cache, "r", encoding="utf-8") as f:
            probed = json.load(f)
    else:
        tasks = []
        for group, roots in [("short_social", SHORT_ROOTS), ("eventi", EVENTI_ROOTS)]:
            for root_name in roots:
                root_path = BASE_DIR / root_name
                if not root_path.exists():
                    print(f"WARNING: Root not found: {root_path}", file=sys.stderr)
                    continue
                for dirpath, _, filenames in os.walk(root_path):
                    for fn in sorted(filenames):
                        if fn.startswith("._"):
                            continue
                        if os.path.splitext(fn)[1].lower() in VIDEO_EXTS:
                            tasks.append((group, root_name, os.path.join(dirpath, fn)))
        print(f"Found {len(tasks)} video files. Probing with ffprobe (8 workers)...")
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
            probed = list(ex.map(ffprobe_video, tasks))
        with open(raw_cache, "w", encoding="utf-8") as f:
            json.dump(probed, f, ensure_ascii=False, indent=2)
        print(f"Saved raw inventory cache to {raw_cache}")

    excluded = []
    valid = []
    flagged_non_montage = []

    for it in probed:
        reason = None
        if it["probe_error"]:
            reason = f"probe_error: {it['probe_error']}"
        elif not it["has_video"]:
            reason = "no_video"
        elif not it["has_audio"]:
            reason = "no_audio"
        elif it["duration"] < 5.0:
            reason = "too_short_lt_5s"
        elif it["group"] == "eventi" and EXTRA_RE.search(it["name"]):
            reason = "eventi_extra"
        if reason:
            ex_item = dict(it)
            ex_item["exclude_reason"] = reason
            excluded.append(ex_item)
            continue

        item_copy = dict(it)
        if NON_MONTAGE_RE.search(it["rel_path"]):
            item_copy["flagged_non_montage"] = True
            flagged_non_montage.append(item_copy["rel_path"])
        else:
            item_copy["flagged_non_montage"] = False
        valid.append(item_copy)

    # Group by (group, parent_rel) for deduplication
    by_folder = defaultdict(list)
    for it in valid:
        by_folder[(it["group"], it["parent_rel"])].append(it)

    canonical = []
    duplicate_clusters = []
    total_duplicates_dropped = 0

    for (group, parent_rel), items in sorted(by_folder.items()):
        clusters = dedupe_folder(items)
        for cl in clusters:
            cl_sorted = sorted(cl, key=representative_rank, reverse=True)
            rep = dict(cl_sorted[0])
            rep["profile"] = assign_profile(rep)
            rep["variant_count"] = len(cl_sorted)
            rep["variants"] = [v["name"] for v in cl_sorted[1:]]
            canonical.append(rep)
            if len(cl_sorted) > 1:
                total_duplicates_dropped += len(cl_sorted) - 1
                duplicate_clusters.append({
                    "parent_rel": parent_rel,
                    "chosen": rep["name"],
                    "dropped": [v["name"] for v in cl_sorted[1:]],
                    "profile": rep["profile"],
                    "duration": rep["duration"],
                })

    canonical.sort(key=lambda x: (x["profile"], x["root"], x["rel_path"]))

    # Stats
    profile_counts = defaultdict(int)
    profile_durations = defaultdict(float)
    root_counts = defaultdict(int)
    exclude_reasons = defaultdict(int)
    for it in canonical:
        profile_counts[it["profile"]] += 1
        profile_durations[it["profile"]] += it["duration"]
        root_counts[f"{it['group']}:{it['root']}"] += 1
    for ex in excluded:
        exclude_reasons[ex["exclude_reason"].split(":")[0]] += 1

    summary = {
        "total_scanned": len(probed),
        "total_valid_before_dedupe": len(valid),
        "total_excluded": len(excluded),
        "exclude_reasons": dict(sorted(exclude_reasons.items())),
        "total_duplicates_dropped": total_duplicates_dropped,
        "total_canonical": len(canonical),
        "total_flagged_non_montage_in_valid": len(flagged_non_montage),
        "profile_counts": dict(sorted(profile_counts.items())),
        "profile_total_minutes": {k: round(v / 60.0, 1) for k, v in sorted(profile_durations.items())},
        "canonical_by_root": dict(sorted(root_counts.items())),
    }

    catalog = {
        "summary": summary,
        "canonical": canonical,
        "duplicate_clusters": duplicate_clusters,
        "excluded": excluded,
        "flagged_non_montage": flagged_non_montage,
    }

    catalog_path = OUT_DIR / "catalog.json"
    with open(catalog_path, "w", encoding="utf-8") as f:
        json.dump(catalog, f, ensure_ascii=False, indent=2)

    samples = pick_calibration_samples(canonical)
    samples_path = OUT_DIR / "calibration_samples.json"
    with open(samples_path, "w", encoding="utf-8") as f:
        json.dump(samples, f, ensure_ascii=False, indent=2)

    print("\n=== CATALOG SUMMARY ===")
    print(json.dumps(summary, indent=2, ensure_ascii=False))
    print("\n=== 5 CALIBRATION SAMPLES ===")
    for s in samples:
        print(f"  - [{s['sample_id']}] {s['profile']} | {s['duration']:.1f}s | {s['width']}x{s['height']} @ {s['fps']}fps | {s['rel_path']}")


if __name__ == "__main__":
    main()
