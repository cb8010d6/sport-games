class_name RSCourtLines
## Standard court markings for the shared court shader (shaders/court_surface.gdshader) and a
## one-step material builder. Projects pick a layout and a base material; the lines are drawn in
## the shader, never baked into textures.
## Coordinates: metres, origin at the court centre, +X along the long side, Z across. Segments
## are line centre lines (ax, az, bx, bz). The caller's mesh is a PlaneMesh whose size is the
## court extent plus any run-off; pass that size as plane_size.
## Recommended bases: hard court = "clean_asphalt" + a blue / green coat_col; clay = "red_sand" +
## tape = 1; beach volleyball = "sand_01"; table tennis = the project's own table-top material.
## red_sand and sand_01 arrive with card 58-15; without textures RSPbr warns and the lines still draw.

const LAYOUTS := ["tennis", "table_tennis", "beach_volleyball"]
const MAX_SEGMENTS := 64            ## size of the shader's segs array
const SHADER := preload("res://shaders/court_surface.gdshader")

const TENNIS_LENGTH := 23.77        ## m, baseline to baseline
const TENNIS_DOUBLES_W := 10.97     ## m
const TENNIS_SINGLES_W := 8.23      ## m
const TENNIS_SERVICE := 6.40        ## m, net to service line
const TENNIS_CENTRE_MARK := 0.10    ## m, inward from each baseline
const TABLE_LENGTH := 2.74          ## m
const TABLE_WIDTH := 1.525          ## m
const TABLE_EDGE_W := 0.02          ## m, edge lines lie on the table along its edges
const TABLE_CENTRE_W := 0.003       ## m, doubles centre line
const SAND_LENGTH := 16.0           ## m
const SAND_WIDTH := 8.0             ## m
const LINE_W := {"tennis": 0.05, "table_tennis": TABLE_EDGE_W, "beach_volleyball": 0.06}  ## m
const SIZE_M := {"tennis": 3.0, "table_tennis": 1.5, "beach_volleyball": 3.0}  ## m per base texture


static func extent(layout: String) -> Vector2:
	## The court itself (no run-off), metres: x along the long side, y across.
	match layout:
		"tennis":
			return Vector2(TENNIS_LENGTH, TENNIS_DOUBLES_W)
		"table_tennis":
			return Vector2(TABLE_LENGTH, TABLE_WIDTH)
		"beach_volleyball":
			return Vector2(SAND_LENGTH, SAND_WIDTH)
	push_error("RSCourtLines: unknown layout '%s'" % layout)
	return Vector2.ZERO


static func segments(layout: String) -> PackedVector4Array:
	## Line centre lines in court coordinates. For table_tennis the centre line is last (see
	## thin_from()); its edge lines are inset by half a line width so they stay on the table.
	var out := PackedVector4Array()
	match layout:
		"tennis":
			var hx := TENNIS_LENGTH * 0.5
			var dz := TENNIS_DOUBLES_W * 0.5
			var sz := TENNIS_SINGLES_W * 0.5
			for sx: float in [-1.0, 1.0]:
				out.append(Vector4(sx * hx, -dz, sx * hx, dz))                                   # baseline
				out.append(Vector4(-hx, sx * dz, hx, sx * dz))                                   # doubles sideline
				out.append(Vector4(-hx, sx * sz, hx, sx * sz))                                   # singles sideline
				out.append(Vector4(sx * TENNIS_SERVICE, -sz, sx * TENNIS_SERVICE, sz))           # service line
				out.append(Vector4(sx * hx, 0.0, sx * (hx - TENNIS_CENTRE_MARK), 0.0))           # centre mark
			out.append(Vector4(-TENNIS_SERVICE, 0.0, TENNIS_SERVICE, 0.0))                       # centre service line
		"table_tennis":
			var hx := TABLE_LENGTH * 0.5 - TABLE_EDGE_W * 0.5
			var hz := TABLE_WIDTH * 0.5 - TABLE_EDGE_W * 0.5
			out.append(Vector4(-hx, -hz, -hx, hz))
			out.append(Vector4(hx, -hz, hx, hz))
			out.append(Vector4(-hx, -hz, hx, -hz))
			out.append(Vector4(-hx, hz, hx, hz))
			out.append(Vector4(-hx, 0.0, hx, 0.0))                                               # centre line
		"beach_volleyball":
			var hx := SAND_LENGTH * 0.5
			var hz := SAND_WIDTH * 0.5
			out.append(Vector4(-hx, -hz, -hx, hz))
			out.append(Vector4(hx, -hz, hx, hz))
			out.append(Vector4(-hx, -hz, hx, -hz))
			out.append(Vector4(-hx, hz, hx, hz))
		_:
			push_error("RSCourtLines: unknown layout '%s'" % layout)
	return out


static func thin_from(layout: String) -> int:
	## Index of the first segment drawn at the thin width (MAX_SEGMENTS: none).
	return 4 if layout == "table_tennis" else MAX_SEGMENTS


static func material(layout: String, base_id: String, plane_size: Vector2, params: Dictionary = {}) -> ShaderMaterial:
	## Court material: RSPbr maps of base_id, the layout's lines and default widths. params
	## overrides any shader uniform (coat_col, tape, wear, line_col, size_m, ...).
	var m := ShaderMaterial.new()
	m.shader = SHADER
	var t := RSPbr.maps(base_id)
	m.set_shader_parameter("albedo_tex", t[0])
	m.set_shader_parameter("normal_tex", t[1])
	m.set_shader_parameter("orm_tex", t[2])
	m.set_shader_parameter("size_m", SIZE_M.get(layout, 3.0))
	m.set_shader_parameter("plane_size", plane_size)
	m.set_shader_parameter("line_w", LINE_W.get(layout, 0.05))
	m.set_shader_parameter("thin_from", thin_from(layout))
	m.set_shader_parameter("thin_w", TABLE_CENTRE_W)
	var segs := segments(layout)
	m.set_shader_parameter("seg_count", mini(segs.size(), MAX_SEGMENTS))
	segs.resize(MAX_SEGMENTS)       # the shader array has a fixed length; unused entries are zero
	m.set_shader_parameter("segs", segs)
	for k: String in params:
		m.set_shader_parameter(k, params[k])
	return m
