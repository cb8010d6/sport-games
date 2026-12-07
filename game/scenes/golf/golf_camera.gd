class_name RSGolfCamera
extends RefCounted
## A player's view and aim line. The same terrain height keeps both above the visible surface.

const DEFAULT_FOV := 65.0
const LANDING_SECONDS := 0.6
const CUP_SECONDS := 1.0
const AIM_SEGMENTS := 12
const AIM_LINE_LENGTH := 45.0 ## m of the aim vector displayed
const AIM_CLEARANCE := 0.13 ## m

var _focus := Vector3.ZERO
var _ready := false
var _was_moving := false
var _land_seconds := 0.0
var _cup_seconds := 0.0
var _line: MultiMeshInstance3D
var _anchor := Vector3.INF
var _end := Vector3.INF


func create_line(parent: Node3D, layer: int, color: Color) -> void:
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.045, 0.045, 1.0)
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = color
	mesh.material = material
	var segments := MultiMesh.new()
	segments.transform_format = MultiMesh.TRANSFORM_3D
	segments.mesh = mesh
	segments.instance_count = AIM_SEGMENTS
	_line = MultiMeshInstance3D.new()
	_line.multimesh = segments
	_line.layers = layer
	_line.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(_line)
	reset()


func reset() -> void:
	_ready = false
	_was_moving = false
	_land_seconds = 0.0
	_cup_seconds = 0.0
	_anchor = Vector3.INF
	_end = Vector3.INF
	hide_aim()


func release() -> void:
	if is_instance_valid(_line):
		_line.queue_free()


func hide_aim() -> void:
	if is_instance_valid(_line):
		_line.hide()


func show_aim(surface: RSGolfSurface, at: Vector3, heading: Vector3, reach: float) -> void:
	var end := at + heading * minf(reach, AIM_LINE_LENGTH)
	if _anchor != at or _end != end:
		_anchor = at
		_end = end
		var from := at + Vector3.UP * AIM_CLEARANCE
		var count := 0
		for i in AIM_SEGMENTS:
			var to := at.lerp(end, float(i + 1) / AIM_SEGMENTS)
			if not surface.contains_xz(to.x, to.z):
				break
			to.y = surface.height_at(to.x, to.z) + AIM_CLEARANCE
			var d := to - from
			if d.length_squared() <= 0.000001:
				break
			var basis := Basis.looking_at(d).scaled_local(Vector3(1.0, 1.0, d.length()))
			_line.multimesh.set_instance_transform(i, Transform3D(basis, (from + to) * 0.5))
			from = to
			count += 1
		_line.multimesh.visible_instance_count = count
	_line.show()


func flyover(camera: Camera3D, surface: RSGolfSurface, tee: Vector3, pin: Vector3,
		heading: Vector3, elapsed: float, duration: float) -> void:
	hide_aim()
	var shoulder := _above(surface, tee - heading * 4.0 + Vector3.UP * 2.0)
	RSIntro.apply(camera, elapsed, duration, tee - heading * 24.0 + Vector3.UP * 22.0,
		pin + Vector3.UP * 60.0, shoulder, pin, tee + heading * 5.0 + Vector3.UP * 0.4, 78.0, DEFAULT_FOV)
	camera.global_position = _above(surface, camera.global_position)
	_ready = false


func update(camera: Camera3D, surface: RSGolfSurface, at: Vector3, heading: Vector3,
		motion: RSGolfBall, putting: bool, delta: float) -> void:
	var moving := motion.active()
	if _was_moving and not moving:
		_land_seconds = LANDING_SECONDS
		if motion.mode == RSGolfBall.Mode.HOLED:
			_cup_seconds = CUP_SECONDS
	_was_moving = moving
	var eye := at - heading * (2.5 if putting else 4.0) + Vector3.UP * (0.8 if putting else 2.0)
	var target := at + heading * (3.0 if putting else 5.0) + Vector3.UP * 0.32
	if _cup_seconds > 0.0:
		eye = at - heading * 1.6 + Vector3.UP * 1.1
		target = at
	elif motion.mode == RSGolfBall.Mode.FLIGHT:
		var travel := Vector3(motion.velocity.x, 0.0, motion.velocity.z)
		var direction := travel.normalized() if travel.length_squared() > 0.25 else heading
		var lead := clampf(travel.length() * 0.22, 4.0, 12.0)
		eye = at - direction * (lead + 1.0) + Vector3.UP * 3.6
		target = at + direction * lead * 0.5
	elif _land_seconds > 0.0 or (motion.mode == RSGolfBall.Mode.ROLL and not putting):
		eye = at + heading.cross(Vector3.UP) * 4.8 - heading * 2.0 + Vector3.UP * 2.0
		target = at
		if RSSettings.camera_shake and _land_seconds > 0.0:
			eye.y += sin(_land_seconds * 42.0) * _land_seconds * 0.07
	_land_seconds = maxf(0.0, _land_seconds - delta)
	_cup_seconds = maxf(0.0, _cup_seconds - delta)
	var blend := 1.0 - exp(-delta * 8.0) if _ready and delta > 0.0 else 1.0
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
