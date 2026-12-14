#!/usr/bin/env python3
"""Summarize a Phasma release benchmark and preserve the measurements behind every budget."""
import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def sample_load():
    """A missing or restricted load sample can never qualify a run as quiet."""
    try:
        load = os.getloadavg()
    except OSError:
        load = None
    # Count build and test processes that are working. An orphaned helper asleep at 0% CPU (left by
    # some other test run) is not load, and must not disqualify every run on this machine.
    process_list = subprocess.run(["ps", "-axo", "pcpu=,comm="], capture_output=True, text=True)
    names = {"swift-frontend", "swift-build", "swift-test", "XCBBuildService", "swiftpm-testing-helper", "xctest"}
    compilers = None
    if process_list.returncode == 0:
        compilers = 0
        for line in process_list.stdout.splitlines():
            usage, _, command = line.strip().partition(" ")
            try:
                busy = float(usage.replace(",", ".")) >= 1.0
            except ValueError:
                busy = True
            if busy and Path(command.strip()).name in names:
                compilers += 1
    cores = os.cpu_count()
    quiet = load is not None and cores is not None and load[0] < cores / 2 and compilers == 0
    return {"load_average": load, "logical_cores": cores, "build_or_test_processes": compilers, "quiet_sample": quiet}


def main(work, tests_status, shell_status, scenario):
    root = Path("Benchmarks")
    budgets = json.loads((root / "budgets.json").read_text())
    raw = work / "metrics.json"
    result = json.loads(raw.read_text()) if raw.exists() else {"metrics": {}, "errors": {"test": "No measurements written."}}
    metrics = result["metrics"]
    def read_shell(folder, log_key):
        shell = work / folder / "bench.txt"
        if not shell.exists():
            return {}
        result[log_key] = shell.read_text().splitlines()
        values = {}
        for line in result[log_key]:
            value = re.match(r"^([a-z][a-z0-9_]+):\s+([0-9.]+)(?:\s|$)", line)
            if value:
                values[value[1]] = float(value[2])
        return values

    cold = read_shell("shell", "shell_log")
    warm = read_shell("shell-warm", "shell_warm_log")
    metrics.update({"shell." + key: value for key, value in cold.items()})
    cold_launch = cold.get("cold_launch_to_window_s", cold.get("launch_to_window_s"))
    warm_launch = cold.get("warm_launch_to_window_s", warm.get("launch_to_window_s"))
    if cold_launch is not None:
        metrics["shell.cold_launch_to_window_s"] = cold_launch
        metrics["shell.launch_to_window_s"] = cold_launch
    if warm_launch is not None:
        metrics["shell.warm_launch_to_window_s"] = warm_launch

    rows = []
    for label, thresholds in budgets.items():
        if scenario and (label.startswith("M1") and scenario != "M1" or label.startswith("M2") and scenario != "M2"
                         or label.startswith("RAM") and scenario != "M1"):
            continue
        checks = []
        for metric, budget in thresholds.items():
            value = metrics.get(metric)
            direction, limit = next(iter(budget.items()))
            passes = value is not None and (value <= limit if direction == "max" else value >= limit)
            checks.append({"metric": metric, "goal": budget, "measured": value,
                           "status": "unverified" if value is None else "pass" if passes else "miss"})
        statuses = {check["status"] for check in checks}
        status = "miss" if "miss" in statuses else "unverified" if "unverified" in statuses else "pass"
        rows.append({"label": label, "status": status, "checks": checks})
    environment = {key.removeprefix("PHASMA_BENCH_").lower(): value for key, value in os.environ.items()
                   if key.startswith("PHASMA_BENCH_")}
    loads = {when: json.loads((work / (when + ".json")).read_text()) for when in ("before", "after")}
    quiet = all(sample["quiet_sample"] for sample in loads.values())
    date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    suffix = "-" + scenario if scenario else ""
    output = root / "results" / f"{date}-{environment['sha'][:12]}{suffix}.json"
    result.update(environment=environment, load=loads, quiet=quiet, tests_status=int(tests_status),
                  shell_status=int(shell_status), gates=rows)
    output.write_text(json.dumps(result, sort_keys=True, indent=2) + "\n")

    lines = [f"# Phasma release benchmark {date}", "", f"Commit `{environment['sha']}`",
             f"Load qualification **{'quiet at both samples' if quiet else 'unqualified'}**",
             "", "| Budget | Goal | Measured | Result |", "| --- | --- | --- | --- |"]
    for row in rows:
        goals, readings = [], []
        for check in row["checks"]:
            direction, limit = next(iter(check["goal"].items()))
            goals.append(("≤" if direction == "max" else "≥") + f"{limit:g}")
            value = check["measured"]
            readings.append("unverified" if value is None else f"{value:.3f}")
        lines.append(f"| {row['label']} | {' / '.join(goals)} | {' / '.join(readings)} | {row['status']} |")
    lines.extend(["", "## Frame stages", "", "| Sample | Plan p95 ms | Sources p95 ms | Encode p95 ms | GPU p95 ms |",
                  "| --- | ---: | ---: | ---: | ---: |"])
    for stage in ("M1.full", "M2.half", "M2.full"):
        samples = [metrics.get(f"{stage}.{name}_ms") for name in ("plan", "sources", "encode", "gpu")]
        lines.append(f"| {stage} | " + " | ".join("unverified" if v is None else f"{v:.3f}" for v in samples) + " |")
    if cold_launch is not None or warm_launch is not None:
        lines.extend(["", "## Launch", "", "| Launch | Seconds |", "| --- | ---: |"])
        for label, seconds in (("Cold", cold_launch), ("Warm", warm_launch)):
            lines.append(f"| {label} | " + ("unverified" if seconds is None else f"{seconds:.3f}") + " |")
    if not scenario:
        lines.extend(["", "## Analysis", "", "| Source | Decode size | Frames/s | Peak process MiB | Uplift MiB | Max error px |",
                      "| --- | --- | ---: | ---: | ---: | ---: |"])
        for source in ("1080p", "4K"):
            prefix = f"tracking.{source}."
            values = [metrics.get(prefix + key) for key in ("width_px", "height_px", "fps", "peak_mib", "uplift_mib", "max_error_px")]
            if any(value is None for value in values):
                lines.append(f"| {source} | unverified | — | — | — | — |")
            else:
                width, height, fps, peak, uplift, error = values
                lines.append(f"| {source} | {width:.0f} × {height:.0f} | {fps:.2f} | {peak:.1f} | {uplift:.1f} | {error:.2f} |")
        nested_ms = metrics.get("waveform.nested_ms")
        if nested_ms is not None:
            lines.extend(["", f"Nested waveform over 10 s at 1,200 columns with conformed sound took {nested_ms:.2f} ms."])
    if result["errors"]:
        lines.extend(["", "## Pipeline errors", ""])
        lines.extend(f"- {name} — {error}" for name, error in sorted(result["errors"].items()))
    report = "\n".join(lines) + "\n"
    output.with_suffix(".md").write_text(report)
    print(report)
    print(output)
    return 0 if quiet and not environment["dirty"] and not int(tests_status) and not int(shell_status) and all(
        row["status"] == "pass" for row in rows
    ) else 1


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--load":
        Path(sys.argv[2]).write_text(json.dumps(sample_load()))
    else:
        sys.exit(main(Path(sys.argv[1]), *sys.argv[2:]))
