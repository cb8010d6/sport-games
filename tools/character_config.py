"""Validate the shared character roster and sport outfit configurations."""

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ROSTER_PATH = Path("game/assets/shared/characters/roster/roster.json")
OUTFITS_PATH = Path("tools/blender/characters")
BASE_SPORTS = {"skate", "ski", "basketball", "golf"}
ASSET_ID = re.compile(r"[a-z0-9_][a-z0-9_-]*")
RACE = {
    "caucasian": {"caucasian": 0.9, "asian": 0.05, "african": 0.05},
    "asian": {"caucasian": 0.1, "asian": 0.85, "african": 0.05},
    "african": {"caucasian": 0.05, "asian": 0.05, "african": 0.9},
}
OP_MATERIALS = {
    "cut_sleeves:upperarm": set(),
    "cut_sleeves:forearm": set(),
    "cut_shorts:above_knee": set(),
    "split:jacket,pants": {"jacket", "pants"},
    "gloves": {"glove"},
}
IDENTITY_ASSETS = ("skin", "eyes", "hair", "brows")
BODY_RATIOS = ("gender", "height", "muscle", "weight")


def valid_asset_id(value: object) -> bool:
    return isinstance(value, str) and ASSET_ID.fullmatch(value) is not None


def _require_keys(record: object, required: set[str], label: str, optional: tuple[str, ...] = ()) -> None:
    if not isinstance(record, dict) or not required <= record.keys() or record.keys() - required - set(optional):
        raise ValueError(f"{label}: expected fields {', '.join(sorted(required))}")


def validate_roster(roster: object) -> list[dict]:
    _require_keys(roster, {"version", "avatars"}, "roster")
    if type(roster["version"]) is not int or roster["version"] != 1:
        raise ValueError("roster: expected version 1")
    avatars = roster["avatars"]
    if not isinstance(avatars, list) or len(avatars) != 4:
        raise ValueError("roster: expected four avatars")
    for index, avatar in enumerate(avatars):
        _require_keys(avatar, {"id", "race", *IDENTITY_ASSETS, *BODY_RATIOS}, f"avatar {index}")
        if type(avatar["id"]) is not int or avatar["id"] != index:
            raise ValueError(f"avatar {index}: IDs must be 0–3 in roster order")
        if not isinstance(avatar["race"], str) or avatar["race"] not in RACE:
            raise ValueError(f"avatar {index}: unknown race")
        for key in IDENTITY_ASSETS:
            if not valid_asset_id(avatar[key]):
                raise ValueError(f"avatar {index}: invalid {key} asset ID")
        for key in BODY_RATIOS:
            value = avatar[key]
            if type(value) not in (int, float) or not 0 <= value <= 1:
                raise ValueError(f"avatar {index}: {key} must be a number between 0 and 1")
    return avatars


def ops_for(outfit: dict, avatar_id: int) -> list[str]:
    """Return the configured operations that apply to this avatar, in order."""
    filters = outfit.get("op_avatar_ids", {})
    return [op for op in outfit["ops"] if op not in filters or avatar_id in filters[op]]


def validate_outfit(outfit: object, sport: str, avatar_count: int) -> dict:
    required = {"version", "sport", "clothes", "ops", "materials"}
    _require_keys(outfit, required, sport, ("op_avatar_ids",))
    if type(outfit["version"]) is not int or outfit["version"] != 1 or outfit["sport"] != sport or not valid_asset_id(sport):
        raise ValueError(f"{sport}: invalid version or sport")
    clothes = outfit["clothes"]
    if not isinstance(clothes, list) or len(clothes) != avatar_count:
        raise ValueError(f"{sport}: clothes must match roster length")
    for items in clothes:
        if not isinstance(items, list) or not items or any(not valid_asset_id(item) for item in items):
            raise ValueError(f"{sport}: each outfit must list MakeHuman asset IDs")
    ops = outfit["ops"]
    if (not isinstance(ops, list) or any(not isinstance(op, str) or op not in OP_MATERIALS for op in ops)
            or len(set(ops)) != len(ops)):
        raise ValueError(f"{sport}: invalid or duplicate operation")
    filters = outfit.get("op_avatar_ids", {})
    if not isinstance(filters, dict):
        raise ValueError(f"{sport}: op_avatar_ids must map operations to avatar IDs")
    for op, ids in filters.items():
        if (op not in ops or not isinstance(ids, list) or not ids
                or any(type(i) is not int or not 0 <= i < avatar_count for i in ids) or len(set(ids)) != len(ids)):
            raise ValueError(f"{sport}: invalid op_avatar_ids for {op}")
    materials = outfit["materials"]
    if (not isinstance(materials, list) or any(not isinstance(name, str) for name in materials)
            or len(set(materials)) != len(materials)):
        raise ValueError(f"{sport}: invalid or duplicate material name")
    for avatar_id in range(avatar_count):
        expected = set().union(*(OP_MATERIALS[op] for op in ops_for(outfit, avatar_id)))
        if expected != set(materials):
            raise ValueError(f"{sport}: materials must match avatar {avatar_id}'s operations")
    return outfit


def load_configs(root: Path = ROOT) -> tuple[list[dict], dict[str, dict]]:
    avatars = validate_roster(json.loads((root / ROSTER_PATH).read_text(encoding="utf-8")))
    outfits = {
        config.stem: validate_outfit(json.loads(config.read_text(encoding="utf-8")), config.stem, len(avatars))
        for config in sorted((root / OUTFITS_PATH).glob("*.json"))
    }
    if missing := BASE_SPORTS - outfits.keys():
        raise ValueError(f"Missing sport configurations: {', '.join(sorted(missing))}")
    return avatars, outfits


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", required=True)
    parser.parse_args(argv)
    try:
        avatars, outfits = load_configs()
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        return 1
    print(f"RS_CHARACTER_CONFIG: {len(avatars)} avatars, {len(outfits)} outfits")
    return 0


if __name__ == "__main__":
    sys.exit(main())
