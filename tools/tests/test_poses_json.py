"""Validate the shared key poses against the live RSHumanRig bone contract."""

import json
import math
import os
import re
from pathlib import Path

import pytest

GAME = Path(__file__).resolve().parents[2] / "game"
POSES = GAME / "assets/shared/characters/poses/poses.json"


def test_reference_poses_correspond_to_driven_bones() -> None:
    if os.environ.get("RS_SPARSE_ASSETS") == "1" and not POSES.is_file():
        pytest.skip("Shared pose library is absent from the sparse checkout")

    rig = (GAME / "core/human_rig.gd").read_text(encoding="utf-8")
    declaration = re.search(r"(?m)^const DRIVEN\s*:?=\s*(\[[^\]]+\])", rig)
    assert declaration is not None, "RSHumanRig.DRIVEN must be a literal array of bone names"
    driven = set(json.loads(declaration[1]))
    assert len(driven) == 20

    document = json.loads(POSES.read_text(encoding="utf-8"))
    assert document["version"] == 1
    assert document["skeleton"] == "mpfb_game_engine"
    assert document["space"] == "body"
    assert {"tennis_serve", "tennis_forehand_volley", "tennis_backhand_2h", "tennis_serve_windup"} <= document["poses"].keys()
    for key, pose in document["poses"].items():
        assert re.fullmatch(r"[a-z][a-z0-9]*(?:_[a-z0-9]+)*", key), key
        assert re.fullmatch(r"[a-z0-9]+_[a-z0-9_-]+", pose["source"]), key
        assert pose["bones"].keys() == driven, key
        for bone, rotation in pose["bones"].items():
            assert len(rotation) == 4 and all(type(value) in (int, float) for value in rotation), (key, bone)
            assert math.isclose(math.hypot(*rotation), 1.0, abs_tol=1e-6), (key, bone)
