"""Check that the shared asset library matches its CREDITS tables."""
from __future__ import annotations

import os
import re
import tempfile
import unittest
from collections import Counter
from pathlib import Path, PurePosixPath

SHARED = Path(__file__).resolve().parents[2] / "game/assets/shared"
IGNORED_SUFFIXES = {".import", ".uid"}
MAX_BYTES = 20 * 1024 * 1024
LICENSES = {"CC0-1.0", "MIT AND CC0-1.0", "MIT"}


def credits_for(path: Path, shared: Path = SHARED) -> Path:
    for parent in path.parents:
        credits = parent / "CREDITS.md"
        if credits.is_file():
            return credits
        if parent == shared:
            break
    raise AssertionError(f"{path.relative_to(shared).as_posix()} has no CREDITS.md")


def table_entries(credits: Path, first: str, field: str) -> dict[str, str]:
    entries = {}
    columns = None
    for number, line in enumerate(credits.read_text(encoding="utf-8").splitlines(), start=1):
        line = line.strip()
        if not line.startswith("|"):
            if columns is not None:
                break
            continue
        row = [cell.strip() for cell in re.split(r"(?<!\\)\|", line[1:].removesuffix("|"))]
        if columns is None:
            if row[0] == first:
                assert row.count(field) == 1, f"{credits.parent.name}/CREDITS.md requires one {field} column"
                columns = row
            continue
        if all(re.fullmatch(r":?-+:?", cell) for cell in row):
            continue
        location = f"{credits.parent.name}/CREDITS.md:{number}"
        assert len(row) == len(columns), f"{location} has the wrong number of columns"
        match = re.fullmatch(r"`([^`]+)`", row[0])
        assert match, f"{location} must use a backticked relative path"
        name = match[1].removesuffix("/") if first == "子目录" else match[1]
        path = PurePosixPath(name)
        assert (path.parts and path.as_posix() == name and not path.is_absolute() and ".." not in path.parts
                and not any(char in name for char in "\\:|")), f"{location} is not a portable relative path"
        assert name not in entries, f"{location} duplicates {name}"
        entries[name] = row[columns.index(field)]
    assert columns is not None, f"{credits.parent.name}/CREDITS.md has no {first} table"
    return entries


def credited_files(credits: Path) -> dict[str, str]:
    return table_entries(credits, "文件", "许可")


def assets_in(shared: Path) -> set[Path]:
    return {
        path for path in shared.rglob("*")
        if path.is_file() and path.name != "CREDITS.md" and path.suffix.lower() not in IGNORED_SUFFIXES
    }


def check_shared_credits(shared: Path) -> None:
    index = shared / "CREDITS.md"
    assert index.is_file(), "Shared asset index CREDITS.md is missing"
    files = assets_in(shared)
    registered = set()
    for credits in sorted(shared.rglob("CREDITS.md")):
        if credits == index:
            continue
        for name, license_id in credited_files(credits).items():
            path = credits.parent / name
            relative = path.relative_to(shared).as_posix()
            assert path in files, f"{relative} is listed in CREDITS.md but is not a shared asset"
            assert credits == credits_for(path, shared), f"{relative} belongs in its nearest CREDITS.md"
            assert license_id in LICENSES, f"{relative} has unsupported license {license_id!r}"
            registered.add(path)
    for path in sorted(files):
        relative = path.relative_to(shared).as_posix()
        assert path in registered, f"{relative} has no CREDITS row"
        assert path.stat().st_size <= MAX_BYTES, f"{relative} exceeds 20 MiB"

    counts = Counter(path.relative_to(shared).parts[0] for path in files)
    for folder, count in table_entries(index, "子目录", "文件数").items():
        assert "/" not in folder and (shared / folder).is_dir(), f"{folder} is not a top-level shared directory"
        assert count.isascii() and count.isdecimal() and int(count) == counts.pop(folder, 0), (
            f"{folder} CREDITS index count does not match the file count"
        )
    assert not counts, f"Shared folders missing from the CREDITS index: {', '.join(sorted(counts))}"


class SharedCreditsTests(unittest.TestCase):
    def test_repository_credits(self) -> None:
        if os.environ.get("RS_SPARSE_ASSETS") == "1" and not assets_in(SHARED):
            self.skipTest("Shared payloads are absent from the sparse checkout")
        check_shared_credits(SHARED)

    def test_nested_credits_and_sidecars(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            shared = Path(temp)
            self.create_fixture(shared)
            asset = shared / "equipment/paddle/models/mesh.gltf"
            asset.with_suffix(".gltf.import").touch()
            asset.with_suffix(".gltf.uid").touch()
            self.assertEqual(credits_for(asset, shared), asset.parent.parent / "CREDITS.md")
            check_shared_credits(shared)

    def test_invalid_assets_fail(self) -> None:
        cases = (
            ("", "1", 1, "no CREDITS row"),
            ("| `removed.gltf` | CC0-1.0 |", "1", 1, "not a shared asset"),
            ("| `models/mesh.gltf` | CC-BY-4.0 |", "1", 1, "unsupported license"),
            ("| `models/mesh.gltf` | MIT |", "0", 1, "index count"),
            ("| `models/mesh.gltf` | MIT |", "1", MAX_BYTES + 1, "exceeds 20 MiB"),
        )
        for row, count, size, reason in cases:
            with self.subTest(reason=reason), tempfile.TemporaryDirectory() as temp:
                shared = Path(temp)
                self.create_fixture(shared, row, count, size)
                with self.assertRaisesRegex(AssertionError, reason):
                    check_shared_credits(shared)

    @staticmethod
    def create_fixture(
        shared: Path, row: str = "| `models/mesh.gltf` | MIT AND CC0-1.0 |", count: str = "1", size: int = 1,
    ) -> None:
        (shared / "CREDITS.md").write_text(
            f"| 子目录 | 文件数 |\n|---|---:|\n| `equipment/` | {count} |\n", encoding="utf-8",
        )
        equipment = shared / "equipment"
        paddle = equipment / "paddle"
        (paddle / "models").mkdir(parents=True)
        (equipment / "CREDITS.md").write_text("| 文件 | 许可 |\n|---|---|\n", encoding="utf-8")
        (paddle / "CREDITS.md").write_text(f"| 文件 | 许可 |\n|---|---|\n{row}\n", encoding="utf-8")
        with (paddle / "models/mesh.gltf").open("wb") as asset:
            asset.truncate(size)
