extends Node
## Rules plus real shell checks. Run through tools/test_golf.py with disposable user data.
const RuleCases := preload("res://tests/golf_rule_cases.gd")
const PhysicsFixture := preload("res://tests/golf_physics_fixture.gd")

var _game: RSGolfGame
var _checks := 0
var _failures := 0


class MirroredGolfController extends RSController:
	func left_handed() -> bool:
		return true


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	if OS.get_environment("RS_TEST_MODE") != "1":
		get_tree().quit(1)
		return
	_run.call_deferred()


func _check(ok: bool, message: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		push_error("FAIL: " + message)


func _run() -> void:
	var invalid := OS.get_environment("RS_GOLF_INVALID_DELTA")
	if not invalid.is_empty():
		var probe := RSGolfGame.new()
		probe._play_process(-1.0 if invalid == "negative" else NAN)
		_check(probe.hole_tick == 0 and probe._accumulator == 0.0, "invalid delta cannot create a tick")
		probe.free()
		print("RS_GOLF_INVALID_DELTA: %d checks, %d failures" % [_checks, _failures])
		get_tree().quit(1)
		return
	var m2_only := OS.get_environment("RS_GOLF_M2_ONLY") == "1"
	var m3_only := OS.get_environment("RS_GOLF_M3_ONLY") == "1"
	if not m2_only and not m3_only:
		RuleCases.run(_check)
		_projection_checks()
	var connections := ControllerHub.button_pressed.get_connections().size()
	var disconnect_connections := ControllerHub.controller_disconnected.get_connections().size()
	var roster_connections := ControllerHub.roster_changed.get_connections().size()
	var sample_connections := ControllerHub.samples_received.get_connections().size()
	_game = (load("res://scenes/golf/golf_game.tscn") as PackedScene).instantiate() as RSGolfGame
	_game.process_mode = Node.PROCESS_MODE_PAUSABLE
	add_child(_game)
	Engine.max_fps = 0  # Fixed simulation delta without a monitor-dependent wall-time cap.
	_check(_game.course.hole_count() == 3 and _game._maps().size() == 2, "two maps with three holes")
	_check(_game.players.size() == _game.demo and _game.demo in [1, 2, 4], "requested demo slots")
	_launch_configuration_checks()
	if m2_only:
		_feedback_math()
		await _m2_checks()
		await _finish(connections, disconnect_connections, roster_connections, sample_connections)
		return
	_landing_checks()
	if m3_only:
		await _wait_phase(RSPartyGame.Phase.PLAY, ceili(_game._countdown_time() * 60.0) + 180)
		_run_demo_steps()
	else:
		await _display_checks()
		await _wait_phase(RSPartyGame.Phase.RESULTS, 30000)
	_check(_game.phase == RSPartyGame.Phase.RESULTS and _game.hole_index == 2, "natural demo finishes all holes")
	for p: RSPartyGame.Player in _game.players.values():
		var state := p.data as RSGolfState
		var played := state.done
		for row: Dictionary in state.rules.summary()["holes"]:
			played = played and row["strokes"] > 0
		_check(played, "every player completes three holes")
		var points := 0
		for row: Dictionary in state.rules.summary()["holes"]:
			points += int(row["points"])
		_check(p.score == state.rules.score() and p.score == points and p.score >= 0, "physical holes, including legal zero-point caps, reach common results")
		_check(not _game.can_record(p), "placeholder demo never records")
	var human := RSPartyGame.Player.new()
	human.c = RSController.new()
	human.c.kind = "phone"
	_check(not _game.can_record(human), "placeholder human also never records")
	var committed_time := _game.phase_time
	_game.finish_round()
	_check(_game.phase_time == committed_time and _game._result_committed, "result commit is idempotent")
	for slot in range(1, 5):
		_check(RSRecords.best("golf", _game.map_index, slot) == -1, "no personal best submitted")
	_m3_results_checks()
	if not m3_only:
		await _lifecycle()
	await _finish(connections, disconnect_connections, roster_connections, sample_connections)


func _launch_configuration_checks() -> void:
	var module := RSCatalog.module("golf", true)
	var original_ready := module.ready
	var original_demo := _game.demo
	var original_records := _game._records_enabled
	var human := RSPartyGame.Player.new()
	human.c = RSController.new()
	human.c.kind = "phone"
	_game.demo = 0
	_check(RSTutorial.new("golf").steps == [RSTutorial.AIM, RSTutorial.THROW], "golf loads both approved tutorial steps")
	module.ready = false
	_check(RSSolo.goals("golf").is_empty() and not _game.can_record(human), "hidden golf cannot start a challenge or record")
	module.ready = true
	_check(RSSolo.goals("golf") == [3, 6, 9] and RSSolo.earned("golf", 6) == 2, "ready golf uses the approved Stableford thresholds")
	_check(_game.can_record(human), "a ready standard match accepts human records")
	human.fake = true
	_check(not _game.can_record(human), "computer results never qualify")
	human.fake = false
	human.c.kind = "replay"
	_check(not _game.can_record(human), "replayed controllers never qualify")
	human.c.kind = "phone"
	_game.demo = original_demo
	_check(not _game.can_record(human), "demo results never qualify")
	_game.demo = 0
	_game._records_enabled = false
	_check(not _game.can_record(human), "custom test runs never qualify")
	_game._records_enabled = original_records
	_game.demo = original_demo
	module.ready = original_ready


func _run_demo_steps() -> void:
	# Drive the real 120 Hz scheduler through the full demo with fewer presentation updates.
	# Pure demo still uses 1x, and the same tee, timers, bot policy, contacts and result hook.
	const BATCH := 0.25
	const BUDGET := 500.0
	for batch in ceili(BUDGET / BATCH):
		if _game.phase != RSPartyGame.Phase.PLAY:
			return
		_game._play_process(BATCH)


func _landing_checks() -> void:
	var player := _game.ordered()[0] as RSPartyGame.Player
	var course := _game.course
	var camera_layer := 1 << player.c.player
	var others := _game.ordered().slice(1)
	var probe := Node3D.new()
	add_child(probe)
	var state := RSGolfState.new()
	state.visual = RSGolfState.Visual.new(probe, Color.WHITE, camera_layer)
	var site := Vector2(4.0, -72.0) if course.map_index == 0 else Vector2(0.0, -62.0)
	var hole: Dictionary = RSGolfCourse.HOLES[course.map_index][0]
	var bunker: Array = hole["bunkers"][0]
	var points := [site, Vector2(bunker[0], bunker[1])]
	for point: Vector2 in points:
		var grass := point == site
		var ground := Vector3(point.x, course.surface.height_at(point.x, point.y), point.y)
		var landed := 0
		_check(state.motion.reset(_game.physics_world, ground) and state.motion.strike(Vector3.UP * 8.0), "vertical chip starts from a supported lie")
		for tick in 240:
			state.motion.step()
			if not state.motion.landing_point.is_finite():
				continue
			landed += 1
			var impact := state.motion.landing_point
			var expected := RSGolfCourse.Lie.FAIRWAY if grass else RSGolfCourse.Lie.BUNKER
			_check(state.motion.landing_lie == expected and absf(course.surface.height_at(impact.x, impact.z) - impact.y) < 0.003,
				"first impact comes from the swept grass or sand surface")
			_check(state.motion.mode == RSGolfBall.Mode.FLIGHT, "first impact is captured before flight ends")
			var contact_tick := state.motion.age_ticks
			state.motion.age_ticks = contact_tick - 1
			state.present_landing(true)
			_check(not state.visual.landing.visible and state.motion.landing_point == impact,
				"precomputed contact stays pending until the displayed ball reaches it")
			state.motion.age_ticks = contact_tick
			state.present_landing(true)
			var effect := state.visual.landing
			var tint := state.visual._landing_color
			_check(effect.visible and (tint.g > tint.r if grass else tint.r > tint.g), "grass and sand render different particles")
			_check(effect.layers == camera_layer and (player.cam.cull_mask & camera_layer) != 0, "landing appears in the owner's viewport")
			for other: RSPartyGame.Player in others:
				_check((other.cam.cull_mask & effect.layers) == 0, "landing is absent from other players' viewports")
		_check(landed == 1, "subsequent bounces cannot emit more particles")
		state.visual.reset()
		_check(not state.visual.landing.visible, "the new-hole reset clears landing particles")
	probe.free()


func _m3_results_checks() -> void:
	var records: Array = []
	var active_replays := 0
	for p: RSPartyGame.Player in _game.ordered():
		var state := p.data as RSGolfState
		records.append([p.score, state.rules.summary(), state.position])
		state.visual.show_landing(state.position, Vector3.UP, false)
		if state.replay.kind != RSGolfReplayChoice.Kind.NONE:
			active_replays += 1
	_check(active_replays > 0, "natural match saves a best legal stroke")
	var audio_before := _game.find_children("*", "AudioStreamPlayer", true, false).size()
	_game.phase_time = _game._replay_at
	_game._results_process(0.0)
	_game.phase_time += 0.2
	_game._results_process(0.2)
	var after: Array = []
	for p: RSPartyGame.Player in _game.ordered():
		var state := p.data as RSGolfState
		after.append([p.score, state.rules.summary(), state.position])
		_check(not state.visual.landing.visible, "the real replay path clears previous impact particles")
	_check(after == records, "replay never changes the balls, rules or scores")
	_check(audio_before == _game.find_children("*", "AudioStreamPlayer", true, false).size(), "replay never spawns a second sound")
	var order := _game.ordered()
	if order.size() >= 3:
		for i in order.size():
			(order[i] as RSPartyGame.Player).score = 6 if i < 2 else 4 - i
	_game.phase_time = _game._podium_at
	_game._results_process(0.0)
	if order.size() >= 3:
		_check(_game._podium.rank(0) == 1 and _game._podium.rank(1) == 1 and _game._podium.rank(2) == 3,
			"the scene podium preserves the shared 1/1/3 ranks")
		for i in order.size():
			(order[i] as RSPartyGame.Player).score = records[i][0]
	_podium_clearance_checks(order.size())


func _podium_clearance_checks(players: int) -> void:
	var podium := _game._podium
	var pad := podium.get_node_or_null(RSGolfCourse.PODIUM_BASE_NAME) as MeshInstance3D
	_check(pad != null, "the golf podium adds a grounded deck")
	if pad == null:
		return
	var box := pad.global_transform * pad.get_aabb()
	var footprint := Rect2(Vector2(box.position.x, box.position.z), Vector2(box.size.x, box.size.z))
	var terrain := _game.course._podium_terrain_range(footprint)
	var clearance := INF
	for node in podium.get_children():
		var step := node as MeshInstance3D
		if step != null and step != pad and step.visible:
			var bounds := step.global_transform * step.get_aabb()
			clearance = minf(clearance, bounds.position.y - terrain.y)
	_check(clearance >= 0.059 and is_finite(clearance), "every step clears the highest terrain by 6 cm")
	_check(terrain.x - box.position.y >= 0.099, "deck extends into the ground with no floating edge")
	if players == 4:
		var last := podium.spot(3)
		_check(podium.rank(3) == 4 and absf(last.y - box.end.y) < 0.001 and footprint.has_point(Vector2(last.x, last.z)),
			"fourth player stands on the deck beside the steps")


func _finish(connections: int, disconnect_connections: int, roster_connections: int, sample_connections: int) -> void:
	var reference: WeakRef = weakref(_game)
	for audio: AudioStreamPlayer in _game.find_children("*", "AudioStreamPlayer", true, false):
		audio.stop()
		audio.stream = null
	_game.queue_free()
	_game = null
	for frame in range(4):
		await get_tree().process_frame
	_check(reference.get_ref() == null, "scene released")
	_check(ControllerHub.button_pressed.get_connections().size() == connections, "controller signal connections released")
	_check(ControllerHub.controller_disconnected.get_connections().size() == disconnect_connections, "disconnect signal released")
	_check(ControllerHub.roster_changed.get_connections().size() == roster_connections, "roster signal released")
	_check(ControllerHub.samples_received.get_connections().size() == sample_connections, "gesture signal released")
	# Fixed-fps test frames can outrun the real audio mixer even with the Dummy driver.
	var drain_until := Time.get_ticks_msec() + 350
	while Time.get_ticks_msec() < drain_until:
		OS.delay_msec(1)
		await get_tree().process_frame
	print("RS_GOLF_TESTS: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures else 0)


func _wait_phase(target: int, frames: int) -> void:
	for frame in range(frames):
		if _game.phase == target:
			return
		await get_tree().process_frame
	_check(false, "phase deadline")


func _motion(p: RSPartyGame.Player, gyro: Vector3, count: int) -> void:
	var t := p.c.sample_time
	var pose := p.c.orientation
	for i in count:
		if not gyro.is_zero_approx():
			pose = (pose * Quaternion(gyro.normalized(), gyro.length() * 0.005)).normalized()
		p.c.push_sample(t + (i + 1) * 0.005, pose, gyro, Vector3.ZERO, Vector3.ZERO)
	_game._on_samples_received(p.c, count)
	_game._advance_input(p, count * 0.005)


func _queue_swing(p: RSPartyGame.Player, gyro: Vector3) -> void:
	_motion(p, Vector3.ZERO, 1)
	_game._player_button(p, RSController.BTN_B, true)
	_game._player_button(p, RSController.BTN_B, false)
	_motion(p, -gyro * 0.6, 20)
	_motion(p, gyro, 18)


func _grip_shot(axis: Vector3, address: Quaternion, left: bool, speed: float, putt := false,
		miss := 0.0, twist := 0.0) -> RSGolfSwing:
	var c: RSController = MirroredGolfController.new() if left else RSController.new()
	c.push_sample(1.0, address, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	var swing := RSGolfSwing.new()
	swing.begin(c, putt)
	var angle := 0.0
	for i in 90:
		# A quick takeaway followed by a controlled return. The initial grip can be rolled or tilted.
		var rate := 9.0 if i < 8 else -speed
		angle += rate * 0.01
		var drift := Quaternion(Vector3.UP, miss * minf(1.0, maxf(0.0, (i - 8) / 4.0)))
		var face := Quaternion(Vector3.FORWARD, twist * minf(1.0, maxf(0.0, (i - 8) / 4.0)))
		var pose := drift * Quaternion(axis, angle) * face
		var gyro := face.inverse() * axis * rate
		c.push_sample(1.0 + (i + 1) * 0.01, address * pose, gyro, Vector3.ZERO, Vector3.ZERO)
		swing.feed(c, 1)
		if not swing.active():
			break
	return swing


func _m2_checks() -> void:
	_game._start_countdown()
	var p: RSPartyGame.Player = _game.ordered()[0]
	var state := p.data as RSGolfState
	_check(_game._countdown_time() == 7.0 and _game.hole_tick == 0, "four-second flyover plus shared three-second countdown")
	var shoulder := p.cam.global_position
	_game._countdown_process(0.0)
	_check(p.cam.global_position.distance_to(shoulder) > 1.0, "opening flyover starts away from the aim camera")
	_game.open_pause()
	var paused_camera := p.cam.global_transform
	var paused_phase := _game.phase_time
	await get_tree().process_frame
	await get_tree().process_frame
	_check(p.cam.global_transform == paused_camera and _game.phase_time == paused_phase, "pause freezes the first flyover")
	_game.ui.pause.close()
	_game.phase = RSPartyGame.Phase.PLAY
	p.fake = false
	_motion(p, Vector3.ZERO, 1)
	var old_club := state.club
	_game._player_button(p, RSController.BTN_A, true)
	_check(state.club != old_club, "full swing club selection")
	_game._player_button(p, RSController.BTN_B, true)
	_game._player_button(p, RSController.BTN_B, false)
	_check(state.armed and state.rules.stroke_count() == 0, "a tap locks address after the thumb leaves B")
	_motion(p, Vector3.RIGHT * 8.0, 16)
	_check(state.armed and not state.requested and state.swing.pose_arc < -0.4,
		"raising the phone tip is a visible takeaway, with no shot on the backswing")
	_game._player_button(p, RSController.BTN_C, true)
	_check(not state.armed and not state.requested, "C cancels a tapped stroke")
	_motion(p, Vector3.RIGHT * 5.0, 8)
	_game._player_button(p, RSController.BTN_B, true)
	_game._on_samples_received(p.c, 8)
	_motion(p, Vector3.ZERO, 16)
	_check(state.armed and not state.requested and state.swing.pose_arc == 0.0,
		"old motion cannot cross a newly captured ball")
	_game._advance_input(p, RSGolfSwing.MAX_SILENCE + 0.01)
	_check(not state.armed and not state.requested, "a stalled stream disarms")
	_check(state.notice == RSGolfHud.failure_text(RSGolfSwing.Failure.STALE), "signal loss has a retry message")
	_motion(p, Vector3.ZERO, 1)
	_game._player_button(p, RSController.BTN_B, true)
	p.c.push_sample(p.c.sample_time - 0.1, Quaternion.IDENTITY, Vector3.RIGHT * 8.0, Vector3.ZERO, Vector3.ZERO)
	_game._on_samples_received(p.c, 1)
	_check(not state.armed, "a backwards hub clock cancels")
	_game._player_button(p, RSController.BTN_B, true)
	_motion(p, Vector3.RIGHT * 5.0, 12)
	_game._player_button(p, RSController.BTN_B, false)
	_game.open_pause()
	_game.ui.pause.close()
	_motion(p, Vector3.ZERO, 12)
	_check(not state.armed and not state.requested, "pause disarms even after B is up")
	_control_feedback(p, state)
	_queue_swing(p, Vector3(8.0, 0.0, 0.0))
	_check(state.requested and is_equal_approx(state.human_shot.x, RSGolfSwing.power_for(8.0, false)),
		"200 Hz sample batches queue one calibrated stroke")
	_game._player_button(p, RSController.BTN_B, false)
	_game._play_process(RSGolfGame.STEP)
	_check(state.rules.stroke_count() == 1 and state.flying, "repeated release cannot score again")
	var address := Quaternion.from_euler(Vector3(-0.7, 0.42, 1.1))
	var right := _grip_shot(Vector3.RIGHT, address, false, 5.5)
	var left := _grip_shot(Vector3.LEFT, address, true, 5.5)
	var angled := _grip_shot(Vector3(0.6, 0.8, 0.0), address, false, 5.5)
	_check(is_equal_approx(right.output.x, RSGolfSwing.power_for(5.5, false))
		and right.output.is_equal_approx(left.output) and right.output.is_equal_approx(angled.output),
		"tilted grips, mirrored hands and different swing planes use the crossing rate, never the faster takeaway")
	var missed := _grip_shot(Vector3.RIGHT, address, false, 8.0, false, 0.22)
	var slow := _grip_shot(Vector3.RIGHT, address, false, 1.5)
	_check(missed.failure == RSGolfSwing.Failure.MISSED and slow.failure == RSGolfSwing.Failure.SLOW
		and missed.output == Vector3.ZERO and slow.output == Vector3.ZERO, "wide and slow crossings cannot score")
	var putt := _grip_shot(Vector3.RIGHT, address, false, 2.4, true, 0.0, 0.2).output
	_check(is_equal_approx(putt.x, RSGolfSwing.power_for(2.4, true)) and putt.y < 0.0 and putt.z == 0.0,
		"putts measure speed at contact and wrist rotation turns the face without side spin")
	for other: RSPartyGame.Player in _game.ordered():
		other.fake = false
	_early_reaction(p, state)
	_game._play_process(float(RSGolfRules.HOLE_TICKS) * RSGolfGame.STEP)
	_check(_game.card_elapsed == 0.0, "completed or capped players enter the scorecard")
	for other: RSPartyGame.Player in _game.ordered():
		_game._player_button(other, RSController.BTN_A, true)
	_game._play_process(RSGolfGame.CARD_MINIMUM)
	_check(_game.hole_index == 0, "scorecard cannot be skipped before two seconds")
	for other: RSPartyGame.Player in _game.ordered():
		_game._player_button(other, RSController.BTN_A, true)
	_game._play_process(RSGolfGame.STEP)
	_check(_game.hole_index == 1 and _game.intro_elapsed >= 0.0 and _game.hole_tick == 0, "all humans can confirm into the next flyover")
	_game.open_pause()
	var intro := _game.intro_elapsed
	_game._play_process(1.0)
	_check(_game.intro_elapsed == intro and _game.hole_tick == 0, "pause freezes the later flyover and the hole clock")
	_game.ui.pause.close()
	_game._play_process(RSGolfGame.NEXT_INTRO)
	_check(_game.intro_elapsed < 0.0 and _game.hole_tick == 0, "flyover ends before the next hole timer starts")
	# Skip directly to each deadline to exercise the presentation boundary without a full match.
	for hole in [1, 2]:
		_game.hole_tick = RSGolfRules.HOLE_TICKS - 1
		for other: RSPartyGame.Player in _game.ordered():
			(other.data as RSGolfState).rules.tick = _game.hole_tick
		if hole == 2:
			_prepare_contact(state, 1)
		_game._play_process(RSGolfGame.STEP)
		if hole == 1:
			_check(state.reaction_move == RSGolferRig.Move.DISAPPOINTED and _game.card_elapsed == 0.0,
				"cap starts a miss reaction without adding time to the hole")
			var before_miss := state.rig.capture()
			_game._play_process(RSGolferRig.MISS_SECONDS * 0.35)
			var miss := state.rig.capture()
			_check(miss[2].x > before_miss[2].x + 0.20 and miss[0].y < before_miss[0].y and _hands_on_club(state.rig),
				"cap drops shoulders while keeping both hands on the club")
			_game._play_process(RSGolfGame.CARD_SECONDS)
			_game._play_process(RSGolfGame.NEXT_INTRO)
	_check(_game.phase == RSPartyGame.Phase.RESULTS and state.motion.mode == RSGolfBall.Mode.HOLED
		and _game._replay_at == RSGolfCamera.CUP_SECONDS and not _game.ui.results_panel.visible,
		"final cup contact keeps its close-up before showing results")
	var cup_start := state.rig.capture()
	var score := state.rules.summary()
	_game.phase_time = 0.42
	_game._results_process(0.42)
	_check(state.rig.capture()[0].y > cup_start[0].y + 0.32 and state.rules.summary() == score
		and _game._replay_at == RSGolfCamera.CUP_SECONDS,
		"celebration moves during the existing final close-up without changing the ledger or replay start")
	_game.open_pause()
	var pause_pose := state.rig.capture()
	_game._results_process(0.32)
	_check(get_tree().paused and state.rig.capture() == pause_pose, "pausing results freezes the close-up reaction")
	_game.ui.pause.close()
	_game.restart_round()
	await _wait_phase(RSPartyGame.Phase.COUNTDOWN, 8)
	_check(_game.intro_elapsed < 0.0 and _game.card_elapsed < 0.0 and _game.hole_index == 0
		and _game.hole_tick == 0 and not state.armed and not state.requested and state.reaction_at < 0.0,
		"restart resets presentation, input and reactions")


func _early_reaction(p: RSPartyGame.Player, state: RSGolfState) -> void:
	_game._round_started(_game.ordered())
	_prepare_contact(state, 1)
	_game._play_process(RSGolfGame.STEP)
	var tee_stance := state.rig.global_transform
	var at_cup := state.rig.capture()
	var score := state.rules.summary()
	_check(state.done and state.reaction_move == RSGolferRig.Move.CELEBRATE and _game.card_elapsed < 0.0,
		"a player starts celebrating while other players stay in the hole")
	_game._play_process(0.43)
	_check(state.rig.capture()[0].y > at_cup[0].y + 0.32 and state.rig.global_transform == tee_stance
		and _hands_on_club(state.rig), "an early finisher lifts the club in place with both hands")
	_game._play_process(0.74)
	_game._pose_rig(p)
	var waiting := state.rig.capture()
	_game._play_process(0.28)
	_check(waiting != state.rig.capture() and state.reaction_progress(_game._pose_clock) == 1.0
		and state.rig.global_transform == tee_stance and state.rules.summary() == score,
		"celebration settles into animated waiting without changing the player's result")


static func _hands_on_club(rig: RSGolferRig) -> bool:
	var line := rig._club.position
	for name in ["hand_l", "hand_r"]:
		var wrist := rig._pose[rig._bone[name]] as Transform3D
		var from_grip := wrist.origin - line
		if from_grip.slide(rig._shaft).length() > 0.13 or absf(from_grip.dot(rig._shaft)) > 0.19:
			return false
	return true


func _control_feedback(p: RSPartyGame.Player, state: RSGolfState) -> void:
	_game._player_recentered(p)
	var heading := state.heading
	for i in 10:
		_orientation(p, Quaternion(Vector3.BACK, deg_to_rad(3.0)))
		_game._advance_input(p, 0.016)
	_check(state.heading == heading, "repeated slight tremor is inside the captured aim deadzone")
	for i in 20:
		_orientation(p, Quaternion(Vector3.BACK, deg_to_rad(16.0)))
		_game._advance_input(p, 0.016)
	_check(state.heading.angle_to(heading) > 0.001 and state.heading.angle_to(heading) < deg_to_rad(3.0),
		"tilt makes a bounded fine adjustment")
	_game._player_recentered(p)
	_check(state.heading.is_equal_approx(heading), "D's recenter event aims at the same flag")
	_game._player_button(p, RSController.BTN_B, true)
	var at_address := state.rig.face_position()
	_check(at_address.distance_to(state.position) < 0.001, "the visible clubface meets the ball at calibrated address")
	_motion(p, Vector3.RIGHT * 6.0, 20)
	_game._pose_rig(p)
	var back := state.rig.capture()
	_check((state.rig.face_position() - at_address).dot(state.heading) < -0.10, "the character takes the club away from the target")
	_check(state.swing.pose_arc < -0.3 and not state.swing.delivering and state.swing.power_preview < 0.001,
		"backswing moves the rig without falsely filling power")
	_motion(p, Vector3.LEFT * 8.0, 12)
	_game._pose_rig(p)
	_check(state.swing.delivering and state.swing.pose_arc < 0.0 and state.swing.power_preview > 0.2
		and state.rig.capture() != back and not state.requested, "returning toward the ball raises the meter before impact")
	_motion(p, Vector3.LEFT * 8.0, 8)
	_check(state.requested and not state.armed, "crossing the ball while B is still down triggers a single stroke")
	var before_reconnect := state.heading
	p.c.connected = false
	ControllerHub.controller_disconnected.emit(p.c)
	p.c.connected = true
	ControllerHub.controller_connected.emit(p.c)
	_game._player_button(p, RSController.BTN_B, false)
	_check(not state.requested and not state.armed and state.aim_waiting, "reconnect cannot release an old swing")
	_orientation(p, Quaternion(Vector3.BACK, deg_to_rad(28.0)))
	_game._advance_input(p, 0.04)
	_check(not state.aim_waiting and state.heading.is_equal_approx(before_reconnect), "first fresh reconnect sample captures a new neutral aim")


func _orientation(p: RSPartyGame.Player, pose: Quaternion) -> void:
	p.c.push_sample(p.c.sample_time + 0.005, pose, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	_game._on_samples_received(p.c, 1)


func _feedback_math() -> void:
	var area := Rect2(-32.0, -32.0, 64.0, 64.0)
	var cup := Vector3(8.0, 0.0, 8.0)
	var world := PhysicsFixture.make(Vector2.ZERO, 0.0, [], [], cup, area)
	var ball := PhysicsFixture.ball(world, Vector3.ZERO)
	var from := ball.position
	var preview := RSGolfAimPreview.new()
	var putt := RSGolfShot.Mode.PUTT
	var full := RSGolfShot.Mode.FULL
	preview.refresh(world, from, Vector3.FORWARD, 20.0, Vector3(0.1, 0.0, 0.0), 2, putt, 0.0)
	var weak := preview.distance
	preview.refresh(world, from, Vector3.FORWARD, 20.0, Vector3(0.2, 0.0, 0.0), 2, putt, 0.2)
	_check(weak > 1.5 and preview.distance > weak and preview.points.size() <= RSGolfAimPreview.MAX_SEGMENTS + 1,
		"rolling forecast is bounded and increases with power")
	preview.refresh(world, from, Vector3.FORWARD, 22.0, Vector3.RIGHT, 2, full, 0.2)
	_check(preview.landing.is_finite() and preview.points.size() > 5 and preview.points[3].y > from.y + 0.4,
		"full preview shows an airborne arc and first landing")
	_check(ball.position == from and ball.age_ticks == 0 and ball.outcome == -1 and ball.mode == RSGolfBall.Mode.REST,
		"preview never advances or modifies the live ball")
	var weak_twist := RSGolfSwing.map_shot(8.0, -0.3, false)
	var hard_twist := RSGolfSwing.map_shot(8.0, 0.3, false)
	_check(weak_twist.x == hard_twist.x and weak_twist.y == -hard_twist.y and weak_twist.z == -hard_twist.z,
		"opposite twists mirror direction and side spin without altering shot power")
	_check(RSGolfSwing.power_for(0.7, true) < 0.02 and RSGolfSwing.power_for(2.0, true) > 0.1
		and RSGolfSwing.power_for(9.0, false) > RSGolfSwing.power_for(5.0, false), "putt and full curves preserve gentle inputs and higher power")
	var spin := Vector3(1.0, 0.0, RSGolfSwing.MAX_SIDE_SPIN)
	var aim := RSGolfShot.new()
	var target := RSGolfShot.manual_target(world, from, Vector3.FORWARD, 22.0, spin, RSGolfWorldHit.new())
	aim.aim(world, from, target, 2, full, spin.z, true)
	ball.strike(aim.velocity, aim.spin)
	var descending := false
	for i in 400:
		ball.step()
		descending = descending or ball.velocity.y < 0.0
		if descending and ball.position.y < 0.15 and ball.velocity.y > 0.0:
			break
	preview.refresh(world, from, Vector3.FORWARD, 22.0, spin, 2, full, 0.2)
	_check(absf(preview.landing.x - ball.position.x) < 0.15 and preview.landing.x < 0.0,
		"side-spin landing estimate uses the same Magnus scaling and direction as the ball")
	var pond: Array = [Vector2(0.0, -18.0), Vector2(7.0, 8.0), 0.0, 0.6]
	world = PhysicsFixture.make(Vector2.ZERO, 0.0, [pond], [], cup, area)
	preview.invalidate()
	preview.refresh(world, from, Vector3.FORWARD, 22.0, Vector3.RIGHT, 2, full, 0.2)
	_check(is_equal_approx(preview.landing.y, 0.6 + RSGolfBall.RADIUS), "inland pond ends the forecast at its own water level")
	preview.invalidate()
	preview.refresh(world, from, Vector3.FORWARD, 150.0, Vector3.RIGHT, 0, full, 0.2)
	_check(not preview.landing.is_finite() and preview.points.size() > 1, "an out-of-range arc displays a path without a false landing")
	_trajectory_checks(PhysicsFixture.make(Vector2.ZERO, 0.0, [], [], cup, area), false)
	_trajectory_checks(PhysicsFixture.make(Vector2.ZERO, 0.0, [], [], cup, area), true)
	_scorecard_layout()
	_landing_hint()


func _trajectory_checks(world: RSGolfWorld, rolling: bool) -> void:
	var velocity := Vector3(1.3, 0.0, -0.6) if rolling else Vector3(2.5, 12.5, -6.0)
	var reference := PhysicsFixture.ball(world, Vector3.ZERO)
	var shown := PhysicsFixture.ball(world, Vector3.ZERO)
	reference.strike(velocity, Vector3.ZERO, rolling)
	shown.strike(velocity, Vector3.ZERO, rolling)
	var start := shown.position
	var path := PackedVector3Array([start])
	while reference.active():
		reference.step()
		path.append(reference.position)
	var plan := RSGolfTrajectory.new()
	plan.begin(shown)
	var view := RSGolfCamera.new()
	var cam := Camera3D.new()
	add_child(cam)
	cam.position = start - plan.heading * 4.0 + Vector3.UP * 2.0
	var previous := -plan.heading
	var swept := 0.0
	var stable := true
	var worst_step := 0.0
	var following := true
	var exact := true
	var hidden_until_ready := true
	for tick in range(1, path.size()):
		plan.advance(shown)
		if plan.length < 0:
			hidden_until_ready = hidden_until_ready and shown.position == start
		if plan.length >= 0:
			exact = exact and plan.position_at(tick) == path[tick]
		var display := plan.display_tick(0.5)
		var at := plan.position_at(display)
		view.update(cam, world.surface, at, plan.heading, shown, rolling, 1.0 / 120.0,
			Vector3.INF, plan, 0.5)
		var offset := cam.position - at
		var bearing := Vector3(offset.x, 0.0, offset.z).normalized()
		if shown.active() and not bearing.is_zero_approx():
			var change := previous.signed_angle_to(bearing, Vector3.UP)
			stable = stable and change >= -0.001
			worst_step = maxf(worst_step, absf(change))
			swept += change
			previous = bearing
			if display >= 30.0:
				following = following and (-cam.basis.z).dot(cam.position.direction_to(at)) > 0.999
		if tick < path.size() - 1:
			exact = exact and shown.outcome < 0
	_check(exact and plan.length == path.size() - 1 and shown.position == reference.position
		and shown.outcome == reference.outcome, "playback matches the full solver path and exact terminal event tick")
	_check(hidden_until_ready and following and stable and worst_step < 0.09,
		"the ball stays at address until its path is complete, then remains framed without reversals or cuts")
	_check(absf(swept - (0.0 if rolling else TAU)) < 0.02, "one orbit for a flying shot and no spin for a putt")
	cam.free()


func _landing_hint() -> void:
	var camera := Camera3D.new()
	add_child(camera)
	var split := Vector2(796.0, 446.0)
	var landing := Vector3(0.0, 0.0, -120.0)
	var ball := Vector3(2.0, -1.0, -4.0)
	var pin := Vector3(-10.0, -2.0, -80.0)
	var centre := RSGolfCamera.landing_hint_position(camera, split, landing, ball, pin)
	_check(centre.is_equal_approx(split * 0.5) and RSGolfCamera.LANDING_HINT_HEIGHT >= 12.0,
		"distant landing projects to a legible marker in a four-player viewport")
	_check(not RSGolfCamera.landing_hint_position(camera, split, -landing, ball, pin).is_finite()
		and not RSGolfCamera.landing_hint_position(camera, split, landing + Vector3.RIGHT * 400.0, ball, pin).is_finite(),
		"offscreen and behind-camera landings do not draw")
	_check(not RSGolfCamera.landing_hint_position(camera, split, landing, landing, pin).is_finite()
		and not RSGolfCamera.landing_hint_position(camera, split, landing, ball, landing).is_finite(),
		"landing hint stays clear of the ball and flag")
	camera.queue_free()


func _scorecard_layout() -> void:
	const CARD_WIDTH := 670.0
	const CELL_WIDTH := (CARD_WIDTH - 36.0) / 6.0
	var original := RSSettings.text_size
	for mode in RSSettings.TEXT_SCALES.size():
		RSSettings.text_size = mode
		for label: String in ["8 (+4) / 0", "罚杆封顶", "Penalty cap", "超时", "Timeout"]:
			var big := label == "8 (+4) / 0"
			var font := RSUi.font_numeric() if big else RSUi.font()
			var fit := RSGolfHud.cell_font_size(label, CELL_WIDTH, 1.0, font, 19.0 if big else 13.0)
			_check(fit >= (16 if big else 11) and font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, fit).x <= CELL_WIDTH - 8.0,
				"four-player results column fits score and separate cap text in both languages and scales")
	RSSettings.text_size = original


func _lifecycle() -> void:
	_game.restart_round()
	await _wait_phase(RSPartyGame.Phase.PLAY, ceili(_game._countdown_time() * 60.0) + 60)
	var p: RSPartyGame.Player = _game.ordered()[0]
	var state := p.data as RSGolfState
	_check(_game.hole_index == 0 and state.rules.score() == 0 and state.rules.summary()["holes"][2]["strokes"] == 0, "restart clears previous round")
	p.fake = false
	_motion(p, Vector3.ZERO, 1)
	var reach := state.club
	_game._player_button(p, RSController.BTN_A, true)
	_check(state.club != reach, "A selects the next full-swing club")
	_game._player_button(p, RSController.BTN_B, false)
	_check(state.rules.stroke_count() == 0, "release without arming is ignored")
	_game._player_button(p, RSController.BTN_B, true)
	_game._player_button(p, RSController.BTN_C, true)
	_game._player_button(p, RSController.BTN_B, false)
	_check(not state.armed and not state.requested and not state.flying, "C cancels placeholder shot")
	_game._player_button(p, RSController.BTN_B, true)
	_game.open_pause()
	var elapsed := _game.hole_elapsed
	var position := state.position
	for frame in range(5):
		await get_tree().process_frame
	_check(get_tree().paused and _game.hole_elapsed == elapsed and state.position == position, "pause freezes round and ball")
	_check(not state.armed, "pause cancels pending shot")
	_game.ui.pause.close()
	_game._player_button(p, RSController.BTN_B, false)
	_check(state.rules.stroke_count() == 0, "pause release cannot launch")
	_queue_swing(p, Vector3(8.0, 0.0, 0.0))
	_game._player_button(p, RSController.BTN_B, false)
	_check(state.requested and state.rules.stroke_count() == 0, "crossing queues a stroke without advancing the rules")
	_game._play_process(RSGolfGame.STEP)
	_check(state.flying and state.rules.stroke_count() == 1, "one armed impact launches exactly once")
	p.fake = false
	p.c.connected = false
	state.armed = true
	_game._play_process(0.01)
	_check(not state.armed and not state.requested and not p.fake, "disconnect cancels input without bot takeover")
	p.c.connected = true
	for other: RSPartyGame.Player in _game.players.values():
		other.fake = false
	_game._play_process(150.0)
	for other: RSPartyGame.Player in _game.players.values():
		var other_state := other.data as RSGolfState
		_check(other_state.done and other_state.rules.stroke_count() == int(other_state.rules.summary()["holes"][0]["par"]) + 4, "deadline caps every unfinished player")
	_check(_game.card_elapsed == 0.0, "first completed hole enters hold")
	_game._play_process(RSGolfGame.CARD_SECONDS)
	_check(_game.hole_index == 1 and _game.hole_elapsed == 0.0, "hole transition resets effective timer")
	for other: RSPartyGame.Player in _game.players.values():
		other.fake = true
	_game._to_lobby()
	for other: RSPartyGame.Player in _game.players.values():
		other.ready = false
	var old_course: WeakRef = weakref(_game.course)
	var old_world: WeakRef = weakref(_game.course.get_parent())
	var expected_map := 1 - _game.map_index
	var original_demo := _game.demo
	_game.demo = 0  # The public map picker is intentionally disabled in demo mode.
	_game.pick_map(1)
	_check(_game._pending_map == expected_map, "map picker schedules the chosen map")
	_game._apply_pending_map()
	_game.demo = original_demo
	for frame in range(2):
		await get_tree().process_frame
	_check(_game.map_index == expected_map and _game.course.map_index == expected_map, "public map picker rebuilds selected map")
	_check(old_course.get_ref() == null and old_world.get_ref() == null, "old map and environment released")
	_check(_game._world.get_child_count() == 4 and _game._podium.get_parent() == _game._world,
		"one course, sky, sun and podium remain")
	_check(state.rules.score() == 0 and state.rules.stroke_count() == 0 and _game.hole_index == 0, "map switch clears project state")
	_disconnect_checks(p)
	_deadline_checks(p)
	_chunk_checks(p)
	_coordination_checks(p)
	var ball: WeakRef = weakref(state.ball)
	var trail: WeakRef = weakref(state.visual.trail)
	var ring: WeakRef = weakref(state.visual.ring)
	_game._remove_player(p.c.id)
	await get_tree().process_frame
	_check(ball.get_ref() == null and p.data == null, "player removal releases project state")
	_check(trail.get_ref() == null and ring.get_ref() == null, "player removal releases trail and ground ring")


func _projection_checks() -> void:
	var viewport := SubViewport.new()
	viewport.own_world_3d = true
	add_child(viewport)
	var camera := Camera3D.new()
	viewport.add_child(camera)
	for size: Vector2i in [Vector2i(1062, 446), Vector2i(1062, 896), Vector2i(2133, 900)]:
		viewport.size = size
		for angle: float in [55.0, 72.0, 95.0]:
			camera.fov = angle
			for depth: float in [2.0, 8.0, 50.0]:
				var at := Vector3(0.3, -0.2, -depth)
				var radius := RSGolfState.Visual.radius_for_camera(camera, at)
				# Independent engine screen projection, not a copy of the radius formula.
				var left := camera.unproject_position(at - Vector3.RIGHT * radius)
				var right := camera.unproject_position(at + Vector3.RIGHT * radius)
				var top := camera.unproject_position(at + Vector3.UP * radius)
				var bottom := camera.unproject_position(at - Vector3.UP * radius)
				_check(absf(right.x - left.x) >= 7.995 and absf(bottom.y - top.y) >= 7.995, "actual camera projection respects eight-pixel ball floor")
				_check(radius >= RSGolfBall.RADIUS, "presentation never shrinks the physical-size sphere")
	viewport.size = Vector2i(1062, 446)
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 20.0
	var at := Vector3(0, 0, -10)
	var radius := RSGolfState.Visual.radius_for_camera(camera, at)
	_check(absf(camera.unproject_position(at + Vector3.UP * radius).y - camera.unproject_position(at - Vector3.UP * radius).y) >= 7.995, "orthogonal camera pixel floor uses actual projection")
	camera.projection = Camera3D.PROJECTION_PERSPECTIVE
	_check(RSGolfState.Visual.radius_for_camera(camera, Vector3(0, 0, -0.2)) == RSGolfBall.RADIUS, "near physical sphere is not enlarged unnecessarily")
	_check(RSGolfState.Visual.radius_for_camera(camera, Vector3(0, 0, 1)) == RSGolfBall.RADIUS, "behind-camera centre never becomes a giant display sphere")
	remove_child(viewport)
	viewport.free()


func _display_checks() -> void:
	await get_tree().process_frame  # Let production containers assign real player viewport sizes.
	var p: RSPartyGame.Player = _game.ordered()[0]
	var state := p.data as RSGolfState
	var before := [state.motion.position, state.motion.previous_position, state.motion.velocity,
		state.motion.spin, state.motion.mode, state.motion.age_ticks, state.motion.outcome,
		state.rules.summary(), p.score, _game.hole_tick, _game._accumulator]
	var nodes := _game.get_child_count()
	var ball_material := state.ball.material_override
	var trail_material := state.visual.trail.material_override
	var ring_material := state.visual.ring.material_override
	var history := state.visual.trail.multimesh
	for frame in 120:
		_game._sync_ball(p, 1.0 / 60.0)
	var after := [state.motion.position, state.motion.previous_position, state.motion.velocity,
		state.motion.spin, state.motion.mode, state.motion.age_ticks, state.motion.outcome,
		state.rules.summary(), p.score, _game.hole_tick, _game._accumulator]
	_check(before == after, "display and camera updates cannot advance physics, scoring or the shared clock")
	_check(_game.get_child_count() == nodes and state.ball.material_override == ball_material and state.visual.trail.material_override == trail_material and state.visual.ring.material_override == ring_material and state.visual.trail.multimesh == history, "repeated updates reuse nodes, materials and trail allocation")
	_check(absf((state.ball.mesh as SphereMesh).radius - RSGolfBall.RADIUS) < 1.0e-8 and state.ball.scale.x >= 1.0, "only the display transform enlarges the ball")
	_check(state.visual.ring.visible and history.visible_instance_count == 0, "a ready ground ball has a ring and no flight trail")
	for frame in 30:
		state.visual.update(state.position + Vector3(frame * 0.2, 1.0, 0), RSGolfBall.Mode.FLIGHT, false, p.cam, _game.course.surface, 1.0 / 60.0)
	_check(history.visible_instance_count > 0 and history.visible_instance_count < RSGolfState.Visual.SAMPLES and not state.visual.ring.visible, "bounded flight history draws a trail and hides the ground ring")
	state.visual.reset()
	_check(history.visible_instance_count == 0 and not state.visual.trail.visible and not state.visual.ring.visible, "new-hole reset clears presentation history and indicators")
	_game._sync_ball(p)


func _disconnect_checks(p: RSPartyGame.Player) -> void:
	_game.phase = RSPartyGame.Phase.PLAY
	for other: RSPartyGame.Player in _game.players.values():
		other.fake = false
	for roster: bool in [false, true]:
		_game._round_started(_game.ordered())
		var state := p.data as RSGolfState
		_queue_swing(p, Vector3(8.0, 0.0, 0.0))
		_check(state.requested, "disconnect race starts with queued release")
		p.c.connected = false
		if roster:
			ControllerHub.roster_changed.emit()
		else:
			ControllerHub.controller_disconnected.emit(p.c)
		p.c.connected = true  # Both Hub messages can precede the next simulation tick.
		_game._play_process(RSGolfGame.STEP)
		_check(state.rules.stroke_count() == 0 and not state.flying and not state.requested and not p.fake, "transient disconnect cancels queued release without takeover")
		_queue_swing(p, Vector3(8.0, 0.0, 0.0))
		_game._play_process(RSGolfGame.STEP)
		_check(state.rules.stroke_count() == 1 and state.flying, "reconnected player requires a fresh release")
	for other: RSPartyGame.Player in _game.players.values():
		other.fake = true


func _coordination_setup(human: RSPartyGame.Player, bot: RSPartyGame.Player, seed_value: int) -> void:
	_game.phase = RSPartyGame.Phase.PLAY
	_game._round_started(_game.ordered())
	for p: RSPartyGame.Player in _game.players.values():
		p.fake = false
		p.c.connected = true
		if p != bot:
			var state := p.data as RSGolfState
			_prepare_contact(state, 1)
	_game._play_tick()  # Legal first-step contacts; the bot remains READY on the same clock.
	for p: RSPartyGame.Player in _game.players.values():
		p.fake = p != human
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var state := bot.data as RSGolfState
	state.bot.reset(seed_value)
	var distance := rng.randf_range(80, 180)
	var placed := false
	var support := RSGolfWorldHit.new()
	for offset in 41:
		var candidate := _route_before_pin(distance + offset * 0.5)
		if _game.physics_world.legal_placement(candidate, RSGolfBall.RADIUS, support):
			placed = state.place_at(candidate)
			break
	if not placed:
		placed = state.place_at(_game.course.tee_pos(0))
	_check(placed, "seeded bot starts on a legal real-course lie")
	state.reach_index = 0


func _route_before_pin(distance: float) -> Vector3:
	var path: PackedVector2Array = _game.course.holes[0]["path"]
	var from := path[path.size() - 1]
	for index in range(path.size() - 2, -1, -1):
		var to := path[index]
		var length := from.distance_to(to)
		if length > 0.0 and distance <= length:
			var point := from.lerp(to, distance / length)
			return Vector3(point.x, _game.course.height_at(point.x, point.y), point.y)
		distance -= length
		from = to
	return _game.course.tee_pos(0)


func _prepare_contact(state: RSGolfState, steps: int) -> void:
	# Timing fixtures use a real rolling sphere on an independent small flat world.
	# The public game still advances the actual rules and fixed-step scheduler.
	state._world = PhysicsFixture.make(Vector2.ZERO, 0.0, [], [], Vector3.ZERO)
	var distance := RSGolfWorld.CUP_RADIUS - RSGolfBall.RADIUS + (steps - 0.5) * RSGolfGame.STEP
	_check(state.place_at(Vector3(-distance, 0.0, 0.0)), "timed contact starts on supported ground")
	state.arm(_game.hole_tick)
	state.request(_game.hole_tick)
	_check(state.launch(Vector3.ZERO), "timed contact consumes one real physical stroke")
	# Use the real launch to claim the stroke key, then plan the analytic 1 m/s fixture.
	state.motion.reset(state._world, Vector3(-distance, 0.0, 0.0))
	state.motion.strike(Vector3.RIGHT, Vector3.ZERO, true)
	state.trajectory.begin(state.motion)


func _coordination_run(human: RSPartyGame.Player, bot: RSPartyGame.Player, seed_value: int, batched: bool) -> Dictionary:
	_coordination_setup(human, bot, seed_value)
	var calls := 0
	while _game.card_elapsed < 0.0 and calls < RSGolfRules.HOLE_TICKS:
		if batched:
			_game._play_process(RSGolfGame.STEP)  # Four unchanged fixed steps per render interval.
		else:
			_game._play_tick()  # 1x reference scheduler; same immediate-shot policy and rule clock.
		calls += 1
	var state := bot.data as RSGolfState
	_check(state.done and _game.card_elapsed == 0.0, "only the final bot terminal state opens the scorecard")
	return {"summary": state.rules.summary(), "position": state.position, "tick": _game.hole_tick, "calls": calls}


func _coordination_checks(human: RSPartyGame.Player) -> void:
	var extra_id := -9401  # synthetic demo-1 opponent, never registered in ControllerHub
	if _game.players.size() == 1:
		var controller := RSController.new()
		controller.id = extra_id
		controller.player = 2
		controller.connected = true
		controller.kind = "bot"
		_game._add_player(controller, true)
	var bot: RSPartyGame.Player = _game.ordered()[1]
	_game.phase = RSPartyGame.Phase.PLAY
	_game._round_started(_game.ordered())
	_check(not _game._humans_finished() and _game._simulation_speed() == 1.0, "pure demo never accelerates")
	human.fake = false
	_check(not _game._humans_finished() and _game._simulation_speed() == 1.0, "an unfinished human keeps the normal cadence")
	_coordination_setup(human, bot, 71)
	_check(_game._humans_finished() and _game._simulation_speed() == 4.0 and _game.card_elapsed < 0.0, "human finish enables speed without cutting off bot")
	var tick := _game.hole_tick
	_game.open_pause()
	_game._play_process(1.0)
	_check(_game.hole_tick == tick and _game._accumulator == 0.0, "pause also freezes accelerated match time")
	_game.ui.pause.close()
	_game._play_process(RSGolfGame.STEP)
	var state := bot.data as RSGolfState
	_check(state.flying and state.rules.stroke_count() == 1 and state.trajectory.elapsed == 4 and _game.hole_tick == tick + 4, "ready bot shoots on next step and advances at most4x")
	for seed_value: int in [71, 913, 2026]:
		var reference := _coordination_run(human, bot, seed_value, false)
		var fast := _coordination_run(human, bot, seed_value, true)
		_check(reference["summary"] == fast["summary"] and reference["position"] == fast["position"] and reference["tick"] == fast["tick"], "same-seed 1x and4x preserve strokes/points/landing/deadline")
		_check(fast["calls"] <= ceili(float(reference["calls"]) / 4.0), "speed changes scheduling, not fixed-step size")
	_game._play_process(RSGolfGame.CARD_SECONDS * 0.5)
	_check(_game.hole_index == 0 and _game.card_elapsed == RSGolfGame.CARD_SECONDS * 0.5, "scorecard wall time is not accelerated")
	_game._play_process(RSGolfGame.CARD_SECONDS * 0.5)
	_check(_game.hole_index == 1 and _game.hole_tick == 0 and _game._accumulator == 0.0 and _game._simulation_speed() == 1.0, "new hole clears speed transition and accumulated time")
	for left: int in [2, 3]:
		_coordination_setup(human, bot, 71)
		bot.fake = false  # Hold this READY player without bot input until the final two ticks.
		_game._play_process(float(RSGolfRules.HOLE_TICKS - 3) * RSGolfGame.STEP)
		bot.fake = true
		state = bot.data as RSGolfState
		_prepare_contact(state, left)
		_game._play_process(RSGolfGame.STEP)
		var row: Dictionary = state.rules.summary()["holes"][0]
		_check(state.done and row["status"] == (RSGolfRules.Status.HOLED if left == 2 else RSGolfRules.Status.CAPPED), "4x contact at deadline wins; a later contact cannot score")
		_check(_game.hole_tick == RSGolfRules.HOLE_TICKS and _game._accumulator == 0.0 and _game.card_elapsed == 0.0, "4x gives no extra match time or future-hole debt")
	if _game.players.has(extra_id):
		_game._remove_player(extra_id)
	for p: RSPartyGame.Player in _game.players.values():
		p.fake = true


func _deadline_checks(p: RSPartyGame.Player) -> void:
	_game.phase = RSPartyGame.Phase.PLAY
	for other: RSPartyGame.Player in _game.players.values():
		other.fake = false
	for left: int in [3, 1, 2]:
		_game._round_started(_game.ordered())
		_game._play_process(float(RSGolfRules.HOLE_TICKS - 3) * RSGolfGame.STEP)
		var state := p.data as RSGolfState
		_prepare_contact(state, left + 1)
		_game._play_process(RSGolfGame.STEP)
		_game._play_process(4.0 * RSGolfGame.STEP)
		var row: Dictionary = state.rules.summary()["holes"][0]
		_check(state.done and row["status"] == (RSGolfRules.Status.CAPPED if left > 2 else RSGolfRules.Status.HOLED), "cross-frame deadline contacts before/at/after")
		var expected_tick := RSGolfRules.HOLE_TICKS - int(left == 1 and _game.players.size() == 1)
		_check(_game.hole_tick == expected_tick and _game.card_elapsed == 0.0 and _game._accumulator == 0.0, "completion consumes no future hole time")
	for other: RSPartyGame.Player in _game.players.values():
		other.fake = true


func _chunk_checks(p: RSPartyGame.Player) -> void:
	_game.phase = RSPartyGame.Phase.PLAY
	for other: RSPartyGame.Player in _game.players.values():
		other.fake = false
	var reference := Vector3.ZERO
	for fps: int in [30, 60, 144, 1]:
		_game._round_started(_game.ordered())
		var state := p.data as RSGolfState
		state.arm(0)
		state.request(0)
		for frame in range(fps * 2):
			_game._play_process(1.0 / fps)
		if fps == 30:
			reference = state.position
		_check(_game.hole_tick == 240 and state.rules.tick == 240 and state.position.is_equal_approx(reference), "frame chunks and long backlog preserve every rule step")
	_game._round_started(_game.ordered())
	_game._play_process(RSGolfGame.STEP * 0.5)
	var debt := _game._accumulator
	_game.open_pause()
	_game._play_process(10.0)
	_check(_game._accumulator == debt and _game.hole_tick == 0, "paused calls do not accumulate time")
	_game.ui.pause.close()
	_game._play_process(RSGolfGame.STEP * 0.5)
	_check(_game.hole_tick == 1, "pause preserves preexisting fractional step")
	for other: RSPartyGame.Player in _game.players.values():
		other.fake = true
