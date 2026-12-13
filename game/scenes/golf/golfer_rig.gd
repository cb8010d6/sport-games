class_name RSGolferRig
extends RSHumanRig
## The golfer faces the ball in body space. The shot travels across the player's stance.
## The shared 58-09 pose data contains tennis gestures. Golf reactions retain the golf
## rig's two-handed club targets and use procedural motion on its existing MPFB skeleton.

enum Move { ADDRESS, BACKSWING, DELIVERY, FOLLOW_THROUGH, PUTT, WAIT, CELEBRATE, DISAPPOINTED }

const FACE_CENTRE := Vector3(0.032, -0.85, 0.0) ## club-local centre of the striking face
const IDLE_SECONDS := 2.6
const CHEER_SECONDS := 0.96
const MISS_SECONDS := 0.86

const AVATARS := [
	"res://assets/characters/golfer0.glb",
	"res://assets/characters/golfer1.glb",
	"res://assets/characters/golfer2.glb",
	"res://assets/characters/golfer3.glb",
]

const PALM_FRACTION := 0.85  ## toward the middle knuckle from the wrist
const UPPER_GRIP := -0.035   ## signed metres along the shaft from the swing's grip point
const LOWER_GRIP := 0.07

var avatar := 0
var tint := Color.WHITE
var _club_fit := Basis.IDENTITY
var _cap := Node3D.new()
var _club := Node3D.new()
var _grip := Vector3.ZERO
var _shaft := Vector3.DOWN
var _body_pose := Vector3.ZERO ## bend (rad), turn (rad), signed stance side
var _hips := Vector3.ZERO
var _elbow_to_palm: Array[Vector3] = []  ## forearm and relaxed hand act as one segment to the club
var _last_move := -1
var _last_progress := -1.0
var _last_left := false


func _ready() -> void:
	add_child(body)
	var model := _load_character(AVATARS[posmod(avatar, AVATARS.size())])
	for side: String in ["_l", "_r"]:
		var palm := rest_point("hand" + side).lerp(rest_point("middle_01" + side), PALM_FRACTION)
		_elbow_to_palm.append(palm - rest_point("lowerarm" + side))
	for mesh: MeshInstance3D in model.find_children("*", "MeshInstance3D", true, false):
		for surface in mesh.mesh.get_surface_count():
			var cloth := mesh.mesh.surface_get_material(surface) as StandardMaterial3D
			if cloth == null:
				continue
			var material_name := cloth.resource_name.to_lower()
			if material_name.contains("jacket") or material_name.contains("pants"):
				var material := cloth.duplicate() as StandardMaterial3D
				material.albedo_color = tint if material_name.contains("jacket") else tint.lerp(Color("#333d48"), 0.62)
				mesh.set_surface_override_material(surface, material)
	_build_accessories()
	pose(Move.ADDRESS, 0.0, false)


func pose(move: Move, progress: float, left_handed: bool) -> void:
	var side := -1.0 if left_handed else 1.0
	var t := clampf(progress, 0.0, 1.0)
	if move == _last_move and t == _last_progress and left_handed == _last_left:
		return
	_last_move = move
	_last_progress = t
	_last_left = left_handed
	var shoulder := rest_point("upperarm_l").y
	var grip := Vector3(0.09, shoulder - 0.45, -0.40)
	var shaft := Vector3(0.05, -1.0, -0.30)
	var bend := 0.22
	var turn := 0.0
	if move >= Move.WAIT:
		grip = Vector3(0.12, shoulder - 0.47, -0.39)
		shaft = Vector3(0.08, -1.0, -0.28)
		bend = 0.07
	match move:
		Move.ADDRESS:
			var breath := sin(TAU * t)
			grip.y += 0.012 * breath
			bend += 0.018 * breath
		Move.BACKSWING:
			grip += Vector3(-0.41, 0.57, 0.06) * t
			shaft = shaft.lerp(Vector3(-0.82, 0.63, 0.38), t)
			turn = -0.69 * t
		Move.DELIVERY:
			grip += Vector3(-0.41, 0.57, 0.06) * (1.0 - t)
			shaft = Vector3(-0.82, 0.63, 0.38).lerp(shaft, t)
			turn = -0.69 * (1.0 - t)
		Move.FOLLOW_THROUGH:
			grip += Vector3(0.34, 0.56, 0.13) * t
			shaft = shaft.lerp(Vector3(0.82, 0.62, 0.36), t)
			turn = 0.77 * t
		Move.PUTT:
			grip += Vector3(0.28 * (t - 0.5), -0.035, -0.04)
			shaft.x += 0.58 * (t - 0.5)
			bend = 0.35
		Move.WAIT:
			var sway := sin(TAU * t)
			var breath := sin(TAU * t + PI * 0.25)
			grip += Vector3(0.036 * sway, 0.024 * breath, -0.015 * sway)
			bend += 0.034 * breath
			turn = 0.10 * sway
		Move.CELEBRATE:
			var lift := smoothstep(0.0, 0.32, t) * (1.0 - smoothstep(0.57, 1.0, t))
			grip += Vector3(0.06, 0.40, -0.10) * lift
			shaft = shaft.lerp(Vector3(0.20, -0.27, -0.95), lift)
			bend -= 0.13 * lift
			turn = 0.28 * lift
		Move.DISAPPOINTED:
			var slump := smoothstep(0.0, 0.25, t) * (1.0 - smoothstep(0.52, 1.0, t))
			grip += Vector3(-0.06, -0.085, -0.055) * slump
			shaft = shaft.lerp(Vector3(0.12, -0.76, -0.64), slump)
			bend += 0.31 * slump
			turn = -0.13 * slump
	# At address the target is on a right-handed golfer's left. Local +X is takeaway.
	if move <= Move.PUTT:
		grip.x = -grip.x
		shaft.x = -shaft.x
		turn = -turn
	grip.x *= side
	shaft.x *= side
	_grip = grip
	_shaft = shaft.normalized()
	_body_pose = Vector3(bend, turn * side, side)
	_hips = Vector3(0.07 * turn * side, -0.075 * (1.0 + bend), 0.06 * bend)
	_layout()
	_club.basis = _frame(-_shaft, Vector3.RIGHT) * _club_fit


func fit_at_address(ball: Vector3, putting: bool, left_handed: bool) -> void:
	track_stroke(0.0, false, putting, left_handed)
	var authored := _frame(-_shaft, Vector3.RIGHT)
	var to_ball := authored.inverse() * (body.to_local(ball) - _club.position)
	var length_scale := sqrt(maxf(0.0, to_ball.length_squared() - FACE_CENTRE.x * FACE_CENTRE.x)) / absf(FACE_CENTRE.y)
	var scale_to_lie := Vector3(1.0, length_scale, 1.0)
	var rotation := Quaternion((FACE_CENTRE * scale_to_lie).normalized(), to_ball.normalized())
	_club_fit = Basis(rotation).scaled_local(scale_to_lie)
	_club.basis = authored * _club_fit


func face_position() -> Vector3:
	return _club.to_global(FACE_CENTRE)


func capture() -> Array[Vector3]:
	return [_grip, _shaft, _body_pose, _hips]


func track_stroke(arc: float, delivering: bool, putting: bool, left_handed: bool) -> void:
	if putting:
		pose(Move.PUTT, (arc + 1.0) * 0.5, left_handed)
	elif arc > 0.0:
		pose(Move.FOLLOW_THROUGH, arc, left_handed)
	elif delivering:
		pose(Move.DELIVERY, 1.0 + arc, left_handed)
	else:
		pose(Move.BACKSWING, -arc, left_handed)


static func reaction_seconds(move: Move) -> float:
	return CHEER_SECONDS if move == Move.CELEBRATE else MISS_SECONDS


func show_pose(frame: Array) -> void:
	_last_move = -1
	_grip = frame[0]
	_shaft = frame[1]
	_body_pose = frame[2]
	_hips = frame[3]
	_layout()
	_club.basis = _frame(-_shaft, Vector3.RIGHT) * _club_fit


func _layout() -> void:
	var pelvis: int = _bone["pelvis"]
	var pelvis_rest: Transform3D = _rest[pelvis]
	# With -Z forward, turning toward a +X grip needs negative yaw.
	var yaw := -_body_pose.y
	_pose[pelvis] = Transform3D(Basis(Vector3.UP, yaw * 0.35) * pelvis_rest.basis,
		pelvis_rest.origin + _hips)
	for name in ["spine_01", "spine_02", "spine_03", "neck_01", "head", "clavicle_l", "clavicle_r"]:
		_fk(name, Basis(Vector3.UP, yaw) * Basis(Vector3.RIGHT, -_body_pose.x))
	var left_offset := _shaft * (LOWER_GRIP if _body_pose.z < 0.0 else UPPER_GRIP)
	var right_offset := _shaft * (LOWER_GRIP if _body_pose.z > 0.0 else UPPER_GRIP)
	var handle := _reachable_grip(_joint("upperarm_l") - left_offset, _joint("upperarm_r") - right_offset)
	for i in 2:
		var name := "l" if i == 0 else "r"
		var sign_x := -1.0 if name == "l" else 1.0
		var ankle := rest_point("foot_" + name)
		ankle.x *= 1.22
		_limb("thigh_" + name, "calf_" + name, ankle, _thigh_len, _shin_len, Vector3.FORWARD, Vector3.LEFT)
		_fk("foot_" + name, Basis(Vector3.UP, sign_x * 0.13))
		var grip := handle + (left_offset if i == 0 else right_offset)
		var forearm := _elbow_to_palm[i]
		_limb("upperarm_" + name, "lowerarm_" + name, grip, _upper_len, forearm.length(),
			Basis(Vector3.UP, yaw) * Vector3(sign_x, -0.72, 0.18), Vector3.ZERO, forearm)
		_fk("hand_" + name, _delta("lowerarm_" + name))
	_apply_pose()
	_club.transform = Transform3D(_frame(-_shaft, Vector3.RIGHT), handle)
	var head: Transform3D = _pose[_bone["head"]]
	_cap.transform = Transform3D(_delta("head"), head.origin) * Transform3D(Basis.IDENTITY, Vector3(0.0, 0.12, -0.015))


func _reachable_grip(left: Vector3, right: Vector3) -> Vector3:
	# Each hand's offset along the shaft shifts its shoulder's reach sphere. From their midpoint,
	# limit travel toward the authored grip to the nearer exit of the two spheres.
	var radius := _upper_len + minf(_elbow_to_palm[0].length(), _elbow_to_palm[1].length())
	var middle := (left + right) * 0.5
	var half_span := right - middle
	var offset := _grip - middle
	var projection := absf(half_span.dot(offset.normalized()))
	var limit := sqrt(maxf(radius * radius - half_span.length_squared() + projection * projection, 0.0)) - projection
	return middle + offset.limit_length(maxf(limit, 0.0))


func _build_accessories() -> void:
	var cloth := StandardMaterial3D.new()
	cloth.albedo_color = tint
	cloth.roughness = 0.91
	var shell := SphereMesh.new()
	shell.radius = 0.10
	shell.height = 0.11
	body.add_child(_cap)
	_mesh(_cap, shell, cloth, Vector3.ZERO)
	var bill := BoxMesh.new()
	bill.size = Vector3(0.142, 0.009, 0.078)
	_mesh(_cap, bill, cloth, Vector3(0.0, -0.026, -0.10))
	body.add_child(_club)
	var metal := RSPbr.standard("metal_plate")
	var grip := CylinderMesh.new()
	grip.top_radius = 0.014
	grip.bottom_radius = 0.011
	grip.height = 0.22  # Extends above the shaft end so the upper hand has a handle to hold.
	grip.radial_segments = 10
	_mesh(_club, grip, _mat(Color("#303237"), 0.88), Vector3(0.0, -0.035, 0.0))
	var shaft := CylinderMesh.new()
	shaft.top_radius = 0.0055
	shaft.bottom_radius = 0.004
	shaft.height = 0.85
	shaft.radial_segments = 10
	_mesh(_club, shaft, metal, Vector3(0.0, -0.43, 0.0))
	var club_head := BoxMesh.new()
	club_head.size = Vector3(0.085, 0.027, 0.048)
	_mesh(_club, club_head, metal, FACE_CENTRE)


static func _mesh(parent: Node3D, geometry: Mesh, material: Material, at: Vector3) -> void:
	var visual := MeshInstance3D.new()
	visual.mesh = geometry
	visual.material_override = material
	visual.position = at
	parent.add_child(visual)
