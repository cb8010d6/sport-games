class_name RSGolfGame
extends RSPartyGame
## Simultaneous golf with independent physical balls, cameras and gesture state per player.

const BALL_RADIUS := RSGolfBall.RADIUS  ## physical radius, m; presentation has a separate pixel floor
const BOT_FINISH_SPEED := 4.0  ## maximum presentation speed after every human has finished
const CARD_SECONDS := 6.0 ## maximum scorecard hold, seconds
const CARD_MINIMUM := 2.0
const FIRST_INTRO := 4.0
const NEXT_INTRO := 2.0
const AIM_RATE := deg_to_rad(20.0) ## maximum radians per second for full aim
const PUTT_AIM_RATE := deg_to_rad(12.0)
const AIM_DEADZONE := deg_to_rad(6.5)
const AIM_LOWER_HOLD := 0.10 ## s at a deliberate forward tilt before steering
const ADDRESS_PITCH := deg_to_rad(-35.0) ## beyond the full travel of the aim stick
const AIM_BLEND := 15.0 ## smoothing rate, 1/s
const AIM_DISTANCE_RATE := 12.0 ## m/s
const PUTT_DISTANCE_RATE := 2.5 ## m/s
const GUIDE_AIM_TRAVEL := deg_to_rad(0.7)
const NOTICE_TICKS := 4 * RSGolfRules.HZ
const STEP := 1.0 / RSGolfRules.HZ  ## effective play seconds
const TICK_EPS := 1e-10  ## seconds; floating-point comparison tolerance, debt is retained
const PODIUM_STEPS := [[0.0, 0.74], [-1.55, 0.50], [1.55, 0.31]]
const PODIUM_ENTRY := 1.6 ## seconds
const FACE_OFFSET := 0.67 ## metres between the player's stance and the ball
const FOLLOW_SECONDS := 0.52
const IDLE_POSE_HZ := 30.0

var course: RSGolfCourse
var hole_index := 0
var hole_tick := 0
var hole_elapsed: float:
	get:
		return float(hole_tick) / RSGolfRules.HZ
var card_elapsed := -1.0
var intro_elapsed := -1.0
var _card_confirmed: Dictionary = {}
var _scorecard: Array[Dictionary] = []
var _world: Node3D
var _pars := PackedInt32Array()
var _round_players: Array = []
var _accumulator := 0.0
var _pose_clock := 0.0 ## unaccelerated presentation seconds, frozen while paused
var physics_world: RSGolfWorld
var _aim_support := RSGolfWorldHit.new()
var _audio: RSGolfAudio
var _podium: RSPodium
var _podium_order: Array = []
var _podium_at := 0.0
var _replay_at := 0.0
var _replay_end := 0.0
var _podium_on := false
var _think_ticks := 180


func _game_name() -> String:
	return tr("高尔夫")


func _oled_name() -> String:
	return "GOLF"


func _how_to_play() -> String:
	return tr("倾斜瞄准，A 选杆，C 切换打法。摆好击球姿势点按 B，后摆，再挥回球位击球。三洞一局，每洞 150 秒，全员完成后换洞。")


func can_record(p: Player) -> bool:
	return RSCatalog.module(game_id()) != null and super.can_record(p)


func _maps() -> Array:
	return RSGolfCourse.MAPS


func _map_info(_i: int) -> String:
	return tr("3 洞 · 标准杆 12")


func _setup_world() -> void:
	_audio = RSGolfAudio.new()
	add_child(_audio)
	lobby_cam.far = 1800.0
	ControllerHub.controller_disconnected.connect(_on_controller_disconnected)
	ControllerHub.controller_connected.connect(_on_controller_connected)
	ControllerHub.roster_changed.connect(_cancel_disconnected_inputs)
	ControllerHub.samples_received.connect(_on_samples_received)


func _load_map(index: int) -> void:
	_audio.stop()
	if is_instance_valid(_world):
		remove_child(_world)
		_world.queue_free()
	_world = Node3D.new()
	add_child(_world)
	course = RSGolfCourse.new(index)
	_world.add_child(course)
	var sun := course.setup_environment(_world)
	RSSettings.sun_shadows(sun)
	_pars.clear()
	for data: Dictionary in course.holes:
		_pars.append(int(data["par"]))
	_prepare_first_hole()
	_podium = RSPodium.new()
	_world.add_child(_podium)
	_podium.configure(PODIUM_STEPS, Vector2(1.24, 1.2), Vector3(2.9, 0.0, 0.2), 1.45, font, 0.08)
	_lobby_camera()
	for p: Player in players.values():
		_state(p).reset(_pars, p.c.player)
		_place(p)


func _prepare_first_hole() -> void:
	hole_index = 0
	hole_tick = 0
	_accumulator = 0.0
	_pose_clock = 0.0
	_reset_presentation()
	_configure_physics()


func _player_added(p: Player) -> void:
	var state := RSGolfState.new()
	p.data = state
	state.reset(_pars, p.c.player)
	state.stick.deadzone = AIM_DEADZONE
	state.stick.max_roll = deg_to_rad(35.0)
	state.stick.max_pitch = deg_to_rad(30.0)
	state.visual = RSGolfState.Visual.new(self, color_of(p), 1 << p.c.player)
	state.camera.create_line(self, 1 << p.c.player, color_of(p))
	state.ball = state.visual.ball
	state.rig = RSGolferRig.new()
	state.rig.avatar = avatar_of(p)
	state.rig.tint = color_of(p)
	add_child(state.rig)
	state.rig.set_layers(1 << p.c.player)
	_place(p)


func _player_removed(p: Player) -> void:
	_round_players.erase(p)
	_state(p).visual.release()
	_state(p).camera.release()
	_state(p).rig.queue_free()
	p.data = null


func _round_started(_ordered: Array) -> void:
	if not benchmark_mode:
		_audio.begin(str(course.map["ambience"]))
	_prepare_first_hole()
	_round_players = ordered()
	_reset_results()
	_think_ticks = roundi(RSGolfBot.think_seconds(bot_error()) * RSGolfRules.HZ)
	results_delay = 0.0
	ui.results_on_right(false)
	for p: Player in players.values():
		_state(p).reset(_pars, p.c.player)
		_state(p).bot.reset(20261207 + map_index * 701 + p.c.player * 997)
		_place(p)


func _place(p: Player) -> void:
	if not _state(p).start_hole(hole_index, course.tee_pos(hole_index), physics_world):
		push_error("RSGolfGame: invalid hole transition")
		return
	_state(p).visual.reset()
	_state(p).camera.reset()
	_state(p).ball.show()
	_state(p).rig.set_layers(1 << p.c.player)
	_state(p).stance = _state(p).position
	_prepare_aim(p)
	_sync_ball(p)
	_send_status(p)


func _reset_presentation() -> void:
	card_elapsed = -1.0
	intro_elapsed = -1.0
	_card_confirmed.clear()
	_scorecard.clear()


func _countdown_time() -> float:
	return FIRST_INTRO + COUNTDOWN_TIME


func _countdown_process(_delta: float) -> void:
	_flyover(phase_time, FIRST_INTRO)


func _flyover(elapsed: float, duration: float) -> void:
	var tee := course.tee_pos(hole_index)
	var pin := course.pin_pos(hole_index)
	for p: Player in _round_players:
		var state := _state(p)
		state.camera.flyover(p.cam, course.surface, tee, pin, state.heading, elapsed, duration)
		state.visual.update(state.position, state.motion.mode, state.done, p.cam, course.surface, 0.0)


func _next_hole() -> void:
	hole_index += 1
	hole_tick = 0
	_accumulator = 0.0
	card_elapsed = -1.0
	intro_elapsed = 0.0
	_card_confirmed.clear()
	_configure_physics()
	for p: Player in _round_players:
		_place(p)
	_flyover(0.0, NEXT_INTRO)


func _all_confirmed() -> bool:
	var has_human := false
	for p: Player in _round_players:
		if not p.fake:
			has_human = true
			if not p.c.connected or not _card_confirmed.has(p.c.id):
				return false
	return has_human


func _play_process(delta: float) -> void:
	if not is_finite(delta) or delta < 0.0 or not is_finite(_accumulator + delta):
		push_error("RSGolfGame: delta must be finite and nonnegative")
		return
	if phase != Phase.PLAY or get_tree().paused:
		return
	_pose_clock += delta
	if card_elapsed >= 0.0:
		card_elapsed += delta
		if card_elapsed >= CARD_SECONDS or (card_elapsed >= CARD_MINIMUM and _all_confirmed()):
			_next_hole()
		else:
			for p: Player in _round_players:
				_sync_ball(p, delta)
		return
	if intro_elapsed >= 0.0:
		intro_elapsed += delta
		_flyover(intro_elapsed, NEXT_INTRO)
		if intro_elapsed >= NEXT_INTRO:
			intro_elapsed = -1.0
		return
	for p: Player in _round_players:
		if not p.fake and p.c.connected:
			_advance_input(p, delta)
	var elapsed := delta * _simulation_speed()
	if not is_finite(_accumulator + elapsed):
		push_error("RSGolfGame: delta must be finite and nonnegative")
		return
	_accumulator += elapsed
	while _accumulator + TICK_EPS >= STEP:
		_accumulator -= STEP
		_play_tick()
		if phase != Phase.PLAY or card_elapsed >= 0.0:
			_accumulator = 0.0  # A phase boundary never donates leftover time to a new hole.
			break
	for p: Player in _round_players:
		_sync_ball(p, delta)


func _play_tick() -> void:
	var next_tick := hole_tick + 1
	var complete := not _round_players.is_empty()
	var just_holed := false
	var skip_bot_wait := _humans_finished()
	var planning := 0
	for p: Player in _round_players:
		var state := _state(p)
		var bot_due := p.fake and state.rules.ready() and (skip_bot_wait or state.bot_ticks + 1 >= _think_ticks)
		if state.requested or bot_due or (state.flying and state.trajectory != null and state.trajectory.length < 0):
			planning += 1
	var budget := floori(float(RSGolfTrajectory.TICK_BUDGET_USEC) / maxi(1, planning))
	for p: Player in _round_players:
		var state := _state(p)
		state.planning_budget = budget
		var was_ready := state.rules.ready()
		var was_done := state.done
		if not p.c.connected:
			state.cancel_input()
		elif p.fake and state.rules.ready():
			state.bot_ticks += 1
			if skip_bot_wait or state.bot_ticks >= _think_ticks:
				state.arm(hole_tick)
				state.request(hole_tick)
		if state.requested:
			_shoot(p)
		var previous_age := state.motion.age_ticks
		state.advance_tick(next_tick)
		state.present_landing(not benchmark_mode)
		if not benchmark_mode:
			if not state.events.is_empty() and state.events[0].kind == RSGolfRules.Outcome.WATER:
				_audio.splash()
			elif previous_age < state.motion.first_ground_tick and state.motion.first_ground_tick <= state.motion.age_ticks:
				_audio.land()
		state.rules.resolve_tick(next_tick, state.events)
		var missed := false
		if not state.events.is_empty():
			match state.events[0].kind:
				RSGolfRules.Outcome.WATER:
					missed = true
					_notice(state, tr("落水：罚 1 杆"))
				RSGolfRules.Outcome.OB:
					missed = true
					_notice(state, tr("出界：罚 1 杆，原位重打"))
		_capture_replay(state, next_tick)
		state.after_tick()
		if not was_ready and state.rules.ready():
			_prepare_aim(p)
			_send_status(p)
		if not was_done and state.done and state.motion.mode == RSGolfBall.Mode.HOLED:
			just_holed = true
			state.start_reaction(RSGolferRig.Move.CELEBRATE, _pose_clock)
			_hole_popup(p)
		elif missed or (not was_done and state.done):
			state.start_reaction(RSGolferRig.Move.DISAPPOINTED, _pose_clock)
		p.score = state.rules.score()
		complete = complete and state.done
	hole_tick = next_tick
	if complete:
		if hole_index == course.hole_count() - 1:
			_replay_at = RSGolfCamera.CUP_SECONDS if just_holed else 0.0
			finish_round()
		else:
			_collect_scorecard()
			card_elapsed = 0.0


func _humans_finished() -> bool:
	var found := false
	for p: Player in _round_players:
		if not p.fake:
			found = true
			if not _state(p).done:
				return false
	return found  # Pure demo has no human finish transition and keeps the benchmark cadence.


func _simulation_speed() -> float:
	return BOT_FINISH_SPEED if _humans_finished() else 1.0


func _player_button(p: Player, button: int, pressed: bool) -> void:
	if phase != Phase.PLAY or get_tree().paused or intro_elapsed >= 0.0 or p.fake or not p.c.connected:
		return
	if card_elapsed >= 0.0:
		if card_elapsed >= CARD_MINIMUM and button == RSController.BTN_A and pressed:
			_card_confirmed[p.c.id] = true
		return
	var state := _state(p)
	if button == RSController.BTN_C and pressed and state.armed:
		_cancel_player_input(p)
		_send_status(p)
		return
	if not state.rules.ready() or state.requested:
		return
	if button == RSController.BTN_A and pressed and not state.armed and state.stroke_mode == RSGolfShot.Mode.FULL:
		state.club = (state.club + 1) % RSGolfShot.FULL_REACHES.size()
		state.target_distance = _reach(state)
	elif button == RSController.BTN_C and pressed:
		_cycle_mode(state)
	elif button == RSController.BTN_B:
		if pressed and not state.armed:
			# An explicit tap can capture the next grip while automatic aiming is settling.
			if state.aim_quiet >= RSGolfSwing.MAX_SILENCE:
				_notice(state, RSGolfHud.failure_text(RSGolfSwing.Failure.STALE))
				return
			if state.guide == RSGolfState.Guide.AIM:
				state.guide = RSGolfState.Guide.SWING
			state.notice = ""
			state.clear_reaction()
			state.arm(hole_tick)
			_move_rig(p)
			state.rig.fit_at_address(state.position, state.stroke_mode == RSGolfShot.Mode.PUTT, p.c.left_handed())
			state.swing.begin(p.c, state.stroke_mode == RSGolfShot.Mode.PUTT)
			_consume_swing(state)
	_send_status(p)


func _on_samples_received(controller: RSController, count: int) -> void:
	if phase != Phase.PLAY or get_tree().paused or card_elapsed >= 0.0 or intro_elapsed >= 0.0:
		return
	var p: Player = players.get(controller.id)
	if p == null or p.fake or not controller.connected:
		return
	var state := _state(p)
	state.aim_quiet = 0.0
	if state.armed:
		state.swing.feed(controller, count)
		_consume_swing(state)
		if not state.armed:
			_send_status(p)
	elif state.rules.ready() and not state.requested:
		state.observe_aim(controller, count)


func _consume_swing(state: RSGolfState) -> void:
	if state.swing.active():
		return
	if state.swing.output.x > 0.0:
		state.human_shot = state.swing.output
		state.request(hole_tick)
	else:
		_notice(state, RSGolfHud.failure_text(state.swing.failure))
		state.cancel_input()
		state.wait_for_neutral()


func _advance_input(p: Player, delta: float) -> void:
	var state := _state(p)
	state.aim_quiet += delta
	if state.armed:
		state.swing.advance(delta)
		_consume_swing(state)
		if not state.armed:
			_send_status(p)
	elif not state.requested and state.rules.ready() and not state.aim_waiting and state.aim_quiet < RSGolfSwing.MAX_SILENCE:
		var pose := p.c.motion_orientation()
		var axes := state.stick.stick(pose)
		# Passing through forward tilt on the way down to address must not move the target.
		if axes.y < 0.0 and (state.aim_still < AIM_LOWER_HOLD or state.stick.tilt(pose).y <= ADDRESS_PITCH):
			state.filtered_axes = Vector2.ZERO
			return
		state.filtered_axes = state.filtered_axes.lerp(axes, 1.0 - exp(-delta * AIM_BLEND))
		if is_zero_approx(axes.x):
			state.filtered_axes.x = 0.0
		if is_zero_approx(axes.y):
			state.filtered_axes.y = 0.0
		var putting := state.stroke_mode == RSGolfShot.Mode.PUTT
		var fine := state.filtered_axes * state.filtered_axes.abs()
		var yaw := -fine.x * (PUTT_AIM_RATE if putting else AIM_RATE) * delta
		var shift := -fine.y * (PUTT_DISTANCE_RATE if putting else AIM_DISTANCE_RATE) * delta
		if yaw != 0.0:
			state.heading = state.heading.rotated(Vector3.UP, yaw).normalized()
		state.target_distance = clampf(state.target_distance + shift, 0.25, _reach(state))
		if state.guide == RSGolfState.Guide.AIM:
			state.guide_progress += absf(yaw) + absf(shift) * GUIDE_AIM_TRAVEL
			if state.guide_progress >= GUIDE_AIM_TRAVEL:
				state.guide = RSGolfState.Guide.SWING


func _prepare_aim(p: Player) -> void:
	var state := _state(p)
	var lie := course.lie_at(state.position)
	state.stroke_mode = RSGolfShot.Mode.FULL
	if lie == RSGolfCourse.Lie.GREEN:
		state.stroke_mode = RSGolfShot.Mode.PUTT
		_lie_notice(state, tr("上果岭了。轻挥推杆，先看滚动路线。"))
	elif lie == RSGolfCourse.Lie.BUNKER:
		state.stroke_mode = RSGolfShot.Mode.CHIP
		_lie_notice(state, tr("球在沙坑。已切到切杆，挥动将球打出。"))
	var distance := _flat(course.pin_pos(hole_index) - state.position).length()
	state.club = 0
	for club in range(RSGolfShot.FULL_REACHES.size() - 1, -1, -1):
		if distance <= RSGolfShot.FULL_REACHES[club]:
			state.club = club
			break
	var aim := _flat(course.aim_point(hole_index, state.position, _reach(state)) - state.position)
	state.target_distance = clampf(aim.length(), 0.25, _reach(state))
	state.heading = aim.normalized() if aim.length_squared() > 0.001 else course.tee_dir(hole_index)
	state.capture_aim(p.c)
	state.aim_preview.invalidate()


func _cycle_mode(state: RSGolfState) -> void:
	match state.stroke_mode:
		RSGolfShot.Mode.FULL:
			state.stroke_mode = RSGolfShot.Mode.CHIP
		RSGolfShot.Mode.CHIP:
			state.stroke_mode = RSGolfShot.Mode.PUTT if RSGolfShot.is_puttable(course.lie_at(state.position)) else RSGolfShot.Mode.FULL
		RSGolfShot.Mode.PUTT:
			state.stroke_mode = RSGolfShot.Mode.FULL
	state.target_distance = clampf(_flat(course.pin_pos(hole_index) - state.position).length(), 0.25, _reach(state))
	if state.stroke_mode == RSGolfShot.Mode.PUTT:
		_notice(state, tr("推杆：轻挥控制短距离。"))


static func _flat(vector: Vector3) -> Vector3:
	return Vector3(vector.x, 0.0, vector.z)


static func _reach(state: RSGolfState) -> float:
	match state.stroke_mode:
		RSGolfShot.Mode.PUTT:
			return RSGolfShot.PUTT_REACH
		RSGolfShot.Mode.CHIP:
			return RSGolfShot.CHIP_REACH
	return RSGolfShot.FULL_REACHES[state.club]


func _shoot(p: Player) -> void:
	var state := _state(p)
	var reach: float = RSGolfState.REACHES[state.reach_index]
	var target := course.aim_point(hole_index, state.position, reach)
	var manual := state.human_shot.x > 0.0
	var lie := course.lie_at(state.position)
	var putting := state.stroke_mode == RSGolfShot.Mode.PUTT if manual else (
		(RSGolfShot.is_puttable(lie) or lie == RSGolfCourse.Lie.TEE)
		and _flat(target - state.position).length() <= RSGolfShot.PUTT_REACH)
	if manual:
		target = RSGolfShot.manual_target(physics_world, state.position, state.heading,
			state.target_distance, state.human_shot, _aim_support)
	elif p.fake:
		var normal := course.surface.geometric_normal_at(state.position.x, state.position.z)
		var adjusted := state.bot.adjust_target(state.position, target, physics_world.wind,
			normal, putting, bot_error(), bot_ability())
		if physics_world.support(adjusted, BALL_RADIUS, _aim_support):
			target = adjusted
	if not manual:
		if not physics_world.support(target, BALL_RADIUS, _aim_support):
			state.cancel_input()
			return
		target = _aim_support.centre
	var start := state.position
	if state.launch(target, p.fake and putting):
		state.clear_reaction()
		var aim := _flat(target - start)
		if aim.length_squared() > 0.001:
			state.heading = aim.normalized()
		state.stance = start
		state.putting_stroke = putting
		state.follow_start = maxf(0.0, state.swing.pose_arc) if manual else 0.0
		state.guide = RSGolfState.Guide.DONE
		_move_rig(p)
		state.rig.fit_at_address(start, putting, p.c.left_handed())
		state.rig.track_stroke(state.follow_start, true, putting, p.c.left_handed())
		state.replay.begin(start, state.heading, state.rules.stroke_count(), lie == RSGolfCourse.Lie.TEE, putting)
		state.replay.capture(hole_elapsed, start, state.motion.mode, state.rig, true)
		if not benchmark_mode:
			_audio.shot(putting)
		_send_status(p)
	elif manual and state.rules.ready():
		state.wait_for_neutral()
		_notice(state, RSGolfHud.failure_text(RSGolfSwing.Failure.NO_TARGET))


func _capture_replay(state: RSGolfState, next_tick: int) -> void:
	if not state.replay.recording():
		return
	var outcome := state.motion.outcome
	var time := float(next_tick) / RSGolfRules.HZ
	var mode := state.trajectory.current_mode() if state.trajectory != null else state.motion.mode
	state.replay.capture(time, state.position, mode, state.rig, outcome >= 0)
	if outcome == RSGolfRules.Outcome.HOLED or outcome == RSGolfRules.Outcome.REST:
		state.replay.finish(state.position, outcome == RSGolfRules.Outcome.HOLED)
	elif outcome >= 0 or state.done:
		state.replay.discard()


func _move_rig(p: Player) -> void:
	var state := _state(p)
	var side := -1.0 if p.c.left_handed() else 1.0
	var toward_ball := state.heading.cross(Vector3.UP) * side
	var at := state.stance - toward_ball * FACE_OFFSET
	if course.surface.contains_xz(at.x, at.z):
		at.y = course.surface.height_at(at.x, at.z)
	state.rig.global_transform = Transform3D(Basis.looking_at(toward_ball), at)


func _pose_rig(p: Player) -> void:
	var state := _state(p)
	var move := RSGolferRig.Move.WAIT
	var idle_clock := floorf(_pose_clock * IDLE_POSE_HZ) / IDLE_POSE_HZ
	var progress := fposmod(idle_clock / RSGolferRig.IDLE_SECONDS + float(p.slot) * 0.17, 1.0)
	var reaction := state.reaction_progress(_pose_clock)
	if reaction < 1.0 and not state.armed and not state.requested:
		move = state.reaction_move
		progress = reaction
	elif state.flying and state.motion.age_ticks <= FOLLOW_SECONDS * RSGolfRules.HZ:
		progress = lerpf(state.follow_start, 1.0, float(state.motion.age_ticks) / (FOLLOW_SECONDS * RSGolfRules.HZ))
		move = RSGolferRig.Move.PUTT if state.putting_stroke else RSGolferRig.Move.FOLLOW_THROUGH
		if state.putting_stroke:
			progress = 0.5 + progress * 0.5
	elif state.rules.ready():
		state.stance = state.position
		if state.armed or state.requested or state.stroke_mode == RSGolfShot.Mode.PUTT:
			_move_rig(p)
			state.rig.track_stroke(state.swing.pose_arc if state.armed or state.requested else 0.0,
				state.swing.delivering, state.stroke_mode == RSGolfShot.Mode.PUTT, p.c.left_handed())
			return
		move = RSGolferRig.Move.ADDRESS
	_move_rig(p)
	state.rig.pose(move, progress, p.c.left_handed())


func _sync_ball(p: Player, delta := 0.0) -> void:
	var state := _state(p)
	var at := state.render_position(_accumulator / STEP)
	state.camera.update(p.cam, course.surface, at, state.heading, state.motion,
		state.stroke_mode == RSGolfShot.Mode.PUTT, delta, state.rig.global_position,
		state.trajectory, _accumulator / STEP)
	if phase == Phase.PLAY and card_elapsed < 0.0 and intro_elapsed < 0.0 and not p.fake and state.rules.ready():
		var swing := state.swing.prediction() if state.armed else Vector3.ZERO
		var estimate := swing if swing.x > 0.0 else Vector3.RIGHT
		state.aim_preview.refresh(physics_world, at, state.heading, state.target_distance,
			estimate, state.club, state.stroke_mode, delta)
		state.camera.show_aim(state.aim_preview)
	else:
		state.camera.hide_aim()
	state.visual.update(at, state.motion.mode, state.done, p.cam, course.surface, delta)
	_pose_rig(p)


func _configure_physics() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261024 + course.map_index * 31 + hole_index * 997
	var angle := rng.randf_range(0.0, TAU)
	var speeds: Array = course.map["wind"]
	var speed := rng.randf_range(float(speeds[0]), float(speeds[1]))
	var direction := Vector3(cos(angle), 0.0, sin(angle))
	physics_world = RSGolfWorld.new()
	if not physics_world.configure(course.surface, course.bounds, course.water_levels, course.trees, course.pin_pos(hole_index), course.sea_level if course.sea_level > -100.0 else -INF, course.lie_at, direction * speed):
		push_error("RSGolfGame: invalid physical world")
	course.set_wind(direction, speed)


func _send_status(p: Player) -> void:
	var state := _state(p)
	send_ui(p, {"title": "GOLF", "main": "H%d / 3" % (hole_index + 1),
		"sub": "%d M | %d SHOTS" % [state.target_distance, state.rules.stroke_count()],
		"legends": ["CLUB", "ARM", "CANCEL" if state.armed else "MODE", null]})


func _player_recentered(p: Player) -> void:
	var state := _state(p)
	state.cancel_input()
	state.capture_aim(p.c)
	if phase == Phase.PLAY and course != null and state.rules.ready():
		var flag := _flat(course.pin_pos(hole_index) - state.position)
		if flag.length_squared() > 0.001:
			state.heading = flag.normalized()
		state.aim_preview.invalidate()
		if state.guide == RSGolfState.Guide.AIM:
			state.guide = RSGolfState.Guide.SWING
		_notice(state, tr("已对准旗杆"))


func _player_cancel_hold(p: Player, button: int) -> void:
	if button == RSController.BTN_B:
		_cancel_player_input(p)


func _on_controller_disconnected(controller: RSController) -> void:
	var p: Player = players.get(controller.id)
	if p != null:
		_cancel_player_input(p)
		_state(p).wait_for_neutral()


func _on_controller_connected(controller: RSController) -> void:
	var p: Player = players.get(controller.id)
	if p != null:
		var state := _state(p)
		state.wait_for_neutral()
		state.aim_quiet = RSGolfSwing.MAX_SILENCE


func _cancel_player_input(p: Player) -> void:
	var state := _state(p)
	if state.armed or state.requested:
		_notice(state, RSGolfHud.failure_text(RSGolfSwing.Failure.CANCELLED))
		state.wait_for_neutral()
	state.cancel_input()


func _notice(state: RSGolfState, label: String) -> void:
	state.notice = label
	state.notice_until = hole_tick + NOTICE_TICKS


func _lie_notice(state: RSGolfState, label: String) -> void:
	if state.notice.is_empty() or state.notice_until <= hole_tick:
		_notice(state, label)


func _cancel_disconnected_inputs() -> void:
	for p: Player in players.values():
		if not p.c.connected:
			_cancel_player_input(p)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PAUSED:
		for p: Player in players.values():
			_cancel_player_input(p)


func _result_detail(p: Player) -> String:
	var summary := _state(p).rules.summary()
	var relative := "E" if summary["relative"] == 0 else "%+d" % summary["relative"]
	var holes := PackedStringArray()
	for row: Dictionary in summary["holes"]:
		holes.append("%d/%d" % [row["strokes"], row["points"]])
	return tr("%d 杆（%s）· %d 洞封顶 · 各洞 %s（杆/分）") % [summary["strokes"], relative, summary["capped"], ", ".join(holes)]


func _hole_popup(p: Player) -> void:
	var state := _state(p)
	var relative := state.rules.stroke_count() - _pars[hole_index]
	if not benchmark_mode:
		_audio.cup(relative < 0)
	if state.rules.stroke_count() == 1:
		p.popup(tr("一杆进洞！"), RSUi.ACCENT)
	elif relative == -1:
		p.popup(tr("小鸟球！"), RSUi.GOOD)
	else:
		p.popup(tr("进洞！"), RSUi.TEXT)


func _collect_scorecard() -> void:
	_scorecard.clear()
	for p: Player in _round_players:
		var entry := _state(p).rules.summary()
		entry["slot"] = p.c.player
		entry["color"] = color_of(p)
		_scorecard.append(entry)


func go_menu() -> void:
	_audio.stop()
	super.go_menu()


func finish_round() -> void:
	if _result_committed:
		return
	_audio.stop()
	_collect_scorecard()
	ui.results_on_right(true)
	var longest := 0.0
	for p: Player in _round_players:
		longest = maxf(longest, _state(p).replay.prepare())
	_replay_end = _replay_at + longest
	_podium_at = _replay_at + RSReplay.lead_out(longest, RSGolfReplay.PLAY_SECONDS)
	_podium_on = false
	results_delay = _podium_at + PODIUM_ENTRY
	super.finish_round()


func _reset_results() -> void:
	_podium_order.clear()
	_replay_at = 0.0
	_replay_end = 0.0
	_podium_at = 0.0
	_podium_on = false
	if is_instance_valid(_podium):
		_podium.reset()


func _lobby_camera() -> void:
	var tee := course.tee_pos(0)
	lobby_cam.position = tee + Vector3(35.0, 38.0, 45.0)
	lobby_cam.look_at(tee + course.tee_dir(0) * 65.0)
	lobby_cam.fov = 55.0


func _to_lobby() -> void:
	_audio.stop()
	_reset_results()
	_round_players.clear()
	_prepare_first_hole()
	_lobby_camera()
	for p: Player in players.values():
		_state(p).reset(_pars, p.c.player)
		_place(p)
	super._to_lobby()


func _results_process(delta: float) -> void:
	if get_tree().paused:
		return
	if phase_time < _replay_at:
		_pose_clock += delta
		for p: Player in _round_players:
			_sync_ball(p, delta)
	elif phase_time < _podium_at:
		for p: Player in _round_players:
			_play_replay(p, delta)
	else:
		if not _podium_on:
			_start_podium()
		_pose_podium()


func _play_replay(p: Player, delta: float) -> void:
	var state := _state(p)
	state.visual.clear_landing()
	var tape := state.replay
	if not tape.player.sample(minf(phase_time, _replay_end) - _replay_at, RSGolfReplay.SPEED):
		return
	var at := tape.draw_pose(state.rig)
	var eye := at - tape.direction * 3.5 + tape.direction.cross(Vector3.UP) * 2.5 + Vector3.UP * 1.9
	if course.surface.contains_xz(eye.x, eye.z):
		eye.y = maxf(eye.y, course.surface.height_at(eye.x, eye.z) + 0.55)
	p.cam.global_position = eye
	p.cam.look_at(at)
	var mode: RSGolfBall.Mode = tape.player.a["mode"]
	state.visual.update(at, mode, false, p.cam, course.surface, delta)


func _start_podium() -> void:
	_podium_on = true
	for p: Player in _round_players:
		var state := _state(p)
		state.visual.reset()
		state.ball.hide()
	_podium_order = ranked_players()
	var scores := PackedInt64Array()
	for p: Player in _podium_order:
		scores.append(p.score)
	_podium.present(scores)
	var away := course.tee_dir(hole_index).cross(Vector3.UP)
	var at := course.place_results_podium(_podium, course.pin_pos(hole_index) + away * 6.5, scores.size())
	views.hide()
	lobby_cam.current = true
	lobby_cam.fov = 43.0
	lobby_cam.global_position = at + Vector3(0.0, 2.6, 8.0)
	lobby_cam.look_at(at + Vector3.UP * 1.15)
	_podium.fit_left(lobby_cam)
	for i in _podium_order.size():
		var p: Player = _podium_order[i]
		var rig := _state(p).rig
		rig.global_position = _podium.spot(i)
		rig.look_at(Vector3(lobby_cam.global_position.x, rig.global_position.y, lobby_cam.global_position.z))
		rig.set_layers(1)


func _pose_podium() -> void:
	var progress := clampf((phase_time - _podium_at) / PODIUM_ENTRY, 0.0, 1.0)
	for i in _podium_order.size():
		var p: Player = _podium_order[i]
		var state := _state(p)
		var move := RSGolferRig.Move.CELEBRATE if _podium.rank(i) == 1 else RSGolferRig.Move.WAIT
		if move == RSGolferRig.Move.WAIT and state.reaction_move == RSGolferRig.Move.DISAPPOINTED and state.reaction_progress(_pose_clock) < 1.0:
			move = RSGolferRig.Move.DISAPPOINTED
		state.rig.pose(move, progress, p.c.left_handed())


func _draw_hud(h: PlayerHud, p: Player, k: float) -> void:
	if p.data == null:
		return
	var state := _state(p)
	if phase == Phase.RESULTS and phase_time >= _replay_at and phase_time < _replay_end:
		var label := ""
		match state.replay.kind:
			RSGolfReplayChoice.Kind.ACE:
				label = tr("一杆进洞回放")
			RSGolfReplayChoice.Kind.LONG_PUTT:
				label = tr("进洞推杆回放")
			RSGolfReplayChoice.Kind.DRIVE:
				label = tr("开球回放")
			RSGolfReplayChoice.Kind.FIRST_VALID:
				label = tr("最佳一杆回放")
		if not label.is_empty():
			draw_pill(h, label, Vector2(h.size.x * 0.5, 69.0 * k), 21.0 * k, RSUi.ACCENT)
		return
	if phase != Phase.PLAY or card_elapsed >= 0.0 or intro_elapsed >= 0.0:
		return
	if not p.fake and state.rules.ready() and not state.requested and state.stroke_mode != RSGolfShot.Mode.PUTT:
		state.camera.draw_landing_hint(h, p.cam, state.aim_preview.landing, state.position, course.pin_pos(hole_index))
	var shown := state.ball.position
	RSGolfHud.draw_player(self, h, state, hole_index, _pars[hole_index],
		_flat(course.pin_pos(hole_index) - shown).length(), course.lie_at(shown),
		physics_world.wind, p.cam, k, hole_tick, not p.fake)


func _draw_overlay(o: Overlay, k: float) -> void:
	if course == null:
		return
	if phase == Phase.COUNTDOWN or (phase == Phase.PLAY and intro_elapsed >= 0.0):
		var elapsed := phase_time if phase == Phase.COUNTDOWN else intro_elapsed
		var duration := FIRST_INTRO if phase == Phase.COUNTDOWN else NEXT_INTRO
		var alpha := RSIntro.fade(elapsed, duration)
		if alpha > 0.0:
			draw_title_card(o, tr("第 %d 洞 · 标准杆 %d") % [hole_index + 1, _pars[hole_index]],
				tr("%.0f 米") % course.hole_yards(hole_index), alpha, k)
	elif (phase == Phase.RESULTS and phase_time >= results_delay) or (
			phase == Phase.PLAY and card_elapsed >= RSGolfCamera.CUP_SECONDS):
		RSGolfHud.card(self, o, _scorecard, phase == Phase.RESULTS, card_elapsed >= CARD_MINIMUM and not demo, k)
	elif phase == Phase.PLAY and card_elapsed < 0.0:
		draw_clock(o, maxf(0.0, float(RSGolfRules.HOLE_TICKS) / RSGolfRules.HZ - hole_elapsed), k)


func _state(p: Player) -> RSGolfState:
	return p.data as RSGolfState
