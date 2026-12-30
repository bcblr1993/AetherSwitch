#!/usr/bin/env python3
"""Verify the signed app's panel switch and registration, restoring its setting.

This gate checks persistence in a fresh process; it does not log out or reboot.
"""
import argparse
import json
import os
import pathlib
import subprocess
import sys
import tempfile


def main():
    parser = argparse.ArgumentParser(
        description="Verify the signed app's login-item switch and registration."
    )
    parser.add_argument("executable", help="Absolute path to AetherSwitch executable")
    parser.add_argument("--lang", default=None, help="Optional AppleLanguages override (e.g. en or zh-Hans)")
    args = parser.parse_args()

    executable = pathlib.Path(args.executable).resolve()
    with tempfile.TemporaryDirectory(prefix="aetherswitch-login-gate-") as directory:
        log = pathlib.Path(directory) / "login-item.json"
        environment = os.environ.copy()
        environment["AETHERSWITCH_ENABLE_ACCEPTANCE"] = "1"
        environment["AETHERSWITCH_ACCEPTANCE_LOG"] = str(log)
        cmd = [str(executable), "--acceptance-login-item-cycle"]
        if args.lang:
            cmd.extend(["-AppleLanguages", f"({args.lang})"])
        subprocess.run(cmd, env=environment, timeout=30, check=True)
        result = json.loads(log.read_text())
        passed = result.get("passed") is True and result.get("restored") == result.get("original")
        result["lang"] = args.lang or "system"
        result["passed"] = passed
        print(json.dumps(result, ensure_ascii=False))
        return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
