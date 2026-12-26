#!/usr/bin/env python3
"""
Selects a balanced ~143-video sample across all 4 editing profiles from
scripts/style_dataset/output/catalog.json and splits it into 3 load-balanced shards
for parallel extraction with StyleDatasetCLI.
"""
import json
from collections import defaultdict
from pathlib import Path

OUT_DIR = Path(__file__).resolve().parent / "output"
CATALOG_PATH = OUT_DIR / "catalog.json"

TARGETS = {
    "reel_social": 45,
    "spot_recap": 40,
    "trailer_eventi": 42,
    "film_eventi": 16,
}

MAX_FILM_MUSIC_SEC = 420.0
NUM_SHARDS = 3


def stratified_pick(items, target_n, preferred_dur_range=None, prefer_low_res=False):
    if len(items) <= target_n:
        return list(items)

    pool = list(items)
    # Filter to preferred duration range first if enough items exist
    if preferred_dur_range is not None:
        lo, hi = preferred_dur_range
        in_range = [x for x in pool if lo <= x["duration"] <= hi]
        if len(in_range) >= target_n:
            pool = in_range
        elif len(in_range) > 0:
            # Keep all in-range, top up from outside closest to range
            outside = [x for x in pool if not (lo <= x["duration"] <= hi)]
            outside.sort(key=lambda x: min(abs(x["duration"] - lo), abs(x["duration"] - hi)))
            pool = in_range + outside

    # Group by root
    by_root = defaultdict(list)
    for it in pool:
        by_root[it["root"]].append(it)

    # Sort inside each root: prefer <=1920px if requested, then spread across durations
    for root, arr in by_root.items():
        if prefer_low_res:
            arr.sort(key=lambda x: (0 if max(x["width"], x["height"]) <= 1920 else 1, x["duration"], x["rel_path"]))
        else:
            arr.sort(key=lambda x: (x["duration"], x["rel_path"]))

    roots = sorted(by_root.keys(), key=lambda r: (len(by_root[r]), r))

    # Evenly sample inside each root bucket using round-robin cursor picking spread across duration
    # First pick quota per root (water-filling so small roots are fully represented)
    remaining = target_n
    quotas = {}
    roots_left = list(roots)
    while roots_left and remaining > 0:
        fair = max(1, remaining // len(roots_left))
        progressed = False
        next_left = []
        for r in roots_left:
            avail = len(by_root[r])
            if avail <= fair:
                quotas[r] = avail
                remaining -= avail
                progressed = True
            else:
                next_left.append(r)
        if not progressed:
            # Distribute evenly among remaining roots
            base = remaining // len(next_left)
            extra = remaining % len(next_left)
            for idx, r in enumerate(sorted(next_left)):
                quotas[r] = base + (1 if idx < extra else 0)
            remaining = 0
            break
        roots_left = next_left

    chosen = []
    for r in sorted(quotas.keys()):
        q = quotas[r]
        arr = by_root[r]
        if prefer_low_res:
            # Take <=1920 first if enough, then spread by duration
            low_res = [x for x in arr if max(x["width"], x["height"]) <= 1920]
            if len(low_res) >= q:
                arr = sorted(low_res, key=lambda x: (x["duration"], x["rel_path"]))
            else:
                high_res = [x for x in arr if max(x["width"], x["height"]) > 1920]
                arr = sorted(low_res, key=lambda x: (x["duration"], x["rel_path"])) + sorted(high_res, key=lambda x: (x["duration"], x["rel_path"]))
                chosen.extend(arr[:q])
                continue
        if q >= len(arr):
            chosen.extend(arr)
        elif q == 1:
            chosen.append(arr[len(arr) // 2])
        else:
            for i in range(q):
                idx = int(round(i * (len(arr) - 1) / (q - 1)))
                chosen.append(arr[idx])

    return chosen[:target_n]


def estimated_cost_sec(item):
    if item["profile"] == "film_eventi":
        return min(item["duration"], MAX_FILM_MUSIC_SEC) * 1.15 + 15.0
    return item["duration"] * 0.45 + 3.0


def main():
    with open(CATALOG_PATH, "r", encoding="utf-8") as f:
        catalog = json.load(f)

    items = [it for it in catalog["canonical"] if not it.get("flagged_non_montage", False)]
    by_profile = defaultdict(list)
    for it in items:
        by_profile[it["profile"]].append(it)

    selected = []
    selected.extend(stratified_pick(by_profile["reel_social"], TARGETS["reel_social"], preferred_dur_range=(10.0, 32.0)))
    selected.extend(stratified_pick(by_profile["spot_recap"], TARGETS["spot_recap"], preferred_dur_range=(33.0, 110.0)))
    selected.extend(stratified_pick(by_profile["trailer_eventi"], TARGETS["trailer_eventi"]))
    selected.extend(stratified_pick(by_profile["film_eventi"], TARGETS["film_eventi"], prefer_low_res=True))

    selected.sort(key=lambda x: (x["profile"], x["root"], x["rel_path"]))

    # Save master balanced sample
    balanced_path = OUT_DIR / "balanced_sample.json"
    with open(balanced_path, "w", encoding="utf-8") as f:
        json.dump({"canonical": selected}, f, ensure_ascii=False, indent=2)

    # Greedy LPT load-balancing across 3 shards
    shards = [[] for _ in range(NUM_SHARDS)]
    shard_loads = [0.0 for _ in range(NUM_SHARDS)]
    for it in sorted(selected, key=estimated_cost_sec, reverse=True):
        min_idx = min(range(NUM_SHARDS), key=lambda i: shard_loads[i])
        shards[min_idx].append(it)
        shard_loads[min_idx] += estimated_cost_sec(it)

    for i in range(NUM_SHARDS):
        sp = OUT_DIR / f"balanced_shard_{i}.json"
        with open(sp, "w", encoding="utf-8") as f:
            json.dump({"canonical": shards[i]}, f, ensure_ascii=False, indent=2)

    print("=== BALANCED SAMPLE SUMMARY ===")
    print(f"Total selected: {len(selected)} videos")
    for p in ["reel_social", "spot_recap", "trailer_eventi", "film_eventi"]:
        sub = [x for x in selected if x["profile"] == p]
        roots = defaultdict(int)
        for x in sub:
            roots[x["root"]] += 1
        eff_min = sum(min(x["duration"], MAX_FILM_MUSIC_SEC) if p == "film_eventi" else x["duration"] for x in sub) / 60.0
        print(f"  - {p}: {len(sub)} videos (~{eff_min:.1f} min effective) | roots={dict(sorted(roots.items()))}")

    print("\n=== SHARDS (LPT load-balanced) ===")
    for i in range(NUM_SHARDS):
        pcounts = defaultdict(int)
        for x in shards[i]:
            pcounts[x["profile"]] += 1
        print(f"  - shard_{i}: {len(shards[i])} videos | est={shard_loads[i]/60.0:.1f} min | {dict(sorted(pcounts.items()))}")


if __name__ == "__main__":
    main()
