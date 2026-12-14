#!/usr/bin/env python3
"""Measure fresh Cove processes with deterministic A4 PDFs on macOS."""
import argparse
import json
import math
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def measure(cove, pdf, count, desktop):
    flag = "--reader-benchmark" if desktop else "--benchmark-core"
    env = os.environ.copy()
    # Match DispatchTime's boot-relative clock. Older Python monotonic_ns starts at process launch.
    env["COVE_START_NS"] = str(time.clock_gettime_ns(time.CLOCK_UPTIME_RAW))
    result = subprocess.run([cove, flag, pdf], env=env, text=True, stdout=subprocess.PIPE,
                            check=True, timeout=45)
    metrics = json.loads(result.stdout)
    if not all(math.isfinite(x) and x >= 0 for x in metrics.values()) or metrics["peak_rss_bytes"] <= 0:
        raise ValueError(metrics)
    elapsed = (time.clock_gettime_ns(time.CLOCK_UPTIME_RAW) - int(env["COVE_START_NS"])) / 1e6
    if metrics["launch_to_screen_ms" if desktop else "process_to_bitmap_ms"] > elapsed:
        raise ValueError("Reported time exceeds process lifetime")
    if desktop:
        if metrics["launch_to_screen_ms"] < metrics["launch_callback_ms"] + metrics["open_to_screen_ms"]:
            raise ValueError(metrics)
    elif (metrics["pages"] != count or metrics["process_to_bitmap_ms"] < metrics["open_to_bitmap_ms"]
          or not 0 < metrics["cache_bytes"] <= metrics["cache_limit_bytes"]):
        raise ValueError(metrics)
    return metrics


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cove", type=Path, help="Cove executable inside the Release bundle")
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--vector", action="store_true", help="Add 1000 rectangles per page")
    parser.add_argument("--desktop", action="store_true", help="Measure AppKit launch and first screen")
    args = parser.parse_args()
    if args.runs < 1 or not args.cove.is_file():
        parser.error("Supply an existing Cove executable and a positive run count")
    with tempfile.TemporaryDirectory() as directory:
        for count in ([100] if args.desktop else [100, 500]):
            pdf = Path(directory) / f"{count}.pdf"
            subprocess.run([sys.executable, ROOT / "Tests/fixtures/make_fixture.py", "--a4",
                            "--pages", str(count), "--output", pdf, *(["--vector"] if args.vector else [])], check=True, stdout=subprocess.DEVNULL)
            runs = [measure(args.cove.resolve(), pdf, count, args.desktop) for _ in range(args.runs)]
            median = {key: statistics.median(run[key] for run in runs) for key in runs[0]}
            print(json.dumps(dict(mode="desktop" if args.desktop else "core", pages=count,
                                  vector=args.vector, median=median, max_rss_bytes=max(run["peak_rss_bytes"] for run in runs),
                                  runs=runs)), flush=True)


if __name__ == "__main__":
    try:
        main()
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        sys.exit(f"Benchmark failed. {error}")
