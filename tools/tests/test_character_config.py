"""Validate the versioned roster and outfit inputs without running Blender."""

import io
import json
import os
import unittest
from contextlib import redirect_stdout
from copy import deepcopy

from tools.character_config import (
    BASE_SPORTS,
    ROOT,
    ROSTER_PATH,
    load_configs,
    main,
    ops_for,
    validate_outfit,
    validate_roster,
)


class CharacterConfigTests(unittest.TestCase):
    def setUp(self) -> None:
        identity = {
            "gender": 1.0, "race": "caucasian", "skin": "young_caucasian_male", "eyes": "darkbrown",
            "hair": "short02", "brows": "eyebrow001", "height": 0.55, "muscle": 0.6, "weight": 0.45,
        }
        self.avatars = [{**identity, "id": index} for index in range(4)]
        clothes = [["male_casualsuit06", "shoes05"] for _ in range(4)]
        self.outfits = {
            "skate": {"version": 1, "sport": "skate", "clothes": clothes, "ops": [], "materials": []},
            "ski": {"version": 1, "sport": "ski", "clothes": clothes, "ops": ["split:jacket,pants", "gloves"],
                    "materials": ["jacket", "pants", "glove"]},
            "golf": {"version": 1, "sport": "golf", "clothes": clothes,
                     "ops": ["cut_sleeves:forearm", "split:jacket,pants"], "materials": ["jacket", "pants"],
                     "op_avatar_ids": {"cut_sleeves:forearm": [0, 2]}},
        }

    def test_actual_repository_configurations(self) -> None:
        if os.environ.get("RS_SPARSE_ASSETS") == "1" and not (ROOT / ROSTER_PATH).is_file():
            self.skipTest("The shared character roster is absent from the sparse checkout")
        avatars, outfits = load_configs()
        self.assertEqual([avatar["id"] for avatar in avatars], [0, 1, 2, 3])
        self.assertEqual(avatars[0]["skin"], "young_caucasian_male")
        self.assertTrue(BASE_SPORTS <= outfits.keys())
        self.assertEqual(outfits["skate"]["clothes"][0], ["male_casualsuit06", "shoes05"])
        self.assertEqual(outfits["ski"]["materials"], ["jacket", "pants", "glove"])
        self.assertEqual(ops_for(outfits["basketball"], 0),
                         ["cut_sleeves:upperarm", "cut_shorts:above_knee", "split:jacket,pants"])
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(main(["--check"]), 0)
        self.assertIn(f"RS_CHARACTER_CONFIG: 4 avatars, {len(outfits)} outfits", output.getvalue())

    def test_valid_configurations_with_or_without_operations(self) -> None:
        self.assertEqual(validate_roster({"version": 1, "avatars": self.avatars}), self.avatars)
        for sport, outfit in self.outfits.items():
            with self.subTest(sport=sport):
                self.assertEqual(validate_outfit(outfit, sport, 4), outfit)
        self.assertEqual(ops_for(self.outfits["golf"], 2), ["cut_sleeves:forearm", "split:jacket,pants"])
        self.assertEqual(ops_for(self.outfits["golf"], 1), ["split:jacket,pants"])

    def test_shared_model_uses_cutouts_only_for_hair_brows_and_lashes(self) -> None:
        model = ROOT / "game/assets/shared/characters/outfits/skate/avatar0.gltf"
        if os.environ.get("RS_SPARSE_ASSETS") == "1" and not model.is_file():
            self.skipTest("The shared character model is absent from the sparse checkout")
        avatar = load_configs()[0][0]
        cutouts = {avatar["hair"], avatar["brows"], "eyelashes01"}
        document = json.loads(model.read_text(encoding="utf-8"))
        for mesh in document["meshes"]:
            for primitive in mesh["primitives"]:
                material = document["materials"][primitive["material"]]
                with self.subTest(part=mesh["name"]):
                    if mesh["name"] in cutouts:
                        self.assertEqual(material.get("alphaMode"), "MASK")
                        self.assertEqual(material.get("alphaCutoff"), 0.35)
                    else:
                        self.assertEqual(material.get("alphaMode", "OPAQUE"), "OPAQUE")

    def test_rejects_invalid_roster_fields_and_values(self) -> None:
        for key, value in (
            ("id", 1), ("id", False), ("race", "undocumented"), ("race", []),
            ("eyes", "../elsewhere"), ("skin", 5), ("weight", 1.6), ("height", float("nan")),
            ("muscle", "0.55"), ("gender", True),
        ):
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                roster = {"version": 1, "avatars": deepcopy(self.avatars)}
                roster["avatars"][0][key] = value
                validate_roster(roster)
        with self.assertRaisesRegex(ValueError, "four avatars"):
            validate_roster({"version": 1, "avatars": self.avatars[:-1]})
        with self.assertRaisesRegex(ValueError, "version"):
            validate_roster({"version": True, "avatars": self.avatars})
        with self.assertRaisesRegex(ValueError, "expected fields"):
            roster = {"version": 1, "avatars": deepcopy(self.avatars)}
            del roster["avatars"][0]["brows"]
            validate_roster(roster)

    def test_rejects_invalid_outfit_fields_and_values(self) -> None:
        ski = self.outfits["ski"]
        for key, value in (
            ("sport", "skate"), ("version", 2), ("clothes", ski["clothes"][:-1]),
            ("clothes", [["../other"]] * 4), ("clothes", [None] * 4), ("ops", ["gloves", "gloves"]),
            ("ops", ["unknown"]), ("ops", [dict()]), ("materials", ["jacket", "glove"]),
            ("materials", ["jacket", "pants", "glove", "glove"]), ("materials", [False]),
        ):
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                validate_outfit({**ski, key: value}, "ski", 4)
        with self.assertRaisesRegex(ValueError, "match avatar"):
            validate_outfit({**self.outfits["skate"], "materials": ["jacket"]}, "skate", 4)

    def test_avatar_filters_preserve_each_avatars_material_contract(self) -> None:
        golf = self.outfits["golf"]
        for filters in (
            {"unknown": [0]}, {"cut_sleeves:forearm": []}, {"cut_sleeves:forearm": [True]},
            {"cut_sleeves:forearm": [0, 0]}, {"cut_sleeves:forearm": [4]}, [0, 2],
        ):
            with self.subTest(filters=filters), self.assertRaisesRegex(ValueError, "op_avatar_ids"):
                validate_outfit({**golf, "op_avatar_ids": filters}, "golf", 4)
        with self.assertRaisesRegex(ValueError, "materials must match avatar 1"):
            validate_outfit({**golf, "op_avatar_ids": {"split:jacket,pants": [0]}}, "golf", 4)
