"""Pack an offline CC0 material ZIP for RSPbr with Blender's bundled image tools.

    blender --background --factory-startup --python tools/blender/pack_material.py -- ZIP OUT_ROOT NAME RES

The longest edge is resized to 1K or 2K without changing aspect ratio. Normal
maps are not renormalized. Fill the author and download date in the printed
CREDITS rows from the original source before committing a material.
"""

import argparse
import hashlib
import re
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import BadZipFile, ZipFile

import bpy
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from cc0_material import ARM_CHANNELS, RES_PX, classify, credits_row, plan  # noqa: E402


def read_pixels(entry: str, content: bytes, edge_px: int) -> np.ndarray:
    image = bpy.data.images.new(Path(entry).name, 1, 1)
    try:
        # Blender can decode directly from a packed image, without extracting the ZIP.
        image.filepath_raw = Path(entry).name
        image.source = "FILE"
        image.pack(data=content, data_len=len(content))
        image.colorspace_settings.name = "Non-Color"
        width, height = image.size
        if not width or not height:
            raise ValueError(f"Could not decode ZIP texture: {entry}")
        factor = edge_px / max(width, height)
        width, height = max(1, round(width * factor)), max(1, round(height * factor))
        if (width, height) != tuple(image.size):
            image.scale(width, height)
        pixels = np.empty((height, width, 4), np.float32)
        image.pixels.foreach_get(pixels.ravel())
        return pixels
    finally:
        bpy.data.images.remove(image)


def save_pixels(out: Path, pixels: np.ndarray) -> None:
    height, width, _ = pixels.shape
    has_alpha = out.suffix == ".png"
    image = bpy.data.images.new(out.stem, width, height, alpha=has_alpha, float_buffer=False)
    try:
        image.colorspace_settings.name = "Non-Color"
        image.pixels.foreach_set(pixels.ravel())
        image.file_format = "PNG" if has_alpha else "JPEG"
        image.save(filepath=str(out), quality=90)
    finally:
        bpy.data.images.remove(image)


def pack_textures(archive: ZipFile, roles: dict[str, str], jobs: list[dict], output: Path, edge_px: int) -> dict[str, str]:
    hashes = {}
    shape = None

    def load(entry: str) -> np.ndarray:
        nonlocal shape
        content = archive.read(entry)
        hashes[entry] = hashlib.sha256(content).hexdigest()
        pixels = read_pixels(entry, content, edge_px)
        if shape is None:
            shape = pixels.shape
        elif pixels.shape != shape:
            raise ValueError(f"ZIP texture aspect ratio differs from Color: {entry}")
        return pixels

    for job in jobs:
        if job["op"] == "pack_arm":
            pixels = np.ones(shape, np.float32)
            for channel, (role, default) in enumerate(ARM_CHANNELS):
                pixels[..., channel] = load(roles[role])[..., 0] if role in roles else default
        else:
            pixels = load(job["inputs"][0])
            if job["op"] == "rgba":
                pixels[..., 3] = load(job["inputs"][1])[..., 0]
        save_pixels(output / job["out"], pixels)
    return hashes


def print_credits(name: str, res: str, zip_name: str, zip_hash: str, jobs: list[dict], hashes: dict[str, str]) -> None:
    # An ambientCG download filename supplies the asset ID. Other sources require manual provenance.
    ambient_id = re.fullmatch(r"([A-Za-z0-9]+)_\d+K-(?:JPG|PNG)\.zip", zip_name, re.IGNORECASE)
    if name.startswith("acg_") and ambient_id:
        asset_id = ambient_id[1]
        page = f"https://ambientcg.com/view?id={asset_id}"
    else:
        asset_id, page = "待填写资产 ID", "待填写原始页面"
    author = "待核对作者"
    cmd = (f'blender --background --factory-startup --python tools/blender/pack_material.py -- '
           f'"{zip_name}" <OUT_ROOT> {name} {res} (Blender {bpy.app.version_string})')
    print(f"SHA-256 {zip_hash}  {zip_name}")
    for entry, digest in hashes.items():
        print(f"SHA-256 {digest}  {entry}")
    for job in jobs:
        print(credits_row(f"{name}/{job['out']}", page, asset_id, author, zip_name, zip_hash, cmd))


def main(argv: list[str]) -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("zip", type=Path)
    parser.add_argument("out_root", type=Path)
    parser.add_argument("name")
    parser.add_argument("res", choices=RES_PX)
    args = parser.parse_args(argv)
    root = args.out_root.resolve()
    with args.zip.open("rb") as source, ZipFile(source) as archive:
        roles = classify([member.orig_filename for member in archive.infolist()])
        jobs = plan(args.name, args.res, roles)
        dest = root / args.name
        if dest.is_symlink() or dest.exists() and (not dest.is_dir() or any(dest.iterdir())):
            raise ValueError(f"Output directory must be absent or empty: {args.name}")
        source.seek(0)
        zip_hash = hashlib.file_digest(source, "sha256").hexdigest()
        source.seek(0)
        root.mkdir(parents=True, exist_ok=True)
        with TemporaryDirectory(prefix=".pack-material-", dir=root) as temporary:
            staging = Path(temporary) / args.name
            staging.mkdir()
            hashes = pack_textures(archive, roles, jobs, staging, RES_PX[args.res])
            # A nonempty directory still fails here if someone adds files during processing.
            if dest.is_symlink():
                raise ValueError(f"Output directory became a symlink: {args.name}")
            if dest.exists():
                dest.rmdir()
            staging.rename(dest)
    print_credits(args.name, args.res, args.zip.name, zip_hash, jobs, hashes)


if __name__ == "__main__":
    try:
        main(sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else [])
    except (BadZipFile, OSError, ValueError) as error:
        print(error, file=sys.stderr)
        sys.exit(1)
