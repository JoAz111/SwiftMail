#!/usr/bin/env python3
"""Summarize external video frame counts. No app launch or desktop access."""
import argparse
import csv
import math
import statistics
from pathlib import Path

COLUMNS = ["scenario", "trial", "start_frame", "visible_frame", "camera_fps", "display_hz", "outcome"]
EXPECTED = {"dock": 20, "selection": 100, "warm_open": 50}


def create(path):
    with path.open("x", newline="", encoding="utf-8") as output:
        rows = csv.writer(output)
        rows.writerow(COLUMNS)
        for name, count in EXPECTED.items():
            for trial in range(1, count + 1):
                rows.writerow([name, trial, "", "", "", "", ""])


def summarize(path):
    samples = {name: [] for name in EXPECTED}
    failures = {name: 0 for name in EXPECTED}
    seen = set()
    hz = None
    with path.open(encoding="utf-8-sig", newline="") as source:
        reader = csv.DictReader(source)
        if reader.fieldnames != COLUMNS:
            raise ValueError("Unexpected CSV header")
        for row in reader:
            name, trial = row["scenario"], int(row["trial"])
            if name not in EXPECTED or trial < 1 or (name, trial) in seen:
                raise ValueError(f"Invalid or duplicate trial at line {reader.line_num}")
            seen.add((name, trial))
            outcome = row["outcome"].strip().lower()
            if not outcome:
                continue
            if outcome in {"miss", "wrong", "hang"}:
                failures[name] += 1
                continue
            if outcome != "ok":
                raise ValueError(f"Unknown outcome at line {reader.line_num}")
            start, end = int(row["start_frame"]), int(row["visible_frame"])
            fps, display = float(row["camera_fps"]), float(row["display_hz"])
            if not (0 <= start <= end and math.isfinite(fps) and fps >= display * 2 and display > 0):
                raise ValueError(f"Invalid frame range or capture rate at line {reader.line_num}")
            if hz is not None and display != hz:
                raise ValueError("Use one CSV per display refresh rate")
            hz = display
            samples[name].append(1000 * (end - start) / fps)
    for name, target in EXPECTED.items():
        values = sorted(samples[name])
        count = len(values)
        prefix = f"{name}   valid {count}/{target}   failures {failures[name]}"
        if not values:
            print(prefix, "  unmeasured")
            continue
        limit = {"dock": 500, "selection": 2000 / hz, "warm_open": 100}[name]
        p95 = values[math.ceil(0.95 * count) - 1]
        verdict = "within target" if p95 <= limit else "over target"
        if failures[name]:
            verdict = "failed interaction"
        elif count < target:
            verdict = "incomplete"
        print(f"{prefix}   median {statistics.median(values):.1f}   p95 {p95:.1f}"
              f"   worst {values[-1]:.1f}   target {limit:.1f} ms   {verdict}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--prepare", action="store_true", help="Create an empty run sheet without overwriting one")
    args = parser.parse_args()
    try:
        (create if args.prepare else summarize)(args.csv)
    except (OSError, ValueError) as error:
        parser.error(str(error))
