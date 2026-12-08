class_name RSGolfCamera
extends RefCounted
## One player's camera and independently culled aim guide.

const MIN_ORBIT_TICKS := 150 ## 1.25 s; keep taps and immediate impacts steady
const DEFAULT_FOV := 65.0
const LANDING_SECONDS := 0.6
const CUP_SECONDS := 1.0
const CUP_AND_PLAYER_RANGE := 3.2 ## m; keep longer winning strokes at their original stance
const LANDING_HINT_HEIGHT := 13.0 ## displayed HUD pixels, independent of render scale
const LANDING_HINT_HALF_WIDTH := 7.0
const LANDING_HINT_HALO := 2.5
const LANDING_HINT_MARGIN := 18.0
const LANDING_HINT_CLEARANCE := 20.0 ## keep the hint clear of the ball and flag in screen space

var _focus := Vector3.ZERO
var _entry_eye := Vector3.ZERO
var _entry_focus := Vector3.ZERO
var _exit_eye := Vector3.ZERO
var _ready := false
var _was_moving := false
var _land_seconds := 0.0
var _cup_seconds := 0.0
var _line: MultiMeshInstance3D
var _marker: MeshInstance3D
var _revision := -1
var _hint_color := Color.WHITE
var _hint_vertices := PackedVector2Array([Vector2.ZERO, Vector2.ZERO, Vector2.ZERO])


func create_line(parent: Node3D, layer: int, color: Color) -> void:
	var mesh := BoxMesh.new()
	mesh.size = Vector3.ONE
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = color.lerp(Color.WHITE, 0.52)
	_hint_color = color.lerp(Color.WHITE, 0.28)
	mesh.material = material
	var segments := MultiMesh.new()
	segments.transform_format = MultiMesh.TRANSFORM_3D
	segments.mesh = mesh
	segments.instance_count = RSGolfAimPreview.MAX_SEGMENTS
	_line = MultiMeshInstance3D.new()
	_line.multimesh = segments
	_line.layers = layer
	_line.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(_line)
	var ring := TorusMesh.new()
	ring.inner_radius = 0.78
	ring.outer_radius = 1.0
	ring.rings = 32
	ring.ring_segments = 6
	ring.material = material
	_marker = MeshInstance3D.new()
	_marker.mesh = ring
	_marker.layers = layer
	_marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(_marker)
	reset()


func reset() -> void:
	_ready = false
	_was_moving = false
	_land_seconds = 0.0
	_cup_seconds = 0.0
	_revision = -1
	hide_aim()


func release() -> void:
	if is_instance_valid(_line):
		_line.queue_free()
		_marker.queue_free()


func hide_aim() -> void:
	if is_instance_valid(_line):
		_line.hide()
		_marker.hide()


func show_aim(preview: RSGolfAimPreview) -> void:
	if preview.points.size() < 2:
		hide_aim()
		return
	if _revision != preview.revision:
		_revision = preview.revision
		var count := 0
		for i in mini(preview.points.size() - 1, RSGolfAimPreview.MAX_SEGMENTS):
			var from := preview.points[i]
			var to := preview.points[i + 1]
			var d := to - from
			if d.length_squared() <= 0.000001:
				continue
			var width := clampf(preview.points[0].distance_to(from) * 0.003, 0.032, 0.38)
			var up := Vector3.FORWARD if absf(d.normalized().dot(Vector3.UP)) > 0.998 else Vector3.UP
			var basis := Basis.looking_at(d, up).scaled_local(Vector3(width, width, d.length()))
			_line.multimesh.set_instance_transform(count, Transform3D(basis, (from + to) * 0.5))
			count += 1
		_line.multimesh.visible_instance_count = count
		if preview.landing.is_finite():
			var landing := preview.landing
			var normal := preview.landing_normal
			var radius := clampf(preview.distance * 0.018, 0.16, 3.50)
			_marker.transform = Transform3D(Basis(Quaternion(Vector3.UP, normal)).scaled(Vector3.ONE * radius),
				landing + normal * (0.045 + radius * 0.036))
	_line.show()
	_marker.visible = preview.landing.is_finite()


func draw_landing_hint(hud: Control, camera: Camera3D, landing: Vector3, ball: Vector3, pin: Vector3) -> void:
	var anchor := landing_hint_position(camera, hud.size, landing, ball, pin)
	if not anchor.is_finite():
		return
	var tip := anchor - Vector2(0.0, 2.0)
	_hint_vertices[0] = tip
	_hint_vertices[1] = tip - Vector2(LANDING_HINT_HALF_WIDTH, LANDING_HINT_HEIGHT)
	_hint_vertices[2] = tip + Vector2(LANDING_HINT_HALF_WIDTH, -LANDING_HINT_HEIGHT)
	hud.draw_colored_polygon(_hint_vertices, _hint_color)
	for i in 3:
		hud.draw_line(_hint_vertices[i], _hint_vertices[(i + 1) % 3], RSUi.INK, LANDING_HINT_HALO, true)


static func landing_hint_position(camera: Camera3D, size: Vector2, landing: Vector3, ball: Vector3, pin: Vector3) -> Vector2:
	if not landing.is_finite() or not camera.is_position_in_frustum(landing):
		return Vector2.INF
	var render_size := camera.get_viewport().get_visible_rect().size
	if render_size.x <= 0.0 or render_size.y <= 0.0:
		return Vector2.INF
	var scale := size / render_size
	var anchor := camera.unproject_position(landing) * scale
	var margin := Vector2.ONE * LANDING_HINT_MARGIN
	if not Rect2(margin, size - margin * 2.0).has_point(anchor):
		return Vector2.INF
	var centre := anchor - Vector2(0.0, LANDING_HINT_HEIGHT * 0.5)
	if camera.is_position_in_frustum(ball) and centre.distance_to(camera.unproject_position(ball) * scale) < LANDING_HINT_CLEARANCE:
		return Vector2.INF
	# A front-facing hint must stay clear of the pole as well as the cup.
	if camera.is_position_in_frustum(pin) or camera.is_position_in_frustum(pin + Vector3.UP * 1.8):
		var foot := camera.unproject_position(pin) * scale
		var top := camera.unproject_position(pin + Vector3.UP * 1.8) * scale
		if centre.distance_to(Geometry2D.get_closest_point_to_segment(centre, foot, top)) < LANDING_HINT_CLEARANCE:
			return Vector2.INF
	return anchor


func flyover(camera: Camera3D, surface: RSGolfSurface, tee: Vector3, pin: Vector3,
		heading: Vector3, elapsed: float, duration: float) -> void:
	hide_aim()
	var shoulder := _above(surface, tee - heading * 4.0 + Vector3.UP * 2.0)
	RSIntro.apply(camera, elapsed, duration, tee - heading * 24.0 + Vector3.UP * 22.0,
		pin + Vector3.UP * 60.0, shoulder, pin, tee + heading * 5.0 + Vector3.UP * 0.4, 78.0, DEFAULT_FOV)
	camera.global_position = _above(surface, camera.global_position)
	_ready = false


func update(camera: Camera3D, surface: RSGolfSurface, at: Vector3, heading: Vector3,
		motion: RSGolfBall, putting: bool, delta: float, golfer := Vector3.INF,
		trajectory: RSGolfTrajectory = null, alpha := 1.0) -> void:
	var moving := motion.active()
	if moving and not _was_moving:
		_entry_eye = camera.global_position - at if _ready else -heading * 4.0 + Vector3.UP * 2.0
		_entry_focus = _focus - at if _ready else heading * 3.0
		_cup_seconds = 0.0
	if _was_moving and not moving:
		_land_seconds = LANDING_SECONDS
		if motion.mode == RSGolfBall.Mode.HOLED:
			_cup_seconds = CUP_SECONDS
	_was_moving = moving
	var eye := at - heading * (2.5 if putting else 4.0) + Vector3.UP * (0.8 if putting else 2.0)
	var target := at + heading * (3.0 if putting else 5.0) + Vector3.UP * 0.32
	var blend := 1.0 - exp(-delta * 8.0) if _ready and delta > 0.0 else 1.0
	if moving and trajectory != null:
		var t := trajectory.display_tick(alpha)
		var settle := smoothstep(0.0, minf(30.0, maxf(1.0, trajectory.length * 0.25)), t)
		var end := motion.first_ground_tick if motion.first_ground_tick >= MIN_ORBIT_TICKS else trajectory.length
		var orbit := not trajectory.rolling_start and end >= MIN_ORBIT_TICKS
		var angle := TAU * smoothstep(0.0, maxf(1.0, end), t) if orbit else 0.0
		var offset := -trajectory.heading.rotated(Vector3.UP, angle) * (6.0 if orbit else 2.7)
		offset.y = 2.6 if orbit else 1.05
		_exit_eye = _entry_eye.lerp(offset, settle)
		eye = at + _exit_eye
		target = at + _entry_focus * (1.0 - settle)
		# Interpolate in the ball's frame. A world-space spring lags fast shots by metres.
		blend = 1.0
	elif _cup_seconds > 0.0:
		eye = at - heading * 1.6 + Vector3.UP * 1.1
		target = at
		if golfer.is_finite() and golfer.distance_squared_to(at) <= CUP_AND_PLAYER_RANGE * CUP_AND_PLAYER_RANGE:
			var portrait := golfer + Vector3.UP * 0.78
			target = at.lerp(portrait, 0.44)
			eye = target - heading * 2.8 + heading.cross(Vector3.UP) * 1.1 + Vector3.UP * 1.5
	elif _land_seconds > 0.0:
		eye = at + _exit_eye
		target = at
	_land_seconds = maxf(0.0, _land_seconds - delta)
	_cup_seconds = maxf(0.0, _cup_seconds - delta)
	camera.global_position = _above(surface, camera.global_position.lerp(eye, blend))
	_focus = _focus.lerp(target, blend)
	if camera.global_position.distance_squared_to(_focus) > 0.000001:
		var up := Vector3.UP if absf(camera.global_position.direction_to(_focus).dot(Vector3.UP)) < 0.999 else Vector3.FORWARD
		camera.look_at(_focus, up)
	camera.fov = DEFAULT_FOV
	_ready = true


static func _above(surface: RSGolfSurface, point: Vector3) -> Vector3:
	var above := point
	if surface.contains_xz(point.x, point.z):
		above.y = maxf(point.y, surface.height_at(point.x, point.z) + 0.45)
	return above
