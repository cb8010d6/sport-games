"""Build a rigged shared character with Blender and the MPFB system assets.

    blender --background --python tools/blender/make_character.py -- <sport> [avatar ...]

Set BLENDER_USER_RESOURCES to a Blender profile with MPFB and the MakeHuman
system assets installed. Each export contains the fitted body, outfit, hair
and game_engine rig. Images go into shared textures/; each must match any
existing file with the same name. Generated iris textures use the rs_ prefix.
"""

import argparse
import json
import re
import shutil
import sys
from contextlib import ExitStack
from pathlib import Path, PurePosixPath
from tempfile import TemporaryDirectory
from urllib.parse import unquote

import addon_utils
import bmesh
import bpy
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from character_config import RACE, ROOT, load_configs, ops_for  # noqa: E402

CHARACTERS = ROOT / "game/assets/shared/characters"
MPFB = "bl_ext.user_default.mpfb"
EYES_UUID = "1cc97a30-85a1-42e6-a9f7-b3e753732baa"  # eyes/low-poly.mhclo
HAND_BONES = ("hand_", "thumb_", "index_", "middle_", "ring_", "pinky_")
FOREARM_BONES = ("lowerarm_", *HAND_BONES)
ARM_BONES = ("upperarm_", *FOREARM_BONES)
LEG_BONES = ("thigh_", "calf_", "foot_", "ball_")
SKIN_SHOW = 0.3
SLEEVE_CUT = 0.42
SHORTS_ABOVE_KNEE = 0.05
SKIN_OVERLAP = 0.04
MAX_TRIANGLES = 30_000
TEXTURE_URI_DIR = PurePosixPath("../../textures")


def human_info(service, avatar: dict, clothes: list[str]) -> dict:
    info = service._create_default_human_info_dict()
    info["name"] = f"avatar{avatar['id']}"
    info["phenotype"].update(
        gender=avatar["gender"], age=0.45, muscle=avatar["muscle"], weight=avatar["weight"],
        height=avatar["height"], proportions=0.65, race=dict(RACE[avatar["race"]]),
    )
    eyes = "brown" if avatar["eyes"] == "darkbrown" else avatar["eyes"]
    info.update(
        rig="game_engine", eyes="low-poly/low-poly.mhclo",
        eyebrows=f"{avatar['brows']}/{avatar['brows']}.mhclo", eyelashes="eyelashes01/eyelashes01.mhclo",
        hair=f"{avatar['hair']}/{avatar['hair']}.mhclo", clothes=[f"{asset}/{asset}.mhclo" for asset in clothes],
        skin_mhmat=f"{avatar['skin']}/{avatar['skin']}.mhmat", skin_material_type="MAKESKIN",
        eyes_material_type="MAKESKIN", clothes_material_type="MAKESKIN",
        eyes_material_settings={}, skin_material_settings={},
        alternative_materials={EYES_UUID: f"materials/{eyes}.mhmat"},
    )
    return info


def make_darkbrown_eyes() -> None:
    """Apply the legacy iris tint in memory without writing to the MPFB asset pack."""
    source = bpy.data.images.get("brown_eye.png")
    if source is None:
        raise ValueError("Missing MakeHuman brown iris texture")
    width, height = source.size
    buffer = np.empty((width * height, 4), np.float32)
    source.pixels.foreach_get(buffer.ravel())
    r, g, b = buffer[:, :3].T
    red = np.clip((r - np.maximum(g, b) * 1.2) / 0.15, 0.0, 1.0)
    lum = r * 0.6 + g * 0.3 + b * 0.1
    brown = np.stack([lum * 1.05, lum * 0.7, lum * 0.45], axis=1)
    buffer[:, :3] = buffer[:, :3] * (1.0 - red[:, None]) + brown * red[:, None]
    result = bpy.data.images.new("rs_darkbrown_eye", width, height, alpha=True)
    result.filepath_raw = "rs_darkbrown_eye.png"
    result.pixels.foreach_set(buffer.ravel())
    result.pack()
    nodes = [
        node for material in bpy.data.materials if material.use_nodes
        for node in material.node_tree.nodes if node.type == "TEX_IMAGE" and node.image == source
    ]
    if not nodes:
        raise ValueError("Could not locate the MakeHuman iris material")
    for node in nodes:
        node.image = result


def select_mesh(obj: bpy.types.Object) -> None:
    if bpy.context.object and bpy.context.object.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    bpy.ops.object.select_all(action="DESELECT")
    bpy.context.view_layer.objects.active = obj
    obj.select_set(True)


def bake_mesh(obj: bpy.types.Object) -> None:
    select_mesh(obj)
    if obj.data.shape_keys:
        bpy.ops.object.shape_key_remove(all=True, apply_mix=True)
    for modifier in list(obj.modifiers):
        if modifier.type != "ARMATURE":
            bpy.ops.object.modifier_apply(modifier=modifier.name)


def bone_fraction(obj: bpy.types.Object, bones: set[str], prefixes: tuple[str, ...]) -> list[float]:
    groups = {g.index: g.name for g in obj.vertex_groups if g.name in bones}
    out = []
    for vertex in obj.data.vertices:
        weight = sum(g.weight for g in vertex.groups if groups.get(g.group, "").startswith(prefixes))
        total = sum(g.weight for g in vertex.groups if g.group in groups) or 1.0
        out.append(weight / total)
    return out


def unmask_body(
    body: bpy.types.Object, suit: str, bones: set[str], sleeves: tuple[str, ...], knee_z: float | None,
) -> None:
    group = body.vertex_groups.get("Delete." + suit)
    if group is None:
        raise ValueError(f"Missing MPFB garment mask for {suit}")
    arm = bone_fraction(body, bones, sleeves) if sleeves else [0.0] * len(body.data.vertices)
    world = body.matrix_world
    group.remove([
        v.index for v in body.data.vertices if arm[v.index] > SKIN_SHOW
        or (knee_z is not None and (world @ v.co).z < knee_z + SHORTS_ABOVE_KNEE + SKIN_OVERLAP)
    ])


def cut_sleeves(obj: bpy.types.Object, bones: set[str], prefixes: tuple[str, ...]) -> None:
    arm = bone_fraction(obj, bones, prefixes)
    mesh = bmesh.new()
    mesh.from_mesh(obj.data)
    faces = [face for face in mesh.faces if sum(arm[v.index] for v in face.verts) / len(face.verts) > SLEEVE_CUT]
    bmesh.ops.delete(mesh, geom=faces, context="FACES")
    mesh.to_mesh(obj.data)
    mesh.free()


def cut_shorts(obj: bpy.types.Object, knee_z: float) -> None:
    world = obj.matrix_world
    mesh = bmesh.new()
    mesh.from_mesh(obj.data)
    faces = [
        face for face in mesh.faces
        if sum((world @ v.co).z for v in face.verts) / len(face.verts) < knee_z + SHORTS_ABOVE_KNEE
    ]
    bmesh.ops.delete(mesh, geom=faces, context="FACES")
    mesh.to_mesh(obj.data)
    mesh.free()


def split_clothes(obj: bpy.types.Object, bones: set[str]) -> None:
    """Use the legacy UV-island split based on each island's leg weights."""
    leg = bone_fraction(obj, bones, LEG_BONES)
    base = obj.material_slots[0].material
    jacket, pants = base.copy(), base.copy()
    jacket.name, pants.name = "jacket", "pants"
    obj.data.materials.clear()
    obj.data.materials.append(jacket)
    obj.data.materials.append(pants)
    mesh = bmesh.new()
    mesh.from_mesh(obj.data)
    uv = mesh.loops.layers.uv.active
    parent = list(range(len(mesh.faces)))

    def find(index: int) -> int:
        while parent[index] != index:
            parent[index] = parent[parent[index]]
            index = parent[index]
        return index

    mesh.faces.ensure_lookup_table()
    for edge in mesh.edges:
        if len(edge.link_faces) != 2:
            continue
        a, b = edge.link_faces
        same = True
        for vertex in edge.verts:
            ua = next(loop[uv].uv for loop in a.loops if loop.vert == vertex)
            ub = next(loop[uv].uv for loop in b.loops if loop.vert == vertex)
            same = same and (ua - ub).length < 1e-5
        if same:
            parent[find(a.index)] = find(b.index)
    sums = {}
    for face in mesh.faces:
        weight = sum(leg[v.index] for v in face.verts) / len(face.verts)
        sums_for_island = sums.setdefault(find(face.index), [0.0, 0.0])
        sums_for_island[0] += weight * face.calc_area()
        sums_for_island[1] += face.calc_area()
    for face in mesh.faces:
        weight, total = sums[find(face.index)]
        face.material_index = int(weight / max(total, 1e-9) > 0.5)
    mesh.to_mesh(obj.data)
    mesh.free()


def add_gloves(obj: bpy.types.Object, bones: set[str]) -> None:
    glove = obj.material_slots[0].material.copy()
    glove.name = "glove"
    obj.data.materials.append(glove)
    glove_index = len(obj.data.materials) - 1
    hand = [weight > 0.5 for weight in bone_fraction(obj, bones, HAND_BONES)]
    for polygon in obj.data.polygons:
        if sum(hand[i] for i in polygon.vertices) * 2 >= len(polygon.vertices):
            polygon.material_index = glove_index


def enforce_triangle_budget(meshes: list[bpy.types.Object], accessories: list[bpy.types.Object]) -> None:
    def triangles(objects: list[bpy.types.Object]) -> int:
        return sum(len(face.vertices) - 2 for obj in objects for face in obj.data.polygons)

    total = triangles(meshes)
    if total <= MAX_TRIANGLES:
        return
    # Preserve the body and facial geometry; reduce only the outfit, shoes and hair.
    optional = triangles(accessories)
    target = optional - (total - MAX_TRIANGLES) - 2 * len(accessories)
    if target <= 0:
        raise ValueError("Body and face alone exceed the character triangle budget")
    for mesh in accessories:
        select_mesh(mesh)
        modifier = mesh.modifiers.new("LOD0 dress and hair budget", "DECIMATE")
        modifier.ratio = target / optional
        bpy.ops.object.modifier_apply(modifier=modifier.name)
    if triangles(meshes) > MAX_TRIANGLES:
        raise ValueError("Could not fit the character triangle budget")


def texture_names() -> dict[str, str]:
    """Relate PNG export stems to the original MPFB asset, independent of a sport."""
    names = {}
    for image in bpy.data.images:
        source = Path(image.filepath)
        if not source.stem:
            continue
        name = source.stem
        directory = source.parent.parent.name
        if directory == "skins":
            name = f"{source.parent.name}_{source.stem.rsplit('_', 1)[-1]}"
        elif directory in {"eyebrows", "eyelashes", "eyes"}:
            name = f"{source.stem}_diffuse"
        names[source.stem] = name
    return names


def stage_character(raw: Path, ready: Path, names: dict[str, str], materials: list[str], cutouts: set[str]) -> int:
    document = json.loads(raw.read_text(encoding="utf-8"))
    if not set(materials) <= {material.get("name") for material in document["materials"]}:
        raise ValueError(f"{raw.stem}: exported model is missing a recolorable material")
    # MPFB connects texture alpha on every surface. Only these three fitted meshes use cutouts.
    masked = {p["material"] for mesh in document["meshes"] if mesh["name"] in cutouts for p in mesh["primitives"]}
    for index, material in enumerate(document["materials"]):
        material["alphaMode"] = "MASK" if index in masked else "OPAQUE"
        if index in masked:
            material["alphaCutoff"] = 0.35  # Match RSHumanRig's in-game hair, brow and lash coverage.
    textures = ready.parents[2] / "textures"
    textures.mkdir(parents=True, exist_ok=True)
    for image in document["images"]:
        uri = PurePosixPath(unquote(image.get("uri", "")))
        if uri.parent != TEXTURE_URI_DIR or uri.suffix.lower() not in {".png", ".jpg", ".jpeg", ".webp"}:
            raise ValueError(f"{raw.stem}: expected an external texture URI")
        source = raw.parents[2] / "textures" / uri.name
        name = re.sub(r"[^a-z0-9_]+", "_", names.get(source.stem, source.stem).lower()).strip("_")
        if not name:
            raise ValueError(f"{raw.stem}: texture has no usable asset name")
        uri = TEXTURE_URI_DIR / f"{name}.png"
        texture = textures / uri.name
        if source.suffix.lower() != ".png":
            conversion = source.with_suffix(".png")
            loaded = bpy.data.images.load(str(source))
            loaded.file_format = "PNG"
            loaded.save(filepath=str(conversion))
            bpy.data.images.remove(loaded)
            source = conversion
        if texture.exists():
            check_texture(source, texture)
        else:
            shutil.copyfile(source, texture)
        image.update(uri=uri.as_posix(), name=name)
        if "mimeType" in image:
            image["mimeType"] = "image/png"
    ready.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(raw.with_suffix(".bin"), ready.with_suffix(".bin"))
    ready.write_text(json.dumps(document, indent=2) + "\n", encoding="utf-8", newline="\n")
    return sum(document["accessors"][p["indices"]]["count"] // 3 for m in document["meshes"] for p in m["primitives"])


def export_avatar(avatar: dict, outfit: dict, raw: Path, ready: Path) -> int:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    if addon_utils.enable(MPFB) is None:
        raise ValueError("MPFB is unavailable; install it in the BLENDER_USER_RESOURCES profile")
    from bl_ext.user_default.mpfb.services.humanservice import HumanService

    avatar_id = avatar["id"]
    clothes = outfit["clothes"][avatar_id]
    operations = ops_for(outfit, avatar_id)
    settings = HumanService.get_default_deserialization_settings()
    settings["subdiv_levels"] = 0
    body = HumanService.deserialize_from_dict(human_info(HumanService, avatar, clothes), settings)
    rig = body.parent
    bones = set(rig.data.bones.keys())
    meshes = [obj for obj in bpy.data.objects if obj.type == "MESH"]
    by_name = {obj.data.name.split(".", 1)[0]: obj for obj in meshes}
    missing = set([*clothes, avatar["hair"], avatar["brows"], "eyelashes01", "low-poly"]) - by_name.keys()
    if missing:
        raise ValueError(f"Missing MakeHuman meshes: {', '.join(sorted(missing))}")
    if avatar["eyes"] == "darkbrown":
        make_darkbrown_eyes()
    suit = by_name[clothes[0]]
    sleeves = ()
    if "cut_sleeves:forearm" in operations:
        sleeves = FOREARM_BONES
    if "cut_sleeves:upperarm" in operations:
        sleeves = ARM_BONES
    knee_z = None
    if "cut_shorts:above_knee" in operations:
        knee_z = (rig.matrix_world @ rig.data.bones["calf_l"].head_local).z
    if sleeves or knee_z is not None:
        unmask_body(body, clothes[0], bones, sleeves, knee_z)
    for mesh in meshes:
        bake_mesh(mesh)
    for operation in operations:
        if operation == "cut_sleeves:upperarm":
            cut_sleeves(suit, bones, ARM_BONES)
        elif operation == "cut_sleeves:forearm":
            cut_sleeves(suit, bones, FOREARM_BONES)
        elif operation == "cut_shorts:above_knee":
            cut_shorts(suit, knee_z)
        elif operation == "split:jacket,pants":
            split_clothes(suit, bones)
        elif operation == "gloves":
            add_gloves(body, bones)
    accessories = [by_name[name] for name in dict.fromkeys([*clothes, avatar["hair"]])]
    enforce_triangle_budget(meshes, accessories)
    bpy.ops.object.select_all(action="DESELECT")
    for obj in [rig, *meshes]:
        obj.select_set(True)
    bpy.context.view_layer.objects.active = rig
    raw.parent.mkdir(parents=True, exist_ok=True)
    bpy.ops.export_scene.gltf(
        filepath=str(raw), export_format="GLTF_SEPARATE", use_selection=True, export_apply=True,
        export_animations=False, export_yup=True, export_image_format="AUTO", export_texture_dir=str(TEXTURE_URI_DIR),
    )
    count = stage_character(raw, ready, texture_names(), outfit["materials"], {avatar["hair"], avatar["brows"], "eyelashes01"})
    if count > MAX_TRIANGLES:
        raise ValueError(f"{raw.stem}: exported {count} triangles (maximum {MAX_TRIANGLES})")
    return count


def check_texture(source: Path, target: Path) -> None:
    if target.is_symlink() or not target.is_file() or source.read_bytes() != target.read_bytes():
        raise ValueError(f"Shared texture content differs: {target.name}")


def publish(character_root: Path, ready: Path, models: list[Path]) -> None:
    """Publish complete model pairs after checking sharing and destination types."""
    shared = character_root / "textures"
    directories = [shared, character_root / "outfits", character_root / models[0].parent]
    textures = sorted((ready / "textures").glob("*.png"))
    outputs = [path for model in models for path in (model.with_suffix(".bin"), model)]
    lock = character_root / ".character-publish"
    lock.mkdir()
    try:
        for directory in directories:
            if directory.resolve() != directory or directory.exists() and not directory.is_dir():
                raise ValueError(f"Not a regular output directory: {directory.name}")
        for texture in textures:
            target = shared / texture.name
            if target.is_symlink() or target.exists():
                check_texture(texture, target)
        backups = {}
        for index, relative in enumerate(outputs):
            target = character_root / relative
            if target.is_symlink() or target.exists() and not target.is_file():
                raise ValueError(f"Not a regular model destination: {relative.as_posix()}")
            if target.exists():
                backup = ready.parent / f"original-{index}"
                backup.hardlink_to(target)
                backups[relative] = backup

        with ExitStack() as undo:
            for directory in directories:
                if not directory.exists():
                    directory.mkdir()
                    undo.callback(directory.rmdir)
            for texture in textures:
                target = shared / texture.name
                try:
                    target.hardlink_to(texture)
                except FileExistsError:
                    check_texture(texture, target)
                else:
                    undo.callback(target.unlink)
            for relative in outputs:
                target = character_root / relative
                (ready / relative).replace(target)
                if relative in backups:
                    undo.callback(backups[relative].replace, target)
                else:
                    undo.callback(target.unlink)
            undo.pop_all()
    finally:
        lock.rmdir()


def generate(character_root: Path, avatars: list[dict], outfit: dict, picks: list[int]) -> None:
    sport = outfit["sport"]
    character_root = character_root.resolve()
    with TemporaryDirectory(prefix=".character-export-", dir=character_root) as temporary:
        staging = Path(temporary)
        ready = staging / "ready"
        records = {}
        for pick in picks:
            relative = Path("outfits") / sport / f"avatar{pick}.gltf"
            raw = staging / f"avatar{pick}" / relative
            records[relative] = export_avatar(avatars[pick], outfit, raw, ready / relative)
        publish(character_root, ready, list(records))
        for relative, count in records.items():
            print(f"RS_CHARACTER: {relative.as_posix()} {count} triangles")


def main(argv: list[str]) -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("sport")
    parser.add_argument("avatar", type=int, nargs="*")
    args = parser.parse_args(argv)
    avatars, outfits = load_configs()
    if args.sport not in outfits:
        parser.error("unknown sport: " + args.sport)
    picks = args.avatar or list(range(len(avatars)))
    if any(not 0 <= pick < len(avatars) for pick in picks) or len(set(picks)) != len(picks):
        parser.error("avatars must be unique IDs from the roster")
    generate(CHARACTERS, avatars, outfits[args.sport], picks)


if __name__ == "__main__":
    try:
        main(sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else [])
    except (OSError, ValueError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
