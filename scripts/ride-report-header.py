#!/usr/bin/env python3
"""Generate privacy-safe ride-report metadata headers from ride_*.jsonl and check STATE.md line budget.

Usage:
  ./scripts/ride-report-header.py <ride_*.jsonl>
  ./scripts/ride-report-header.py --check-state [STATE.md]
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import pathlib
import sys
from typing import Any


STATE_LINE_BUDGET = 120


def check_state_budget(path: pathlib.Path) -> int:
    if not path.is_file():
        print(f"ERROR: {path} not found.", file=sys.stderr)
        return 1
    lines = path.read_text(encoding="utf-8").splitlines()
    count = len(lines)
    if count > STATE_LINE_BUDGET:
        print(
            f"ERROR: {path} is {count} lines (exceeds {STATE_LINE_BUDGET}-line budget by {count - STATE_LINE_BUDGET}).",
            file=sys.stderr,
        )
        return 1
    print(f"OK: {path} is {count}/{STATE_LINE_BUDGET} lines.")
    return 0


def load_session_start(jsonl_path: pathlib.Path) -> tuple[dict[str, Any], dict[str, Any]]:
    if not jsonl_path.is_file():
        raise FileNotFoundError(f"{jsonl_path} not found.")
    with jsonl_path.open("r", encoding="utf-8") as fh:
        for line_no, raw in enumerate(fh, start=1):
            raw = raw.strip()
            if not raw:
                continue
            try:
                event = json.loads(raw)
            except json.JSONDecodeError as exc:
                raise ValueError(f"{jsonl_path}:{line_no}: invalid JSON ({exc})") from exc
            if event.get("type") == "session_start" and isinstance(event.get("session_start"), dict):
                return event, event["session_start"]
    raise ValueError(f"{jsonl_path}: no 'session_start' event found.")


def _fmt_date(ts_ms: Any) -> str:
    if isinstance(ts_ms, (int, float)) and ts_ms > 0:
        return dt.datetime.fromtimestamp(ts_ms / 1000.0, tz=dt.timezone.utc).strftime("%Y-%m-%d")
    return "unavailable"


def _fmt(val: Any) -> str:
    if val is None or val == "":
        return "unavailable"
    return str(val)


def render_header(event: dict[str, Any], start: dict[str, Any], jsonl_path: pathlib.Path) -> str:
    ride_id = event.get("ride_id") or jsonl_path.stem
    ride_date = _fmt_date(event.get("ts_ms"))
    app_build = _fmt(start.get("app_build"))
    app_version = _fmt(start.get("app_version"))
    build_number = _fmt(start.get("build_number"))
    git_sha = _fmt(start.get("git_sha"))
    voice_mode = _fmt(start.get("voice_mode"))
    device = _fmt(start.get("device_model"))
    os_ver = _fmt(start.get("os_version"))
    trigger = _fmt(start.get("trigger"))
    csv_file = _fmt(start.get("csv_file"))
    stt = _fmt(start.get("stt_model"))
    llm = _fmt(start.get("llm_backend"))
    n_gpu_saved = _fmt(start.get("llm_n_gpu_saved"))
    n_gpu_runtime = _fmt(start.get("llm_n_gpu_runtime"))
    tts = _fmt(start.get("tts_backend"))
    fuel = _fmt(start.get("fuel_model"))
    battery_pct = start.get("battery_pct")
    battery_state = _fmt(start.get("battery_state"))
    thermal = _fmt(start.get("thermal_state"))
    battery = f"{battery_pct}% ({battery_state})" if battery_pct is not None else battery_state

    return "\n".join(
        [
            f"# Ride Report — `{ride_id}` (`{ride_date}`)",
            "",
            "## 1. Metadata & Test Conditions",
            "",
            f"- **Ride Date / Identifier:** `{ride_date}` (`{ride_id}`, trigger: `{trigger}`, CSV: `{csv_file}`).",
            f"- **App Build / Version:** `{app_build}` (version `{app_version}`, build `{build_number}`, git `{git_sha}`).",
            f"- **Device & OS:** `{device}` (iOS `{os_ver}`).",
            f"- **Voice Mode:** `{voice_mode}`.",
            f"- **Stack:** STT `{stt}` · LLM `{llm}` (`n_gpu` saved=`{n_gpu_saved}`, runtime=`{n_gpu_runtime}`) · TTS `{tts}` · Fuel `{fuel}`.",
            f"- **Initial Device State:** Battery `{battery}` · Thermal `{thermal}`.",
        ]
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Generate ride-report headers from ride_*.jsonl session_start and enforce STATE.md line budget."
    )
    parser.add_argument(
        "jsonl",
        nargs="?",
        help="Path to a ride_*.jsonl file to generate a Markdown metadata header.",
    )
    parser.add_argument(
        "--check-state",
        nargs="?",
        const="STATE.md",
        metavar="PATH",
        help="Check that STATE.md (or PATH) is <= 120 lines.",
    )
    args = parser.parse_args(argv)

    if args.check_state is not None:
        return check_state_budget(pathlib.Path(args.check_state))

    if not args.jsonl:
        parser.print_help(sys.stderr)
        return 2

    try:
        jsonl_path = pathlib.Path(args.jsonl)
        event, start = load_session_start(jsonl_path)
        print(render_header(event, start, jsonl_path))
        return 0
    except (FileNotFoundError, ValueError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
