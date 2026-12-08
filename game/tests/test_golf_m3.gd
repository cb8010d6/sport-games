extends Node
## Headless checks of the M3 rig, deterministic CPU aim and replay ranking.

var _checks := 0
var _failures := 0


func _ready() -> void:
	_replay()
	_cpu()
	await _rig()
	print("RS_GOLF_M3_COMPONENTS: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(int(_failures != 0))


func _replay() -> void:
	var choice := RSGolfReplayChoice.new()
	var kind := RSGolfReplayChoice.Kind
	_check(choice.kind(true, 1, true, false) == kind.ACE, "ace has first priority")
	_check(choice.kind(true, 3, false, true) == kind.LONG_PUTT, "holed putt can replace a drive")
	_check(choice.kind(false, 1, true, false) == kind.DRIVE, "tee shot is a drive")
	_check(choice.kind(false, 2, false, false) == kind.FIRST_VALID, "first valid stroke is the fallback")
	_check(choice.replaces(kind.DRIVE, 230.0, kind.ACE, 40.0), "ace outranks longer drive")
	_check(choice.replaces(kind.DRIVE, 230.0, kind.LONG_PUTT, 4.0), "putt outranks longer drive")
	_check(choice.replaces(kind.LONG_PUTT, 3.0, kind.LONG_PUTT, 4.0), "longest putt wins")
	_check(choice.replaces(kind.DRIVE, 180.0, kind.DRIVE, 200.0), "longest legal drive wins")
	_check(not choice.replaces(kind.DRIVE, 200.0, kind.DRIVE, 200.0), "same distance keeps earliest drive")
	_check(not choice.replaces(kind.FIRST_VALID, 10.0, kind.FIRST_VALID, 20.0), "fallback keeps earliest valid stroke")


func _cpu() -> void:
	var bot := RSGolfBot.new()
	var seed_value := 421
	var target := Vector3(0.0, 0.0, -100.0)
	var errors := [2.4, 1.0, 0.35]
	for i in errors.size():
		var error: float = errors[i]
		_check(is_equal_approx(RSGolfBot.think_seconds(error), 2.0 - float(i) * 0.5), "difficulty changes fixed thinking steps")
		bot.reset(seed_value)
		var valid := true
		for j in 80:
			var proposal := bot.adjust_target(Vector3.ZERO, target, Vector3.ZERO, Vector3.UP, false, error, 0.90)
			var yaw := rad_to_deg(proposal.angle_to(target))
			var power := proposal.length() / target.length()
			valid = valid and yaw <= RSGolfBot.DIRECTION_ERROR * error + 0.001
			valid = valid and absf(power - 1.0) <= RSGolfBot.POWER_ERROR * error + 0.001
		_check(valid, "CPU difficulty %f obeys its angular and power bounds" % error)
	var wind := Vector3.RIGHT * 7.0
	bot.reset(seed_value)
	var demo := bot.adjust_target(Vector3.ZERO, target, wind, Vector3.UP, false, 1.0, -1.0)
	bot.reset(seed_value)
	var normal := bot.adjust_target(Vector3.ZERO, target, wind, Vector3.UP, false, 1.0, 0.90)
	_check(demo == normal, "fixed seed and demo select the normal policy")
	var compensated := bot.adjust_target(Vector3.ZERO, target, wind, Vector3.UP, false, 0.0, 1.0)
	_check(compensated.x < 0.0, "CPU aims upwind")
	var slope := Vector3(0.1, 1.0, 0.0).normalized()
	var putt := bot.adjust_target(Vector3.ZERO, target * 0.1, Vector3.ZERO, slope, true, 0.0, 1.0)
	_check(putt.x < 0.0, "CPU aims uphill against putt side slope")


func _rig() -> void:
	var red := Color(0.8, 0.2, 0.3)
	var blue := Color(0.2, 0.3, 0.8)
	var rigs: Array[RSGolferRig] = []
	for index in 5:
		var rig := RSGolferRig.new()
		rig.avatar = index % 4
		rig.tint = red if index < 4 else blue
		add_child(rig)
		rigs.append(rig)
		for bone_name: String in ["thigh_l", "thigh_r", "calf_l", "calf_r"]:
			_check(rig._delta(bone_name).x.dot(Vector3.RIGHT) > 0.8, "%s faces outward at address" % bone_name)
		var finite := true
		var grip_error := 0.0
		for move in RSGolferRig.Move.values():
			for progress in [0.0, 0.5, 1.0]:
				for left_handed: bool in [false, true]:
					rig.pose(move, progress, left_handed)
					for bone_name in RSHumanRig.DRIVEN:
						finite = finite and (rig._pose[rig._bone[bone_name]] as Transform3D).is_finite()
					grip_error = maxf(grip_error, _grip_error(rig, left_handed))
		_check(finite, "avatar %d stays finite through every pose" % index)
		_check(grip_error < 0.0001, "avatar %d keeps both palms on the handle through mirrored swings" % index)
		rig.pose(RSGolferRig.Move.BACKSWING, 0.8, false)
		var right := rig.capture()
		rig.pose(RSGolferRig.Move.BACKSWING, 0.8, true)
		_check(is_equal_approx(rig.capture()[0].x, -right[0].x), "avatar %d mirrors the swing" % index)
		rig.show_pose(right)
		_check(rig.capture() == right, "avatar %d can restore its replay frame" % index)
		_check(_jacket(rig) != null, "avatar %d has its own jacket material" % index)
		_arm_reach(rig)
	var frame := RSHumanRig._frame(Vector3.FORWARD, Vector3.FORWARD)
	_check(is_equal_approx(frame.determinant(), 1.0) and frame.y == Vector3.FORWARD, "collinear frame retains its axis")
	var first := _jacket(rigs[0])
	var last := _jacket(rigs[4])
	_check(first != null and last != null and first != last and first.albedo_color == red and last.albedo_color == blue,
		"recolouring a matching avatar in another view leaves the original colour intact")
	for rig in rigs:
		rig.queue_free()
	await get_tree().process_frame


static func _grip_error(rig: RSGolferRig, left_handed: bool) -> float:
	var error := 0.0
	for side: String in ["_l", "_r"]:
		var wrist := (rig._to_body * rig._skel.get_bone_global_pose(rig._bone["hand" + side])).origin
		var knuckle := (rig._to_body * rig._skel.get_bone_global_pose(rig._bone["middle_01" + side])).origin
		var palm := wrist.lerp(knuckle, RSGolferRig.PALM_FRACTION)
		var along := RSGolferRig.LOWER_GRIP if (side == "_l") == left_handed else RSGolferRig.UPPER_GRIP
		var contact := rig._club.transform * (Vector3.DOWN * along)
		error = maxf(error, palm.distance_to(contact))
	return error


func _arm_reach(rig: RSHumanRig) -> void:
	for side: int in [-1, 1]:
		var suffix := "_l" if side < 0 else "_r"
		var upper := "upperarm" + suffix
		var lower := "lowerarm" + suffix
		var hand := "hand" + suffix
		var shoulder := rig._joint(upper)
		var axis := Vector3.RIGHT * side
		var min_reach := absf(rig._upper_len - rig._fore_len)
		var max_reach := rig._upper_len + rig._fore_len
		for reach: float in [0.0, 0.25, max_reach, max_reach + 0.2]:
			rig._limb(upper, lower, shoulder + axis * reach, rig._upper_len, rig._fore_len, axis, Vector3.ZERO)
			rig._fk(hand, rig._delta(lower))
			rig._apply_pose()
			var elbow := (rig._to_body * rig._skel.get_bone_global_pose(rig._bone[lower])).origin
			var wrist := (rig._to_body * rig._skel.get_bone_global_pose(rig._bone[hand])).origin
			var expected := shoulder + (Vector3.DOWN if reach == 0.0 else axis) * clampf(reach, min_reach, max_reach)
			_check(wrist.distance_to(expected) < 0.0001, "%s reaches its clamped target at %f" % [hand, reach])
			_check(absf(elbow.distance_to(shoulder) - rig._upper_len) < 0.0001
				and absf(wrist.distance_to(elbow) - rig._fore_len) < 0.0001, "%s keeps both bone lengths" % hand)
		var previous := Vector3.ZERO
		var largest_step := 0.0
		for step in range(-10, 11):
			var target := shoulder + axis * 0.25 + Vector3.BACK * step * 0.0001
			rig._limb(upper, lower, target, rig._upper_len, rig._fore_len, axis, Vector3.ZERO)
			var elbow := rig._joint(lower)
			if step > -10:
				largest_step = maxf(largest_step, elbow.distance_to(previous))
			previous = elbow
		_check(largest_step < 0.005, "%s elbow stays continuous while crossing the pole" % hand)


static func _jacket(rig: RSGolferRig) -> StandardMaterial3D:
	for mesh: MeshInstance3D in rig.find_children("*", "MeshInstance3D", true, false):
		for index in mesh.mesh.get_surface_count():
			var material := mesh.mesh.surface_get_material(index) as StandardMaterial3D
			if material != null and material.resource_name.to_lower().contains("jacket"):
				return mesh.get_surface_override_material(index) as StandardMaterial3D
	return null


func _check(passed: bool, message: String) -> void:
	_checks += 1
	if not passed:
		_failures += 1
		push_error("Golf M3 component check failed: " + message)
