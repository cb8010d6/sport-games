"""Convert the pinned MakeHuman Poses 02 BVHs to RSHumanRig body-space rotations."""

from __future__ import annotations

import argparse
import hashlib
import json
import struct
import sys
from math import pi
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import bpy
from mathutils import Matrix, Quaternion

POSES_ZIP_SHA256 = "2ed179f1837f4ec405074084b616d2678aec337d9538e26e5b5d1261c7fba163"
POSES = {
    "tennis_serve": "joachip_tennis_serve",
    "tennis_forehand_volley": "punkduck_tennis_forehand_volley",
    "tennis_backhand_2h": "punkduck_tennis_two-handed_backhand",
    "tennis_serve_windup": "punkduck_tennis_serve_wind-up",
}
SOURCE_BONE = {
    "pelvis": "root",
    "spine_01": "spine04",
    "spine_02": "spine02",
    "spine_03": "spine01",
    "neck_01": "neck03",
    "head": "head",
}
for side in ("l", "r"):
    for target, source in (
        ("thigh", "upperleg02"), ("calf", "lowerleg02"), ("foot", "foot"),
        ("clavicle", "clavicle"), ("upperarm", "upperarm02"), ("lowerarm", "lowerarm02"), ("hand", "wrist"),
    ):
        SOURCE_BONE[f"{target}_{side}"] = f"{source}.{side.upper()}"

# The BVHs face -Y, up +Z. glTF puts that forward at +Z, and RSHumanRig turns
# its imported character 180 degrees to face -Z in body space.
GLTF_TO_BODY = Quaternion((0, 1, 0), pi)
BVH_TO_BODY = GLTF_TO_BODY @ Quaternion((1, 0, 0), -pi / 2)


def read_gltf(path: Path) -> dict:
    if path.suffix.lower() == ".gltf":
        return json.loads(path.read_text(encoding="utf-8"))
    with path.open("rb") as glb:
        magic, version, _, size, chunk = struct.unpack("<4sIII4s", glb.read(20))
        if (magic, version, chunk) != (b"glTF", 2, b"JSON"):
            raise ValueError(f"Expected a glTF 2.0 JSON chunk in {path.name}")
        return json.loads(glb.read(size))


def target_body_rest(path: Path) -> dict[str, Quaternion]:
    # Read the exported joints directly. Importing the GLB into Blender can rebase bone rolls.
    gltf = read_gltf(path)
    nodes = gltf["nodes"]
    parents = {child: index for index, node in enumerate(nodes) for child in node.get("children", [])}
    by_name = {nodes[index]["name"]: index for skin in gltf["skins"] for index in skin["joints"]}

    def world(index: int) -> Matrix:
        node = nodes[index]
        if "matrix" in node:
            columns = node["matrix"]
            local = Matrix([columns[start:start + 4] for start in range(0, 16, 4)]).transposed()
        else:
            x, y, z, w = node.get("rotation", (0, 0, 0, 1))
            local = Matrix.LocRotScale(node.get("translation", (0, 0, 0)), Quaternion((w, x, y, z)),
                                       node.get("scale", (1, 1, 1)))
        return world(parents[index]) @ local if index in parents else local

    return {name: GLTF_TO_BODY @ world(by_name[name]).to_quaternion() for name in SOURCE_BONE}


def body_rotations(armature, rest: dict[str, Quaternion]) -> dict[str, list[float]]:
    body_to_bvh = BVH_TO_BODY.inverted()
    result = {}
    for target, source in SOURCE_BONE.items():
        bone = armature.pose.bones[source]
        # Global deltas include motion inherited through the legacy twist and neck joints.
        delta = bone.matrix.to_quaternion() @ bone.bone.matrix_local.to_quaternion().inverted()
        rotation = (BVH_TO_BODY @ delta @ body_to_bvh @ rest[target]).normalized()
        if rotation.w < 0:
            rotation.negate()
        result[target] = [round(value, 8) for value in (rotation.x, rotation.y, rotation.z, rotation.w)]
    return result


def read_pose(path: Path, rest: dict[str, Quaternion]) -> dict[str, list[float]]:
    bpy.ops.import_anim.bvh(filepath=str(path), axis_forward="Y", axis_up="Z", rotate_mode="NATIVE")
    armature = bpy.context.object
    try:
        start, stop = armature.animation_data.action.frame_range
        if start != stop:
            raise ValueError(f"Expected one reference frame in {path.name}")
        bpy.context.scene.frame_set(int(start))
        return body_rotations(armature, rest)
    finally:
        bpy.data.objects.remove(armature, do_unlink=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--poses-zip", required=True, type=Path, help="Verified MakeHuman Poses 02 ZIP")
    parser.add_argument("--target", required=True, type=Path, help="Exported MPFB game_engine rig (.glb or .gltf)")
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args(sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else [])
    with args.poses_zip.open("rb") as archive:
        if hashlib.file_digest(archive, "sha256").hexdigest() != POSES_ZIP_SHA256:
            raise ValueError("MakeHuman Poses 02 ZIP does not match the reviewed source SHA-256")
        archive.seek(0)
        rest = target_body_rest(args.target)
        poses = {}
        with ZipFile(archive) as zipped, TemporaryDirectory(prefix="rs-poses-") as temp:
            for key, source in POSES.items():
                path = Path(temp) / f"{source}.bvh"
                path.write_bytes(zipped.read(f"poses/{source}/{path.name}"))
                poses[key] = {"source": source, "bones": read_pose(path, rest)}

    document = {"version": 1, "skeleton": "mpfb_game_engine", "space": "body", "poses": poses}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(document, indent=2, allow_nan=False) + "\n", encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
