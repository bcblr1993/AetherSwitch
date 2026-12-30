#!/usr/bin/env python3
"""Exercise the real popover + about + drawer + menu-bar settings window and enforce peak footprint."""

import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time


TABS = ["overview", "cpu", "gpu", "ram", "disk", "network", "battery", "about", "drawer", "overview"]


def memory_mb(value: str, unit: str) -> float:
    return float(value) * {"K": 1 / 1024, "M": 1, "G": 1024}[unit]


def read_tail(path: pathlib.Path, limit: int = 4000) -> str:
    try:
        text = path.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return ""
    return text[-limit:] if len(text) > limit else text


def format_diagnostics(stdout_path: pathlib.Path, stderr_path: pathlib.Path) -> str:
    parts = []
    out = read_tail(stdout_path)
    err = read_tail(stderr_path)
    if out:
        parts.append(f"stdout:\n{out}")
    if err:
        parts.append(f"stderr:\n{err}")
    return ("\n" + "\n".join(parts)) if parts else ""


def parse_jsonl(path: pathlib.Path) -> list[dict]:
    records = []
    for raw_line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw_line.strip()
        if not line:
            continue
        try:
            records.append(json.loads(line))
        except json.JSONDecodeError:
            break
    return records


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Exercise the real popover + menu-bar settings window and enforce peak footprint."
    )
    parser.add_argument("executable", help="Absolute path to AetherSwitch executable")
    parser.add_argument(
        "--lang",
        default=None,
        help="Optional AppleLanguages override (e.g. en or zh-Hans)",
    )
    args = parser.parse_args()

    executable = pathlib.Path(args.executable).resolve()
    if not executable.is_file():
        print(f"app executable not found: {executable}", file=sys.stderr)
        return 2
    limit = float(os.environ.get("AETHERSWITCH_FOOTPRINT_LIMIT_MB", "60"))
    tab_interval = float(os.environ.get("AETHERSWITCH_ACCEPTANCE_TAB_INTERVAL", "2.0"))
    with tempfile.TemporaryDirectory(prefix="aetherswitch-ui-gate-") as directory:
        temp_dir = pathlib.Path(directory)
        log = temp_dir / "tabs.jsonl"
        post_close_json = temp_dir / "post-close.json"
        stdout_path = temp_dir / "app-stdout.log"
        stderr_path = temp_dir / "app-stderr.log"
        environment = os.environ.copy()
        environment.update(
            AETHERSWITCH_ENABLE_ACCEPTANCE="1",
            AETHERSWITCH_ACCEPTANCE_LOG=str(log),
            AETHERSWITCH_ACCEPTANCE_POST_CLOSE_JSON=str(post_close_json),
            AETHERSWITCH_ACCEPTANCE_TABS=",".join(TABS),
            AETHERSWITCH_ACCEPTANCE_TAB_INTERVAL=str(tab_interval),
            AETHERSWITCH_ACCEPTANCE_MENU_BAR_SETTINGS="1",
            AETHERSWITCH_ACCEPTANCE_CLOSE_AFTER_CYCLE="1",
            AETHERSWITCH_RUNTIME_STATUS_DIR=str(temp_dir),
        )
        cmd = [str(executable), "--acceptance-cycle"]
        if args.lang:
            cmd.extend(["-AppleLanguages", f"({args.lang})"])
        with stdout_path.open("w", encoding="utf-8") as stdout_file, stderr_path.open(
            "w", encoding="utf-8"
        ) as stderr_file:
            process = subprocess.Popen(
                cmd,
                env=environment,
                stdout=stdout_file,
                stderr=stderr_file,
            )
            try:
                # Allow first-frame layout & Sparkle startup settle before waiting on tab cycle.
                time.sleep(0.3)
                deadline = time.monotonic() + max(60.0, len(TABS) * tab_interval + 25.0)
                records: list[dict] = []
                while time.monotonic() < deadline:
                    if process.poll() is not None:
                        raise RuntimeError(
                            f"app exited during UI exercise (code {process.returncode})"
                        )
                    if log.exists():
                        records = parse_jsonl(log)
                        if len(records) >= len(TABS):
                            break
                    time.sleep(0.2)
                if len(records) != len(TABS):
                    raise RuntimeError(
                        f"UI exercise timed out after {len(records)}/{len(TABS)} tabs"
                    )
                observed_steps = [record.get("step") or record.get("tab") for record in records]
                if observed_steps != TABS:
                    raise RuntimeError(f"step sequence mismatch: {observed_steps} != {TABS}")
                for record in records:
                    height = float(record.get("height", 0))
                    footprint = float(record.get("footprintMB", -1))
                    if (
                        record.get("popoverShown") is not True
                        or not (0 < height <= 800.5)
                        or footprint <= 0
                        or record.get("updaterRunning") is not True
                        or record.get("menuBarSettingsShown") is not True
                    ):
                        raise RuntimeError(
                            f"UI/Sparkle/height/footprint check failed on record: {record}"
                        )
                    if record.get("step") == "drawer":
                        drawer_height = float(record.get("drawerHeight", 0))
                        if record.get("drawerExercised") is not True or not (0 < drawer_height <= 800.5):
                            raise RuntimeError(
                                f"Brightness drawer verification failed on record: {record}"
                            )

                # Wait for AETHERSWITCH_ACCEPTANCE_CLOSE_AFTER_CYCLE=1 post-close verification & relief.
                close_deadline = time.monotonic() + 5.0
                post_close_state = None
                while time.monotonic() < close_deadline:
                    if process.poll() is not None:
                        raise RuntimeError(
                            f"app exited during post-cycle close (code {process.returncode})"
                        )
                    if post_close_json.exists():
                        try:
                            post_close_state = json.loads(post_close_json.read_text(encoding="utf-8"))
                            break
                        except ValueError:
                            pass
                    time.sleep(0.1)
                if not post_close_state or post_close_state.get("popoverOpen") is not False:
                    raise RuntimeError(f"popover remained open after cycle: {post_close_state}")
                time.sleep(0.5)

                vmmap_proc = subprocess.run(
                    ["vmmap", "-summary", str(process.pid)],
                    capture_output=True,
                    text=True,
                    check=True,
                )
                vmmap = vmmap_proc.stdout
                peak_match = re.search(r"Physical footprint \(peak\):\s*([\d.]+)([KMG])", vmmap)
                if not peak_match:
                    raise RuntimeError("vmmap did not report a physical-footprint peak")
                current_match = re.search(r"Physical footprint:\s*([\d.]+)([KMG])", vmmap)
                if not current_match:
                    raise RuntimeError("vmmap did not report current physical footprint")

                peak = memory_mb(*peak_match.groups())
                post_close = memory_mb(*current_match.groups())
                sampled = max(float(record["footprintMB"]) for record in records)
                recorded_peak = max(
                    float(record.get("peakFootprintMB", record["footprintMB"]))
                    for record in records
                )
                effective_peak = max(peak, recorded_peak)

                result = {
                    "lang": args.lang or "system",
                    "limitMB": limit,
                    "sampledMaximumMB": round(sampled, 2),
                    "postCloseFootprintMB": round(post_close, 2),
                    "processPeakMB": round(effective_peak, 2),
                    "steps": observed_steps,
                    "menuBarSettingsShown": True,
                    "drawerExercised": True,
                    "aboutExercised": True,
                    "popoverOpenAfterClose": post_close_state.get("popoverOpen"),
                    "updaterRunning": True,
                    "passed": max(sampled, post_close, effective_peak) <= limit,
                }
                print(json.dumps(result, ensure_ascii=False))
                return 0 if result["passed"] else 1
            except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
                stdout_file.flush()
                stderr_file.flush()
                details = format_diagnostics(stdout_path, stderr_path)
                print(f"UI memory gate failed: {error}{details}", file=sys.stderr)
                return 1
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait(timeout=3)


if __name__ == "__main__":
    raise SystemExit(main())
