class_name RSGolfState
extends RefCounted
## A player's scene, hand input and camera state around the shared rules and physical ball.

class PresentedBall extends RSGolfBall:
	## Observe the exact first terrain sweep before bounce resolution can advance past it.
	## This does not emit a scoring outcome or alter the physical shot.
	var landing_point := Vector3.INF
	var landing_tick := -1
	var landing_normal := Vector3.UP
	var landing_lie := RSGolfCourse.Lie.FAIRWAY
	var _awaiting_landing := false

	func reset(world: RSGolfWorld, at: Vector3) -> bool:
		landing_point = Vector3.INF
		_awaiting_landing = false
		return super.reset(world, at)

	func strike(initial_velocity: Vector3, initial_spin := Vector3.ZERO, rolling := false) -> bool:
		if not super.strike(initial_velocity, initial_spin, rolling):
			return false
		landing_point = Vector3.INF
		_awaiting_landing = not rolling
		return true

	func _resolve_solid() -> void:
		if _awaiting_landing and mode == Mode.FLIGHT:
			for i in _hit.count:
				if _hit.solid_kinds[i] != RSGolfWorldHit.Kind.TERRAIN or velocity.dot(_hit.normals[i]) >= 0.0:
					continue
				var normal := _hit.normals[i]
				landing_point = _hit.point if _hit.kind == RSGolfWorldHit.Kind.TERRAIN else _hit.centre - normal * RADIUS
				landing_tick = age_ticks
				landing_normal = normal
				landing_lie = _world.lie_at(landing_point) as RSGolfCourse.Lie
				_awaiting_landing = false
				break
		super._resolve_solid()


class Visual extends RefCounted:
	## Read-only presentation: inflated mesh radius never enters the physical ball or rules.
	const MIN_DIAMETER := 8.0  ## output pixels of this player's actual 3D viewport
	const SAMPLES := 16
	const SAMPLE_SECONDS := 0.025
	const TRAIL_SECONDS := 0.4
	const TRAIL_LENGTH := 5.0  ## m of actual rendered history, not a predicted trajectory
	const TRAIL_ALPHA := 0.22
	const RING_RADIUS := 0.18  ## m; at least this large on supported land
	const RING_CLEARANCE := 0.006  ## m above the rendered terrain
	const GRAINS := 9
	const LANDING_SECONDS := 0.55

	var ball: MeshInstance3D
	var trail: MultiMeshInstance3D
	var ring: MeshInstance3D
	var landing: MultiMeshInstance3D
	var display_radius := RSGolfBall.RADIUS
	var _instances := MultiMesh.new()
	var _positions := PackedVector3Array()
	var _times := PackedFloat64Array()
	var _head := -1
	var _count := 0
	var _clock := 0.0
	var _last_sample := -INF
	var _flight := false
	var _color := Color.WHITE
	var _landing_at := Vector3.ZERO
	var _landing_basis := Basis.IDENTITY
	var _landing_color := Color.WHITE
	var _landing_age := LANDING_SECONDS
	var _landing_sand := false
	var _grass_mesh := _grass_fragment()
	var _sand_mesh := SphereMesh.new()

	func _init(parent: Node3D, color: Color, layer: int) -> void:
		_color = color
		_positions.resize(SAMPLES)
		_times.resize(SAMPLES)
		ball = MeshInstance3D.new()
		var sphere := SphereMesh.new()
		sphere.radius = RSGolfBall.RADIUS
		sphere.height = RSGolfBall.RADIUS * 2.0
		sphere.radial_segments = 16
		sphere.rings = 8
		ball.mesh = sphere
		ball.material_override = _material(Color.WHITE.lerp(color, 0.2))
		ball.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		ball.layers = layer
		parent.add_child(ball)
		var segment := CylinderMesh.new()
		segment.top_radius = 1.0
		segment.bottom_radius = 1.0
		segment.height = 1.0
		segment.radial_segments = 6
		segment.rings = 1
		_instances.transform_format = MultiMesh.TRANSFORM_3D
		_instances.use_colors = true
		_instances.mesh = segment
		_instances.instance_count = SAMPLES - 1
		_instances.visible_instance_count = 0
		trail = MultiMeshInstance3D.new()
		trail.multimesh = _instances
		var tint := _material(Color.WHITE)
		tint.vertex_color_use_as_albedo = true
		tint.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		trail.material_override = tint
		trail.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		trail.layers = layer
		parent.add_child(trail)
		ring = MeshInstance3D.new()
		var torus := TorusMesh.new()
		torus.inner_radius = 0.92
		torus.outer_radius = 1.0
		torus.rings = 32
		torus.ring_segments = 6
		ring.mesh = torus
		var ring_color := Color(color, 0.55)
		var ring_material := _material(ring_color)
		ring_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		ring.material_override = ring_material
		ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		ring.layers = layer
		parent.add_child(ring)
		landing = MultiMeshInstance3D.new()
		landing.name = "GolfFirstLanding"
		landing.multimesh = MultiMesh.new()
		landing.multimesh.transform_format = MultiMesh.TRANSFORM_3D
		landing.multimesh.use_colors = true
		landing.multimesh.mesh = _grass_mesh
		landing.multimesh.instance_count = GRAINS
		_sand_mesh.radius = 0.5
		_sand_mesh.height = 0.83
		_sand_mesh.radial_segments = 5
		_sand_mesh.rings = 2
		var fragments := StandardMaterial3D.new()
		fragments.vertex_color_use_as_albedo = true
		fragments.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		fragments.cull_mode = BaseMaterial3D.CULL_DISABLED
		fragments.roughness = 0.95
		fragments.metallic_specular = 0.10
		landing.material_override = fragments
		landing.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		landing.layers = layer
		parent.add_child(landing)
		reset()

	static func _grass_fragment() -> ArrayMesh:
		var blade := SurfaceTool.new()
		blade.begin(Mesh.PRIMITIVE_TRIANGLES)
		# A taper and a slight bend make the grass read as a cutting from either side.
		for point: Vector3 in [Vector3(-0.35, -0.48, 0.0), Vector3(0.28, -0.43, -0.05),
				Vector3(-0.26, 0.05, 0.07), Vector3(0.22, 0.12, 0.18), Vector3(-0.04, 0.50, 0.36)]:
			blade.add_vertex(point)
		for index: int in [0, 2, 1, 1, 2, 3, 2, 4, 3]:
			blade.add_index(index)
		blade.generate_normals()
		return blade.commit()

	static func _material(color: Color) -> StandardMaterial3D:
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		return material

	static func radius_for_camera(camera: Camera3D, at: Vector3) -> float:
		if not camera.is_inside_tree() or camera.is_position_behind(at):
			return RSGolfBall.RADIUS
		var size := camera.get_viewport().get_visible_rect().size
		var local := camera.get_camera_transform().affine_inverse() * at
		if size.x <= 0.0 or size.y <= 0.0 or -local.z <= camera.near or -local.z >= camera.far:
			return RSGolfBall.RADIUS
		var projection := camera.get_camera_projection()
		var clip := projection * Vector4(local.x, local.y, local.z, 1.0)
		var focal := minf(absf(projection.x.x) * size.x, absf(projection.y.y) * size.y) * 0.5
		if focal <= 0.0 or clip.w <= 0.0:
			return RSGolfBall.RADIUS
		return maxf(RSGolfBall.RADIUS, MIN_DIAMETER * 0.5 * clip.w / focal)

	func reset() -> void:
		_head = -1
		_count = 0
		_clock = 0.0
		_last_sample = -INF
		_flight = false
		_instances.visible_instance_count = 0
		trail.visible = false
		ring.visible = false
		clear_landing()

	func clear_landing() -> void:
		_landing_age = LANDING_SECONDS
		landing.hide()

	func show_landing(at: Vector3, normal: Vector3, sand: bool) -> void:
		_landing_sand = sand
		_landing_color = Color(0.65, 0.51, 0.33) if sand else Color(0.34, 0.46, 0.20)
		landing.multimesh.mesh = _sand_mesh if sand else _grass_mesh
		_landing_basis = Basis(Quaternion(Vector3.UP, normal))
		_landing_at = at + normal * 0.012
		_landing_age = 0.0
		landing.multimesh.custom_aabb = AABB(at - Vector3.ONE, Vector3.ONE * 2.0)
		_update_landing(0.0)
		landing.show()

	func update(at: Vector3, mode: RSGolfBall.Mode, finished: bool, camera: Camera3D, surface: RSGolfSurface, delta: float) -> void:
		_clock += delta
		if landing.visible:
			_update_landing(delta)
		display_radius = radius_for_camera(camera, at)
		ball.position = at
		ball.scale = Vector3.ONE * (display_radius / RSGolfBall.RADIUS)
		var flying := mode == RSGolfBall.Mode.FLIGHT and not finished
		if flying and not _flight:
			_count = 0
			_head = -1
			_last_sample = -INF
		_flight = flying
		if flying:
			if _count == 0 or _clock - _last_sample >= SAMPLE_SECONDS:
				_head = (_head + 1) % SAMPLES
				_count = mini(_count + 1, SAMPLES)
				_last_sample = _clock
			_positions[_head] = at
			_times[_head] = _clock
			_update_trail(at)
		else:
			_instances.visible_instance_count = 0
			trail.visible = false
		var grounded := mode == RSGolfBall.Mode.REST or mode == RSGolfBall.Mode.ROLL
		ring.visible = grounded and not finished and surface.contains_xz(at.x, at.z)
		if ring.visible:
			var normal := surface.geometric_normal_at(at.x, at.z)
			var centre := Vector3(at.x, surface.height_at(at.x, at.z), at.z) + normal * RING_CLEARANCE
			var radius := maxf(RING_RADIUS, display_radius * 2.2)
			ring.transform = Transform3D(Basis(Quaternion(Vector3.UP, normal)).scaled(Vector3.ONE * radius), centre)

	func _update_landing(delta: float) -> void:
		_landing_age += delta
		if _landing_age >= LANDING_SECONDS:
			clear_landing()
			return
		var age := _landing_age / LANDING_SECONDS
		var outer := 0.56 if _landing_sand else 0.35
		for i in GRAINS:
			var angle := TAU * float(i) / GRAINS + 0.16 * float(i % 3 - 1)
			var speed := 0.67 + 0.11 * float(i % 4)
			var radius := 0.035 + outer * age * speed
			var up := 0.025 + (0.17 if _landing_sand else 0.13) * speed * sin(PI * age)
			var offset := _landing_basis * Vector3(cos(angle) * radius, up, sin(angle) * radius)
			var size := (0.024 if _landing_sand else 0.030) * (1.0 - 0.4 * age) * (0.82 + 0.24 * speed)
			var tilt := (0.28 + 0.19 * float(i % 4) + 0.7 * age) * (-1.0 if i % 2 == 0 else 1.0)
			var pose := _landing_basis * Basis(Vector3.UP, angle + 0.5 * age) * Basis(Vector3.BACK, tilt)
			var shape := pose.scaled_local(Vector3(size, size * (0.92 if _landing_sand else 2.55), size))
			landing.multimesh.set_instance_transform(i, Transform3D(shape, _landing_at + offset))
			var shade := _landing_color.darkened(0.16 * float(i % 4) / 3.0)
			landing.multimesh.set_instance_color(i, Color(shade, 0.87 * (1.0 - smoothstep(0.25, 1.0, age))))

	func _update_trail(at: Vector3) -> void:
		var visible := 0
		var distance := 0.0
		var recent := at
		var width := maxf(0.004, display_radius * 0.18)
		for i in maxi(0, _count - 1):
			var index := (_head - i - 1 + SAMPLES) % SAMPLES
			var age := _clock - _times[index]
			if age > TRAIL_SECONDS or distance >= TRAIL_LENGTH:
				break
			var older := _positions[index]
			var length := recent.distance_to(older)
			if length <= 1.0e-6:
				continue
			if length > TRAIL_LENGTH - distance:
				older = recent.lerp(older, (TRAIL_LENGTH - distance) / length)
				length = TRAIL_LENGTH - distance
			var y := (older - recent) / length
			var x := y.cross(Vector3.UP)
			if x.length_squared() < 1.0e-6:
				x = y.cross(Vector3.RIGHT)
			x = x.normalized()
			var z := x.cross(y)
			_instances.set_instance_transform(visible, Transform3D(Basis(x * width, y * length, z * width), (recent + older) * 0.5))
			_instances.set_instance_color(visible, Color(_color, TRAIL_ALPHA * (1.0 - age / TRAIL_SECONDS)))
			visible += 1
			distance += length
			recent = older
		_instances.visible_instance_count = visible
		var pad := TRAIL_LENGTH + width
		_instances.custom_aabb = AABB(at - Vector3.ONE * pad, Vector3.ONE * (pad * 2.0))
		trail.visible = visible > 0

	func release() -> void:
		ball.queue_free()
		trail.queue_free()
		ring.queue_free()
		landing.queue_free()

const REACHES := RSGolfShot.REACHES
const AIM_SETTLE_SECONDS := 0.18 ## continuous fresh samples required after a cancelled stroke
const AIM_STILL_RATE := 0.40 ## rad/s, tolerate small hand tremors
const AIM_STILL_ARC := deg_to_rad(2.0)
const AIM_SAMPLE_GAP := 0.10 ## s, one isolated sample is not a steady hold
enum Guide { AIM, SWING, DONE }

var rules := RSGolfRules.new()
var events: Array[RSGolfRules.Event] = []  ## reused at 120 Hz; entries exist only on contact
var ball: MeshInstance3D
var visual: Visual
var rig: RSGolferRig
var replay := RSGolfReplay.new()
var bot := RSGolfBot.new()
var stance := Vector3.ZERO
var putting_stroke := false
var follow_start := 0.0
var reaction_move := RSGolferRig.Move.WAIT
var reaction_at := -1.0
var camera := RSGolfCamera.new()
var swing := RSGolfSwing.new()
var stick := RSTiltStick.new()
var aim_preview := RSGolfAimPreview.new()
var filtered_axes := Vector2.ZERO
var aim_waiting := false
var aim_quiet := 0.0
var aim_still := 0.0
var _aim_sample_time := -INF
var _steady_pose := Quaternion.IDENTITY
var guide := Guide.AIM
var guide_progress := 0.0
var notice := ""
var notice_until := 0
var heading := Vector3.FORWARD
var target_distance := 0.0
var club := 0
var stroke_mode := RSGolfShot.Mode.FULL
var human_shot := Vector3.ZERO
var motion := PresentedBall.new()
var position: Vector3:
	get:
		# Rules and replay use the hole clock even while the picture is held at impact.
		if trajectory != null and motion.active():
			return trajectory.position_at(trajectory.elapsed)
		return motion.position
var armed := false
var requested := false
var flying: bool:
	get:
		return motion.active()
var reach_index := 2
var bot_ticks := 0
var done: bool:
	get:
		return rules.finished()
var _world: RSGolfWorld
var planning_budget := RSGolfTrajectory.TICK_BUDGET_USEC ## share of one game tick, microseconds
var trajectory: RSGolfTrajectory
var _aim := RSGolfShot.new()
var _command_seq := 0
var _command: RSGolfRules.StrokeKey
var _shot: RSGolfRules.StrokeKey


func reset(pars: PackedInt32Array, slot: int) -> void:
	rules.reset_round(pars, slot)
	cancel_input()
	events.clear()
	reach_index = 2
	motion.freeze()
	trajectory = null
	replay.clear()
	bot_ticks = 0
	_command_seq = 0
	_shot = null
	clear_reaction()
	guide = Guide.AIM
	guide_progress = 0.0


func start_hole(index: int, tee: Vector3, world: RSGolfWorld) -> bool:
	if not rules.start_hole(index):
		return false
	_world = world
	trajectory = null
	if not motion.reset(world, tee):
		return false
	cancel_input()
	events.clear()
	replay.discard()
	bot_ticks = 0
	_shot = null
	clear_reaction()
	aim_preview.invalidate()
	filtered_axes = Vector2.ZERO
	notice = ""
	notice_until = 0
	return true


func start_reaction(move: RSGolferRig.Move, at: float) -> void:
	reaction_move = move
	reaction_at = at


func clear_reaction() -> void:
	reaction_move = RSGolferRig.Move.WAIT
	reaction_at = -1.0


func reaction_progress(at: float) -> float:
	if reaction_at < 0.0:
		return 1.0
	return clampf((at - reaction_at) / RSGolferRig.reaction_seconds(reaction_move), 0.0, 1.0)


func arm(at_tick: int) -> void:
	if rules.ready() and not requested:
		_command_seq += 1
		_command = rules.command_key(_command_seq, at_tick)
		armed = true


func request(at_tick: int) -> void:
	if armed:
		_command.tick = at_tick
		requested = true
		armed = false


func cancel_input() -> void:
	swing.cancel()
	human_shot = Vector3.ZERO
	armed = false
	requested = false
	_command = null


func wait_for_neutral() -> void:
	aim_waiting = true
	filtered_axes = Vector2.ZERO
	aim_still = 0.0
	_aim_sample_time = -INF


func capture_aim(controller: RSController) -> void:
	_steady_pose = controller.motion_orientation()
	stick.capture(_steady_pose)
	filtered_axes = Vector2.ZERO
	aim_waiting = false
	aim_quiet = 0.0
	aim_still = 0.0
	_aim_sample_time = controller.sample_time


func observe_aim(controller: RSController, count: int) -> void:
	# Use the sensor clock, not render frames. A repeated packet cannot establish a new grip.
	for age in range(mini(count, controller.history_size()) - 1, -1, -1):
		var index := controller.history_index(age)
		var stamp := controller.hist_time[index]
		var dt := stamp - _aim_sample_time
		if dt == 0.0:
			continue
		var pose := controller.motion_pose(controller.hist_quat[index])
		if is_finite(_aim_sample_time) and (dt < 0.0 or dt >= RSGolfSwing.MAX_SILENCE):
			wait_for_neutral()
		if dt <= 0.0 or dt > AIM_SAMPLE_GAP or controller.hist_gyro[index].length() > AIM_STILL_RATE \
				or _steady_pose.angle_to(pose) > AIM_STILL_ARC:
			_steady_pose = pose
			aim_still = 0.0
		else:
			aim_still += dt
		_aim_sample_time = stamp
		if aim_waiting and aim_still >= AIM_SETTLE_SECONDS:
			stick.capture(pose)
			aim_waiting = false


func launch(target: Vector3, bot_putt := false) -> bool:
	if not requested:
		return false
	requested = false
	var manual := human_shot.x > 0.0
	var aimed := _aim.aim(_world, position, target, club if manual else reach_index,
		stroke_mode if manual else (RSGolfShot.Mode.PUTT if bot_putt else -1), human_shot.z, manual)
	human_shot = Vector3.ZERO
	if not aimed:
		_command = null
		return false
	_shot = rules.try_stroke(_command)
	_command = null
	if _shot == null:
		return false
	if not motion.strike(_aim.velocity, _aim.spin, _aim.rolling):
		return false
	if trajectory == null:
		trajectory = RSGolfTrajectory.new()
	trajectory.begin(motion)
	bot_ticks = 0
	return true


func advance_tick(next_tick: int) -> void:
	events.clear()
	if not flying or done:
		return
	trajectory.advance(motion, planning_budget)
	if motion.outcome >= 0:
		events.append(RSGolfRules.Event.new(_shot, motion.outcome, next_tick))


func present_landing(effects_enabled: bool) -> void:
	if not motion.landing_point.is_finite() or motion.age_ticks < motion.landing_tick:
		return
	var lie := motion.landing_lie
	if effects_enabled and lie < RSGolfCourse.Lie.WATER:
		visual.show_landing(motion.landing_point, motion.landing_normal, lie == RSGolfCourse.Lie.BUNKER)
	motion.landing_point = Vector3.INF


func after_tick() -> void:
	if done:
		if flying and trajectory != null:
			trajectory.stop_at_elapsed(motion)
		motion.freeze()
		cancel_input()
	elif rules.recovery != RSGolfRules.Recovery.NONE:
		var water := rules.recovery == RSGolfRules.Recovery.WATER_BACKTRACK
		var recovery := motion.recovery_position(water)
		if recovery.is_finite() and rules.complete_drop(_shot):
			place_at(recovery)
			bot_ticks = 0


func place_at(point: Vector3) -> bool:
	trajectory = null
	return motion.reset(_world, point)


func render_position(alpha: float) -> Vector3:
	return trajectory.position_at(trajectory.display_tick(alpha)) if flying and trajectory != null else position
