class_name RSHumanRig
extends Node3D
## Base for the procedurally posed MakeHuman characters (CC0, built by tools/blender/make_*.py):
## loads a rigged .glb under `body`, measures the skeleton, and poses bones with FK and two-bone
## IK in body space. A subclass fills _pose for every bone in DRIVEN each frame (spine and head
## with _fk, legs and arms with _limb) and then calls _apply_pose().
##
## Body space: the character faces -Z. The skeleton faces +Z, so it hangs under `body` turned
## half round (_to_body).

const DRIVEN := ["pelvis", "spine_01", "spine_02", "spine_03", "neck_01", "head",
	"thigh_l", "calf_l", "foot_l", "thigh_r", "calf_r", "foot_r",
	"clavicle_l", "upperarm_l", "lowerarm_l", "hand_l", "clavicle_r", "upperarm_r", "lowerarm_r", "hand_r"]
const SPLIT_LOD_BIAS := 0.4   ## earlier mesh LOD transitions with three or four views
const POLE_BLEND_SINE := 0.1  ## within about 6 degrees of the reach axis the pole cannot resolve a stable elbow/knee

var body := Node3D.new()

var _skel: Skeleton3D
var _to_body := Transform3D(Basis(Vector3.UP, PI), Vector3.ZERO)   ## skeleton space -> body space
var _bone := {}                ## name -> index
var _rest := {}                ## index -> rest pose, global, in body space
var _pose := {}                ## index -> this frame's pose, global, in body space
var _thigh_len := 0.43
var _shin_len := 0.43
var _upper_len := 0.25
var _fore_len := 0.26
var _ankle_h := 0.088          ## ankle joint above the shoe sole
var _ankle_back := 0.068       ## ankle joint behind the middle of the shoe
var _hip_mid := Vector3.ZERO   ## rest midpoint of the hip joints, body space
var _quality_materials: Dictionary[StandardMaterial3D, Vector2i] = {} ## skin / alpha-card flags
var _quality_meshes: Array[MeshInstance3D] = []
var _detail_meshes: Array[MeshInstance3D] = []


func set_layers(mask: int) -> void:
	## Render layers of everything in the rig (replays show a rider in their own view only).
	for v: VisualInstance3D in find_children("*", "VisualInstance3D", true, false):
		v.layers = mask


# ------------------------------------------------------------------------- loading ----

func _load_character(path: String) -> Node3D:
	var rider: Node3D = (load(path) as PackedScene).instantiate()
	rider.transform = _to_body
	body.add_child(rider)
	_skel = rider.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
	# Skeleton space -> body space, through whatever nodes the import put in between.
	var xf := Transform3D()
	var n: Node = _skel
	while n != body:
		xf = (n as Node3D).transform * xf
		n = n.get_parent()
	_to_body = xf
	for b in _skel.get_bone_count():
		_bone[_skel.get_bone_name(b)] = b
		_rest[b] = _to_body * _skel.get_bone_global_rest(b)
		_pose[b] = _rest[b]
	_thigh_len = rest_point("thigh_l").distance_to(rest_point("calf_l"))
	_shin_len = rest_point("calf_l").distance_to(rest_point("foot_l"))
	_upper_len = rest_point("upperarm_l").distance_to(rest_point("lowerarm_l"))
	_fore_len = rest_point("lowerarm_l").distance_to(rest_point("hand_l"))
	_hip_mid = (rest_point("thigh_l") + rest_point("thigh_r")) * 0.5

	for mi: MeshInstance3D in rider.find_children("*", "MeshInstance3D", true, false):
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		var nm := String(mi.name).to_lower()
		_quality_meshes.append(mi)
		if _is_alpha_card(nm):
			_detail_meshes.append(mi)
		if nm.contains("shoes"):
			# Feet: how high the ankle sits above the sole, and how far behind the shoe's middle.
			var box := _to_body * mi.get_aabb()
			var foot := rest_point("foot_l")
			_ankle_h = foot.y - box.position.y
			_ankle_back = absf(foot.z - box.get_center().z)
		for s in mi.mesh.get_surface_count():
			var m := mi.mesh.surface_get_material(s) as StandardMaterial3D
			if m != null:
				_tune_material(m, nm)

	# Relaxed hands: fingers curled a little, thumbs less.
	for bone_name: String in _bone:
		for f in ["index", "middle", "ring", "pinky", "thumb"]:
			if bone_name.begins_with(f):
				var b: int = _bone[bone_name]
				var curl := 0.18 if f == "thumb" else (0.35 if bone_name.contains("_01") else 0.5)
				_skel.set_bone_pose_rotation(b, _skel.get_bone_rest(b).basis.get_rotation_quaternion() * Quaternion(Vector3.RIGHT, curl))
	add_to_group(RSSettings.QUALITY_GROUP)
	apply_quality()
	return rider


func rest_point(bone_name: String) -> Vector3:
	## A bone's head in the rest pose, body space.
	return (_rest[_bone[bone_name]] as Transform3D).origin


func _tune_material(m: StandardMaterial3D, part: String) -> void:
	## The glTF import makes every material alpha-blended; only hair, brows and lashes are.
	RSSettings.load_once()
	var skin := part.contains("body")
	var alpha := _is_alpha_card(part)
	if alpha:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		m.alpha_scissor_threshold = 0.35
		m.alpha_antialiasing_edge = 0.3
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.roughness = 0.55
		if not _is_hair(part):
			# Brows and lashes: thin cards that catch the sky; keep them dark and matte.
			m.albedo_color = Color(0.45, 0.4, 0.38)
			m.roughness = 0.9
			m.metallic_specular = 0.2
	else:
		m.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
	if skin:
		m.roughness = 0.52
		m.subsurf_scatter_strength = 0.35
		m.subsurf_scatter_skin_mode = true
	elif part.contains("low-poly"):
		m.roughness = 0.15
	elif part.contains("shoes"):
		m.roughness = 0.6
	elif not _is_hair(part) and not part.contains("eye"):
		m.roughness = 0.85                       # cloth
	if skin or alpha:
		_quality_materials[m] = Vector2i(int(skin), int(alpha))
		add_to_group(RSSettings.QUALITY_GROUP)
		_apply_material_quality(m, _quality_materials[m])


func apply_quality() -> void:
	## Settings events refresh cached meshes/materials; no per-frame polling or name scans.
	var split := _split_detail()
	for mesh: MeshInstance3D in _quality_meshes:
		mesh.lod_bias = SPLIT_LOD_BIAS if split else 1.0
	for mesh: MeshInstance3D in _detail_meshes:
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if split else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	for material: StandardMaterial3D in _quality_materials:
		_apply_material_quality(material, _quality_materials[material])


func _split_detail() -> bool:
	## Ultra keeps the original character detail even with three or four views.
	return RSSettings.split_tier() and RSSettings.quality < 3


func _apply_material_quality(material: StandardMaterial3D, flags: Vector2i) -> void:
	if flags.x != 0:
		material.subsurf_scatter_enabled = RSSettings.quality >= 2 and not _split_detail()
	if flags.y != 0:
		# Match apply_viewport's MSAA rule in both directions, including native <-> FSR.
		var msaa := RSSettings.upscale == 0 and RSSettings.quality >= 1
		material.alpha_antialiasing_mode = BaseMaterial3D.ALPHA_ANTIALIASING_ALPHA_TO_COVERAGE_AND_TO_ONE if msaa else BaseMaterial3D.ALPHA_ANTIALIASING_OFF


func shadow_casters() -> int:
	## Diagnostic count of actual mesh nodes, including any project-added rig accessories.
	var count := 0
	for mesh: MeshInstance3D in find_children("*", "MeshInstance3D", true, false):
		if mesh.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			count += 1
	return count


static func _is_alpha_card(part: String) -> bool:
	return part.contains("eyebrow") or part.contains("eyelash") or _is_hair(part)


static func _is_hair(part: String) -> bool:
	for h in ["short0", "ponytail", "bob0", "afro", "long0", "braid"]:
		if part.contains(h):
			return true
	return false


# ---------------------------------------------------------------------- posing ----

func _joint(bone_name: String) -> Vector3:
	## Where a bone's head sits this frame, from its (already posed) parent.
	var b: int = _bone[bone_name]
	return (_pose[_skel.get_bone_parent(b)] as Transform3D) * _skel.get_bone_rest(b).origin


func _delta(bone_name: String) -> Basis:
	## This frame's rotation of a bone relative to its rest, body space.
	var b: int = _bone[bone_name]
	return (_pose[b] as Transform3D).basis * (_rest[b] as Transform3D).basis.inverse()


func _fk(bone_name: String, rot: Basis) -> void:
	## Pose a bone at its parent's joint, turned by `rot` (body space) from its rest.
	var b: int = _bone[bone_name]
	_pose[b] = Transform3D(rot * (_rest[b] as Transform3D).basis, _joint(bone_name))


func _limb(upper: String, lower: String, target: Vector3, l1: float, l2: float, pole: Vector3, hinge_rest: Vector3, lower_rest: Vector3 = Vector3.ZERO) -> void:
	## Two-bone IK from the upper bone's joint to `target`, the middle joint bending toward
	## `pole`. Each bone is swung from its rest so the joint's hinge axis stays the hinge axis
	## (hinge_rest = ZERO: take it from the rest pose's own bend). A rigidly held contact point
	## can replace the wrist as the end of the chain using its rest offset from the elbow and length l2.
	var a: int = _bone[upper]
	var b: int = _bone[lower]
	var root := _joint(upper)
	var offset := target - root
	var reach := offset.length()
	var axis := offset / reach if reach > 0.0 else Vector3.DOWN
	var y0a := (_rest[a] as Transform3D).basis.y.normalized()
	var y0b := (_rest[b] as Transform3D).basis.y.normalized() if lower_rest == Vector3.ZERO else lower_rest.normalized()
	var pole_dir := pole.normalized()
	var plane := _frame(axis, pole_dir)  # X points toward the pole. Z stays defined even at full extension.
	var pole_sine := pole_dir.cross(axis).length()
	if pole_sine < POLE_BLEND_SINE:
		# Near parallel, tiny target movements can reverse the projected pole. Recover the rest
		# bend under the posed parent, independently of frame order (including replay seeks).
		var parent := _skel.get_bone_parent(a)
		var parent_rot := (_pose[parent] as Transform3D).basis * (_rest[parent] as Transform3D).basis.inverse()
		var rest_bend := _frame(axis, parent_rot * y0a).x
		var turn := rest_bend.signed_angle_to(plane.x, axis) * smoothstep(0.0, POLE_BLEND_SINE, pole_sine)
		plane = _frame(axis, rest_bend.rotated(axis, turn))
	var distance := clampf(reach, absf(l1 - l2), l1 + l2)
	# Project the upper segment onto the target axis. Equal lengths can fold exactly onto the root.
	var along := 0.0 if distance == 0.0 else ((l1 - l2) * (l1 + l2) + distance * distance) / (2.0 * distance)
	var bend := plane.x * sqrt(maxf(l1 * l1 - along * along, 0.0))
	var upper_dir := axis * along + bend
	var lower_dir := axis * (distance - along) - bend
	var h0 := hinge_rest if hinge_rest != Vector3.ZERO else y0a.cross(y0b)
	var r1 := _frame(upper_dir, plane.z) * _frame(y0a, h0).transposed()
	_pose[a] = Transform3D(r1 * (_rest[a] as Transform3D).basis, root)
	var r2 := _frame(lower_dir, plane.z) * _frame(y0b, h0).transposed()
	_pose[b] = Transform3D(r2 * (_rest[b] as Transform3D).basis, _joint(lower))


static func _frame(y: Vector3, side: Vector3) -> Basis:
	## Orthonormal frame with Y along `y` and X as close to `side` as it can be.
	y = y.normalized()
	var z := side.cross(y)
	if z.length_squared() < 1e-8:
		# Pick a perpendicular on the sagittal plane so both sides bend symmetrically.
		var fallback := Vector3.FORWARD if absf(y.z) < 0.9 else Vector3.UP
		z = fallback.cross(y)
	z = z.normalized()
	return Basis(y.cross(z), y, z)


func _apply_pose() -> void:
	for bone_name: String in DRIVEN:
		var b: int = _bone[bone_name]
		var parent := _skel.get_bone_parent(b)
		if parent < 0:
			continue
		var local: Transform3D = (_pose[parent] as Transform3D).affine_inverse() * (_pose[b] as Transform3D)
		_skel.set_bone_pose_position(b, local.origin)
		_skel.set_bone_pose_rotation(b, local.basis.get_rotation_quaternion())


# ---------------------------------------------------------------------- helpers ----

func _mat(color: Color, roughness: float, metallic: float = 0.0, tex: Texture2D = null) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.albedo_texture = tex
	m.roughness = roughness
	m.metallic = metallic
	return m


func _mi(mesh: Mesh, mat: Material, parent: Node3D, xf: Transform3D = Transform3D()) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.transform = xf
	parent.add_child(mi)
	return mi
