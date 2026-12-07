class_name RSOutfit
extends RefCounted
## Shared baked character paths and per-instance material overrides.

const ROOT := "res://assets/shared/characters/"
const ROSTER_SIZE := 4
const ROSTER_PATH := ROOT + "roster/roster.json"

static var _avatars: Variant


static func path(sport: String, avatar: int) -> String:
	return ROOT + "outfits/%s/avatar%d.gltf" % [sport, posmod(avatar, ROSTER_SIZE)]


static func exists(sport: String, avatar: int) -> bool:
	return ResourceLoader.exists(path(sport, avatar))


static func roster() -> Array:
	if _avatars == null:
		_avatars = _read_roster(ROSTER_PATH)
	return _avatars.duplicate(true)


static func _read_roster(source: String) -> Array:
	if not FileAccess.file_exists(source):
		return []
	var document: Variant = JSON.parse_string(FileAccess.get_file_as_string(source))
	if not document is Dictionary or not document.get("avatars") is Array:
		return []
	return document["avatars"]


static func slots(root: Node, names: PackedStringArray) -> Dictionary:
	var found := {}
	if root != null and not names.is_empty():
		_collect_slots(root, names, found)
	return found


static func _collect_slots(node: Node, names: PackedStringArray, found: Dictionary) -> void:
	var instance := node as MeshInstance3D
	if instance != null and instance.mesh != null:
		for surface in instance.mesh.get_surface_count():
			var base := instance.mesh.surface_get_material(surface)
			if base != null and base.resource_name in names:
				if not found.has(base.resource_name):
					found[base.resource_name] = []
				found[base.resource_name].append([instance, surface])
	for child in node.get_children():
		_collect_slots(child, names, found)


static func paint(root: Node, name: String, material: Material) -> int:
	var surfaces: Array = slots(root, PackedStringArray([name])).get(name, [])
	for surface: Array in surfaces:
		(surface[0] as MeshInstance3D).set_surface_override_material(surface[1], material)
	return surfaces.size()
