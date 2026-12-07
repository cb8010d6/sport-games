extends RefCounted
## Shared outfit paths and material slots can be tested without downloaded assets.


static func run(check: Callable) -> void:
	check.call(RSOutfit.path("ski", 5) == RSOutfit.ROOT + "outfits/ski/avatar1.gltf", "outfit avatar wraps above roster size")
	check.call(RSOutfit.path("x", -1) == RSOutfit.ROOT + "outfits/x/avatar3.gltf", "negative outfit avatar wraps")
	check.call(not RSOutfit.exists("_missing_outfit_test", 0), "missing outfit can fall back")
	check.call(RSOutfit._read_roster("res://tests/_missing_roster_test.json").is_empty(), "missing roster reads as empty")

	var root := MeshInstance3D.new()
	var sibling := MeshInstance3D.new()
	var nested := Node3D.new()
	var mesh := ArrayMesh.new()
	_add_surface(mesh, "jacket")
	_add_surface(mesh, "pants")
	root.mesh = mesh
	sibling.mesh = mesh
	root.add_child(nested)
	nested.add_child(sibling)
	var found := RSOutfit.slots(root, PackedStringArray(["jacket", "skin"]))
	check.call(found.keys() == ["jacket"] and found["jacket"] == [[root, 0], [sibling, 0]],
		"slots cover the root and descendants and omit unrelated materials")

	var override := StandardMaterial3D.new()
	check.call(RSOutfit.paint(root, "jacket", override) == 2, "paint returns the exact number of surfaces")
	check.call(root.get_surface_override_material(0) == override
		and sibling.get_surface_override_material(0) == override
		and root.get_surface_override_material(1) == null,
		"paint changes only the named surfaces on their own instances")
	check.call(RSOutfit.paint(sibling, "jacket", null) == 1 and root.get_surface_override_material(0) == override
		and sibling.get_surface_override_material(0) == null and mesh.surface_get_material(0).resource_name == "jacket",
		"clearing one override preserves the shared base and the other instance")
	check.call(RSOutfit.paint(root, "skin", override) == 0, "painting an absent slot has no effect")
	root.free()


static func _add_surface(mesh: ArrayMesh, name: String) -> void:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.UP])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var material := StandardMaterial3D.new()
	material.resource_name = name
	mesh.surface_set_material(mesh.get_surface_count() - 1, material)
