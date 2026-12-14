"""Run table-tennis rules, motion, doubles, presentation/solo and two-map demos in isolated headless Godot."""

from __future__ import annotations

import argparse
import json
import tempfile
from pathlib import Path

from smoke_game import ROOT, checked_run
from smoke_test import validate_result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", required=True, type=Path, help="Godot 4.7.2 console executable")
    godot = str(parser.parse_args().godot.resolve(strict=True))
    command = [godot, "--headless", "--fixed-fps", "60", "--path", str(ROOT / "game")]
    suites = (
        ("test_table_tennis_rules", None, "RS_TABLE_TENNIS_RULES_TESTS"),
        ("test_table_tennis_doubles", None, "RS_TABLE_TENNIS_DOUBLES_TESTS"),
        ("test_table_tennis", 2, "RS_TABLE_TENNIS_TESTS"),
        ("test_table_tennis", 4, "RS_TABLE_TENNIS_TESTS"),
        ("test_table_tennis_show", None, "RS_TABLE_TENNIS_SHOW_TESTS"),
        ("test_table_tennis_show", 2, "RS_TABLE_TENNIS_SHOW_TESTS"),
        ("test_table_tennis_show", 4, "RS_TABLE_TENNIS_SHOW_TESTS"),
    )
    for scene, demo, marker in suites:
        args = ["--", f"--demo={demo}"] if demo else []
        output = checked_run([*command, f"res://tests/{scene}.tscn", *args], timeout=60)
        report = next((line for line in output.splitlines() if line.startswith(f"{marker}:")), None)
        if not report:
            raise RuntimeError(f"Godot exited without reporting {scene}\n{output}")
        print(report if demo is None else f"Demo argument {demo}: {report}", flush=True)

    with tempfile.TemporaryDirectory(prefix="rs-table-tennis-") as directory:
        for map_index in range(2):
            for players in (2, 4):
                report_file = Path(directory) / f"demo-{map_index}-{players}.json"
                checked_run([
                    *command,
                    "res://scenes/table_tennis/table_tennis_game.tscn",
                    "--",
                    f"--demo={players}",
                    f"--map={map_index}",
                    f"--smoke-report={report_file}",
                ], timeout=60)
                result = json.loads(report_file.read_text(encoding="utf-8"))
                validate_result(result, "table_tennis", map_index, players)
                scores = {row["slot"]: row["score"] for row in result["players"]}
                if players == 4 and (scores[1] != scores[3] or scores[2] != scores[4]):
                    raise RuntimeError(f"Doubles score differs within a team on map {map_index}")
                print(f"Map {map_index + 1}: demo {players} reached RESULTS", flush=True)


if __name__ == "__main__":
    main()
