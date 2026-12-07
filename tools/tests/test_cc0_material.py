"""Offline tests for CC0 material classification and export planning."""

import os
import re
import unittest
from pathlib import Path, PureWindowsPath

from tools.cc0_material import ARM_CHANNELS, NAME_RE, RES_PX, classify, credits_row, plan

NET004A_MEMBERS = [
    "Net004A_1K-JPG.usdc",
    "Net004A_1K-JPG_Color.jpg",
    "Net004A_1K-JPG_Displacement.jpg",
    "Net004A_1K-JPG_NormalDX.jpg",
    "Net004A_1K-JPG_NormalGL.jpg",
    "Net004A_1K-JPG_Opacity.jpg",
    "Net004A_1K-JPG_Roughness.jpg",
    "Net004A_1K-JPG.blend",
    "Net004A_1K-JPG.mtlx",
    "Net004A_1K-JPG.tres",
    "Net004A.png",
]
FOAM002_MEMBERS = [
    "Foam002_2K-JPG.usdc",
    "Foam002_2K-JPG_Color.jpg",
    "Foam002_2K-JPG_Displacement.jpg",
    "Foam002_2K-JPG_NormalDX.jpg",
    "Foam002_2K-JPG_NormalGL.jpg",
    "Foam002_2K-JPG_Opacity.jpg",
    "Foam002_2K-JPG_Roughness.jpg",
    "Foam002_2K-JPG.blend",
    "Foam002_2K-JPG.mtlx",
    "Foam002_2K-JPG.tres",
    "Foam002.png",
]


class MaterialPlanTests(unittest.TestCase):
    def test_classifies_real_asset_member_names(self) -> None:
        for prefix, members in (("Net004A_1K-JPG", NET004A_MEMBERS), ("Foam002_2K-JPG", FOAM002_MEMBERS)):
            with self.subTest(prefix=prefix):
                self.assertEqual(classify(members), {
                    "color": f"{prefix}_Color.jpg", "normal_gl": f"{prefix}_NormalGL.jpg",
                    "opacity": f"{prefix}_Opacity.jpg", "roughness": f"{prefix}_Roughness.jpg",
                })

    def test_missing_and_duplicate_required_maps_fail(self) -> None:
        with self.assertRaisesRegex(ValueError, "color"):
            classify(["M_NormalGL.jpg"])
        with self.assertRaisesRegex(ValueError, "normal_gl"):
            classify(["M_Color.jpg", "M_NormalDX.jpg"])
        with self.assertRaisesRegex(ValueError, "Duplicate ZIP texture for color"):
            classify(["M_Color.jpg", "copy/M_Color.png", "M_NormalGL.jpg"])

    def test_unsafe_ignored_members_are_rejected_before_processing(self) -> None:
        for member in [
            "../preview.png", "nested/../data.txt", "/absolute.jpg", "D:" + "/absolute.jpg",
            "X:drive-relative.txt", str(PureWindowsPath("//example.invalid/shared/fixture.bmp")), "invalid\0.png",
        ]:
            with self.subTest(member=member), self.assertRaisesRegex(ValueError, "Unsafe ZIP member"):
                classify([*FOAM002_MEMBERS, member])

    def test_plan_with_alpha_preserves_the_selected_sources(self) -> None:
        roles = classify(NET004A_MEMBERS)
        self.assertEqual(plan("acg_net004a", "1k", roles), [
            {"out": "acg_net004a_diff_1k.png", "inputs": [roles["color"], roles["opacity"]], "op": "rgba"},
            {"out": "acg_net004a_nor_gl_1k.jpg", "inputs": [roles["normal_gl"]], "op": "copy"},
            {"out": "acg_net004a_arm_1k.jpg", "inputs": [roles["roughness"]], "op": "pack_arm"},
        ])

    def test_plan_without_alpha_and_arm_defaults_or_inputs(self) -> None:
        roles = classify(["data/M_Color.PNG", "data/M_NormalGL.JPG"])
        jobs = plan("kn_material", "2k", roles)
        self.assertEqual(jobs[0], {"out": "kn_material_diff_2k.jpg", "inputs": [roles["color"]], "op": "copy"})
        self.assertEqual(jobs[2], {"out": "kn_material_arm_2k.jpg", "inputs": [], "op": "pack_arm"})
        self.assertEqual(ARM_CHANNELS, (("ao", 1.0), ("roughness", 1.0), ("metalness", 0.0)))
        ao, roughness, metalness = "M_AmbientOcclusion.jpg", "M_Roughness.jpg", "M_Metalness.jpg"
        complete = classify([*roles.values(), metalness, roughness, ao])
        self.assertEqual(plan("kn_material", "2k", complete)[2]["inputs"], [ao, roughness, metalness])

    def test_name_and_resolution_contract(self) -> None:
        roles = classify(FOAM002_MEMBERS)
        self.assertEqual(RES_PX, {"1k": 1024, "2k": 2048})
        for name in ("Net004A", "acg_Net004A", "acg_../m", "acg_o\n", "acg_", "oth_mat"):
            with self.subTest(name=name):
                self.assertIsNone(re.fullmatch(NAME_RE, name))
                with self.assertRaisesRegex(ValueError, "Name must start"):
                    plan(name, "1k", roles)
        with self.assertRaisesRegex(ValueError, "Resolution must be"):
            plan("mh_mat", "4k", roles)

    def test_credits_row_matches_materials_template(self) -> None:
        credits = Path(__file__).resolve().parents[2] / "game/assets/shared/materials/CREDITS.md"
        row = credits_row("acg_net004a/diff.png", "https://ambientcg.com/view?id=Net004A", "Net004A", "Artist",
                          "Net004A_1K-JPG.zip", "f" * 64, "blender --background")
        cells = [cell.strip() for cell in row.strip("|").split("|")]
        self.assertEqual(len(cells), 9)
        # The engine-runner sparse checkout deliberately omits the shared asset tree.
        if credits.is_file() or os.environ.get("RS_SPARSE_ASSETS") != "1":
            header = next(
                line for line in credits.read_text(encoding="utf-8").splitlines() if line.startswith("| 文件 |")
            )
            self.assertEqual(len(cells), len(header.strip("|").split("|")))
        self.assertEqual(cells[0], "`acg_net004a/diff.png`")
        self.assertEqual(cells[5], "CC0-1.0")
        self.assertIn("YYYY-MM-DD", cells[6])
        self.assertIn("f" * 64, cells[7])
