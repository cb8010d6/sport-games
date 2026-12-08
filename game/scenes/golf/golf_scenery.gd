class_name RSGolfScenery
extends RefCounted
## Decorative terrain beyond the play surface. The coastal side opens onto the sea, while
## the estate has a continuous rolling skyline. Neither surface is part of golf physics.

const SECTORS := 112
const RADII := [0.92, 1.12, 1.37, 1.67, 2.04, 2.6]
const RIDGE := [0.0, 0.0, 0.56, 1.0, 0.72, 0.20]
const HEIGHTS := [-9.0, -5.0, 1.0, 3.0, -2.0, -8.0]


static func add_horizon(parent: Node3D, course_area: Rect2, links: bool, sea_level: float) -> void:
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	var centre := course_area.get_center()
	var extent := course_area.size * 0.56
	var base_y := sea_level if links else 0.0
	for ring in RADII.size():
		for sector in SECTORS:
			var angle := TAU * float(sector) / SECTORS
			var radial := Vector2(cos(angle), sin(angle))
			var warp := 1.0 + sin(angle * 5.0 + float(ring) * 0.8) * 0.055
			var p := centre + radial * extent * (float(RADII[ring]) * warp)
			var waves := sin(angle * 3.0 + 0.7) * 0.42 + sin(angle * 7.0 - 2.3) * 0.25
			waves += sin(angle * 13.0 + 0.8) * 0.15 + cos(angle * 19.0) * 0.08
			var land := 1.0
			if links:
				# Two headlands leave the centre of the westward view open.
				land = smoothstep(-0.91, 0.22, radial.x + absf(radial.y) * 0.35)
			var rise := (0.46 + waves * 0.58) * (20.0 if links else 28.0) * float(RIDGE[ring])
			var y := base_y + lerpf(-11.0, float(HEIGHTS[ring]) + rise, land)
			var shade := clampf(0.34 + waves * 0.38 + float(ring) * 0.075, 0.0, 1.0)
			var dark := Color(0.33, 0.43, 0.40) if links else Color(0.30, 0.37, 0.28)
			var haze := Color(0.53, 0.60, 0.58) if links else Color(0.51, 0.54, 0.43)
			mesh.set_color(dark.lerp(haze, shade))
			mesh.add_vertex(Vector3(p.x, y, p.y))
	for ring in RADII.size() - 1:
		for sector in SECTORS:
			var next := (sector + 1) % SECTORS
			var a := ring * SECTORS + sector
			var b := ring * SECTORS + next
			var c := a + SECTORS
			var d := b + SECTORS
			for vertex: int in [a, c, b, b, c, d]:
				mesh.add_index(vertex)
	mesh.generate_normals()
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	# The colour already includes distance haze. Scene fog at these distances erased the
	# palette and produced a pale strip; the far ridge also needs no direct highlights.
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.disable_fog = true
	var terrain := MeshInstance3D.new()
	terrain.name = "DistantHeadlands" if links else "DistantHills"
	terrain.mesh = mesh.commit()
	terrain.material_override = material
	terrain.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(terrain)
