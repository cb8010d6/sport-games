"""Run table-tennis rules, fixed-step and party lifecycle checks in isolated headless Godot."""

from __future__ import annotations

import argparse
from pathlib import Path

from smoke_game import ROOT, checked_run


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, type=Path, help="Godot 4.7.2 console executable")
    godot = str(parser.parse_args().godot.resolve(strict=True))
    command = [godot, "--headless", "--fixed-fps", "60", "--path", str(ROOT / "game")]
    suites = (
        ("test_table_tennis_rules", None, "RS_TABLE_TENNIS_RULES_TESTS"),
        ("test_table_tennis", 2, "RS_TABLE_TENNIS_TESTS"),
        ("test_table_tennis", 4, "RS_TABLE_TENNIS_TESTS"),
    )
    for scene, demo, marker in suites:
        args = ["--", f"--demo={demo}"] if demo else []
        output = checked_run([*command, f"res://tests/{scene}.tscn", *args], timeout=60)
        report = next((line for line in output.splitlines() if line.startswith(f"{marker}:")), None)
        if not report:
            raise RuntimeError(f"Godot exited without reporting {scene}\n{output}")
        print(report if demo is None else f"Demo argument {demo}: {report}", flush=True)


if __name__ == "__main__":
    main()
