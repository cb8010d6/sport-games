"""Plan the texture files and source records for a CC0 material ZIP."""

import re
from pathlib import PurePosixPath

NAME_RE = r"^(acg|kn|mh)_[a-z0-9_]+$"
RES_PX = {"1k": 1024, "2k": 2048}
ARM_CHANNELS = (("ao", 1.0), ("roughness", 1.0), ("metalness", 0.0))
_ROLES = {
    "color": "color",
    "normalgl": "normal_gl",
    "roughness": "roughness",
    "ambientocclusion": "ao",
    "metalness": "metalness",
    "opacity": "opacity",
}


def _require_maps(roles: dict[str, str]) -> None:
    missing = [role for role in ("color", "normal_gl") if role not in roles]
    if missing:
        raise ValueError("Missing required ZIP textures: " + ", ".join(missing))


def classify(entry_names: list[str]) -> dict[str, str]:
    """Map recognized texture roles to safe, unambiguous ZIP member names."""
    roles = {}
    for entry in entry_names:
        member = PurePosixPath(entry)
        if not entry or member.is_absolute() or any(char in entry for char in ("..", "\\", ":", "\0", "\n", "\r")):
            raise ValueError(f"Unsafe ZIP member name: {entry!r}")
        if entry.endswith("/") or member.suffix.lower() not in {".jpg", ".jpeg", ".png"}:
            continue
        prefix, separator, suffix = member.stem.rpartition("_")
        if not prefix or not separator:
            continue
        role = _ROLES.get(suffix.lower())
        if role is None:
            continue
        if role in roles:
            raise ValueError(f"Duplicate ZIP texture for {role}: {entry!r}")
        roles[role] = entry
    _require_maps(roles)
    return roles


def plan(name: str, res: str, roles: dict[str, str]) -> list[dict]:
    """Return output names, the archive members they use and their operations."""
    if not re.fullmatch(NAME_RE, name):
        raise ValueError("Name must start with acg_, kn_ or mh_ and use lowercase ASCII letters, digits and underscores")
    if res not in RES_PX:
        raise ValueError("Resolution must be 1k or 2k")
    _require_maps(roles)
    color = roles["color"]
    if "opacity" in roles:
        diffuse = {"out": f"{name}_diff_{res}.png", "inputs": [color, roles["opacity"]], "op": "rgba"}
    else:
        diffuse = {"out": f"{name}_diff_{res}.jpg", "inputs": [color], "op": "copy"}
    return [
        diffuse,
        {"out": f"{name}_nor_gl_{res}.jpg", "inputs": [roles["normal_gl"]], "op": "copy"},
        {"out": f"{name}_arm_{res}.jpg", "inputs": [roles[role] for role, _ in ARM_CHANNELS if role in roles],
         "op": "pack_arm"},
    ]


def credits_row(
    out_rel: str, page: str, asset_id: str, author: str, zip_name: str, zip_sha: str, cmd: str
) -> str:
    """Format a row matching the materials CREDITS table."""
    cells = (
        f"`{out_rel}`", "外部 CC0", page, asset_id, author, "CC0-1.0", "待填写下载日期（YYYY-MM-DD）",
        f"`{zip_name}` `{zip_sha}`", f"`{cmd}`",
    )
    return "| " + " | ".join(" ".join(cell.splitlines()).replace("|", r"\|") for cell in cells) + " |"
