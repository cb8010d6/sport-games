extends RefCounted
## RSCourtLines layouts and the court_surface shader interface. No textures needed: without the
## base maps RSPbr warns and the material still carries its lines. Visual quality is not checked.

const EXPECTED_COUNT := {"tennis": 11, "table_tennis": 5, "beach_volleyball": 4}
const EPS := 0.0001


static func run(check: Callable) -> void:
	for layout: String in RSCourtLines.LAYOUTS:
		_layout(check, layout)
	_tennis(check)
	_table(check)
	_shader(check)


static func _layout(check: Callable, layout: String) -> void:
	var segs := RSCourtLines.segments(layout)
	var half := RSCourtLines.extent(layout) * 0.5 + Vector2(EPS, EPS)
	check.call(segs.size() == EXPECTED_COUNT[layout], "court lines: %s segment count" % layout)
	check.call(segs.size() <= RSCourtLines.MAX_SEGMENTS, "court lines: %s fits the shader array" % layout)
	var inside := true
	for s: Vector4 in segs:
		inside = inside and absf(s.x) <= half.x and absf(s.z) <= half.x and absf(s.y) <= half.y and absf(s.w) <= half.y
	check.call(inside, "court lines: every %s segment lies within the court extent" % layout)
	var size := RSCourtLines.extent(layout) + Vector2(4.0, 4.0)
	var mat := RSCourtLines.material(layout, "clean_asphalt", size, {"tape": 1.0})
	check.call(mat.get_shader_parameter("seg_count") == segs.size(), "court lines: %s material seg_count" % layout)
	var packed: PackedVector4Array = mat.get_shader_parameter("segs")
	var same := packed.size() == RSCourtLines.MAX_SEGMENTS
	for i in segs.size():
		same = same and packed[i] == segs[i]
	check.call(same, "court lines: %s material segments match segments()" % layout)
	check.call(mat.get_shader_parameter("plane_size") == size, "court lines: %s plane size passed through" % layout)
	check.call(is_equal_approx(mat.get_shader_parameter("line_w"), RSCourtLines.LINE_W[layout]), "court lines: %s default line width" % layout)
	check.call(mat.get_shader_parameter("tape") == 1.0, "court lines: params override uniforms")


static func _has(segs: PackedVector4Array, want: Vector4) -> bool:
	for s: Vector4 in segs:
		if s.is_equal_approx(want) or s.is_equal_approx(Vector4(want.z, want.w, want.x, want.y)):
			return true
	return false


static func _tennis(check: Callable) -> void:
	var segs := RSCourtLines.segments("tennis")
	check.call(_has(segs, Vector4(-11.885, 5.485, 11.885, 5.485)) and _has(segs, Vector4(-11.885, -5.485, 11.885, -5.485)), "court lines: tennis doubles sidelines at z = ±5.485")
	check.call(_has(segs, Vector4(-11.885, 4.115, 11.885, 4.115)) and _has(segs, Vector4(-11.885, -4.115, 11.885, -4.115)), "court lines: tennis singles sidelines at z = ±4.115")
	check.call(_has(segs, Vector4(11.885, -5.485, 11.885, 5.485)) and _has(segs, Vector4(-11.885, -5.485, -11.885, 5.485)), "court lines: tennis baselines at x = ±11.885")
	check.call(_has(segs, Vector4(6.4, -4.115, 6.4, 4.115)) and _has(segs, Vector4(-6.4, 0.0, 6.4, 0.0)), "court lines: tennis service and centre service lines")
	check.call(_has(segs, Vector4(11.885, 0.0, 11.785, 0.0)), "court lines: tennis centre mark is 0.10 m")


static func _table(check: Callable) -> void:
	var segs := RSCourtLines.segments("table_tennis")
	check.call(_has(segs, Vector4(-1.36, -0.7525, 1.36, -0.7525)), "court lines: table edge line inset half its width")
	check.call(RSCourtLines.thin_from("table_tennis") == 4 and segs[4].y == 0.0 and segs[4].w == 0.0, "court lines: table centre line is the thin last segment")
	var mat := RSCourtLines.material("table_tennis", "clean_asphalt", RSCourtLines.extent("table_tennis"))
	check.call(mat.get_shader_parameter("thin_from") == 4 and is_equal_approx(mat.get_shader_parameter("thin_w"), 0.003), "court lines: table material draws a 3 mm centre line")
	check.call(RSCourtLines.thin_from("tennis") == RSCourtLines.MAX_SEGMENTS, "court lines: other layouts have no thin segments")


static func _shader(check: Callable) -> void:
	# The uniform list comes from the shader compiler: a syntax error leaves it empty.
	var names := PackedStringArray()
	for uniform: Dictionary in RSCourtLines.SHADER.get_shader_uniform_list():
		names.append(uniform["name"])
	for name in ["albedo_tex", "normal_tex", "orm_tex", "size_m", "plane_size", "coat_col", "line_col", "line_w", "wear", "tape", "seg_count", "segs", "thin_from", "thin_w"]:
		check.call(names.has(name), "court lines: shader exposes uniform " + name)
	# Attach to a mesh in the tree so the renderer builds the material (errors fail the run).
	var mesh := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = RSCourtLines.extent("tennis") + Vector2(6.0, 4.0)
	mesh.mesh = plane
	mesh.material_override = RSCourtLines.material("tennis", "clean_asphalt", plane.size, {"coat_col": Color(0.1, 0.3, 0.5)})
	(Engine.get_main_loop() as SceneTree).root.add_child(mesh)
	mesh.queue_free()
