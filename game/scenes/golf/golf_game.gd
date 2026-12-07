class_name RSGolfGame
extends RSPartyGame
## Simultaneous golf with independent physical balls, cameras and gesture state per player.

const BALL_RADIUS := RSGolfBall.RADIUS  ## physical radius, m; presentation has a separate pixel floor
const BOT_TICKS := 180    ## 1.5 effective play seconds before a bot shot
const BOT_FINISH_SPEED := 4.0  ## maximum presentation speed after every human has finished
const CARD_SECONDS := 6.0 ## maximum scorecard hold, seconds
const CARD_MINIMUM := 2.0
const FIRST_INTRO := 4.0
const NEXT_INTRO := 2.0
const AIM_RATE := PI / 6.0 ## maximum radians per second
const STEP := 1.0 / RSGolfRules.HZ  ## effective play seconds
const TICK_EPS := 1e-10  ## seconds; floating-point comparison tolerance, debt is retained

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
var physics_world: RSGolfWorld
var _aim_support := RSGolfWorldHit.new()
var _audio: RSGolfAudio


func _game_name() -> String:
	return tr("高尔夫")


func _oled_name() -> String:
	return "GOLF"


func _how_to_play() -> String:
	return tr("倾斜瞄准，A 选杆，C 切换打法。按住 B 挥动，松开击球。三洞一局，每洞 150 秒，全员完成后换洞。")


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
	hole_index = 0
	hole_tick = 0
	_accumulator = 0.0
	_reset_presentation()
	_configure_physics()
	var tee := course.tee_pos(0)
	lobby_cam.position = tee + Vector3(35.0, 38.0, 45.0)
	lobby_cam.look_at(tee + course.tee_dir(0) * 65.0)
	for p: Player in players.values():
		_state(p).reset(_pars, p.c.player)
		_place(p)


func _player_added(p: Player) -> void:
	var state := RSGolfState.new()
	p.data = state
	state.reset(_pars, p.c.player)
	state.visual = RSGolfState.Visual.new(self, color_of(p), 1 << p.c.player)
	state.camera.create_line(self, 1 << p.c.player, color_of(p))
	state.ball = state.visual.ball
	_place(p)


func _player_removed(p: Player) -> void:
	_round_players.erase(p)
	_state(p).visual.release()
	_state(p).camera.release()
	p.data = null


func _round_started(_ordered: Array) -> void:
	if not benchmark_mode:
		_audio.begin(str(course.map["ambience"]))
	hole_index = 0
	hole_tick = 0
	_accumulator = 0.0
	_round_players = ordered()
	_reset_presentation()
	results_delay = 0.0
	ui.results_on_right(false)
	_configure_physics()
	for p: Player in players.values():
		_state(p).reset(_pars, p.c.player)
		_place(p)


func _place(p: Player) -> void:
	if not _state(p).start_hole(hole_index, course.tee_pos(hole_index), physics_world):
		push_error("RSGolfGame: invalid hole transition")
		return
	_state(p).visual.reset()
	_state(p).camera.reset()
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
	for p: Player in _round_players:
		var state := _state(p)
		var was_ready := state.rules.ready()
		var was_done := state.done
		if not p.c.connected:
			state.cancel_input()
		elif p.fake and state.rules.ready():
			state.bot_ticks += 1
			if skip_bot_wait or state.bot_ticks >= BOT_TICKS:
				state.arm(hole_tick)
				state.request(hole_tick)
		if state.requested:
			_shoot(p)
		var motion_before := state.motion.mode
		state.advance_tick(next_tick)
		if not benchmark_mode:
			if not state.events.is_empty() and state.events[0].kind == RSGolfRules.Outcome.WATER:
				_audio.splash()
			elif motion_before == RSGolfBall.Mode.FLIGHT and state.motion.mode == RSGolfBall.Mode.ROLL:
				_audio.land()
		state.rules.resolve_tick(next_tick, state.events)
		state.after_tick()
		if not was_ready and state.rules.ready():
			_prepare_aim(p)
			_send_status(p)
		if not was_done and state.done and state.motion.mode == RSGolfBall.Mode.HOLED:
			just_holed = true
			_hole_popup(p)
		p.score = state.rules.score()
		complete = complete and state.done
	hole_tick = next_tick
	if complete:
		if hole_index == course.hole_count() - 1:
			results_delay = RSGolfCamera.CUP_SECONDS if just_holed else 0.0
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
		state.cancel_input()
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
			state.arm(hole_tick)
			state.swing.begin(p.c, state.stroke_mode == RSGolfShot.Mode.PUTT)
		elif not pressed and state.armed:
			state.swing.release(p.c)
			_consume_swing(state)
	_send_status(p)


func _on_samples_received(controller: RSController, count: int) -> void:
	if phase != Phase.PLAY or get_tree().paused or card_elapsed >= 0.0 or intro_elapsed >= 0.0:
		return
	var p: Player = players.get(controller.id)
	if p == null or p.fake or not controller.connected:
		return
	var state := _state(p)
	if state.armed:
		state.swing.feed(controller, count)
		_consume_swing(state)


func _consume_swing(state: RSGolfState) -> void:
	if state.swing.active():
		return
	if state.swing.output.x > 0.0:
		state.human_shot = state.swing.output
		state.request(hole_tick)
	else:
		state.cancel_input()


func _advance_input(p: Player, delta: float) -> void:
	var state := _state(p)
	if state.armed:
		state.swing.advance(delta)
		_consume_swing(state)
	elif not state.requested and state.rules.ready():
		var axes := state.stick.stick(p.c.motion_orientation())
		state.heading = state.heading.rotated(Vector3.UP, -axes.x * AIM_RATE * delta)
		var distance_rate := 5.0 if state.stroke_mode == RSGolfShot.Mode.PUTT else 20.0
		state.target_distance = clampf(state.target_distance - axes.y * distance_rate * delta, 0.25, _reach(state))


func _prepare_aim(p: Player) -> void:
	var state := _state(p)
	var lie := course.lie_at(state.position)
	state.stroke_mode = RSGolfShot.Mode.FULL
	if lie == RSGolfCourse.Lie.GREEN:
		state.stroke_mode = RSGolfShot.Mode.PUTT
	elif lie == RSGolfCourse.Lie.BUNKER:
		state.stroke_mode = RSGolfShot.Mode.CHIP
	var distance := _flat(course.pin_pos(hole_index) - state.position).length()
	state.club = 0
	for club in range(RSGolfShot.FULL_REACHES.size() - 1, -1, -1):
		if distance <= RSGolfShot.FULL_REACHES[club]:
			state.club = club
			break
	var aim := _flat(course.aim_point(hole_index, state.position, _reach(state)) - state.position)
	state.target_distance = clampf(aim.length(), 0.25, _reach(state))
	state.heading = aim.normalized() if aim.length_squared() > 0.001 else course.tee_dir(hole_index)
	state.stick.capture(p.c.motion_orientation())


func _cycle_mode(state: RSGolfState) -> void:
	match state.stroke_mode:
		RSGolfShot.Mode.FULL:
			state.stroke_mode = RSGolfShot.Mode.CHIP
		RSGolfShot.Mode.CHIP:
			state.stroke_mode = RSGolfShot.Mode.PUTT if RSGolfShot.is_puttable(course.lie_at(state.position)) else RSGolfShot.Mode.FULL
		RSGolfShot.Mode.PUTT:
			state.stroke_mode = RSGolfShot.Mode.FULL
	state.target_distance = clampf(_flat(course.pin_pos(hole_index) - state.position).length(), 0.25, _reach(state))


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
	if manual:
		var aim := state.heading.rotated(Vector3.UP, state.human_shot.y)
		target = state.position + aim * state.target_distance * state.human_shot.x
	if physics_world.support(target, BALL_RADIUS, _aim_support):
		target = _aim_support.centre
	elif not manual:
		state.cancel_input()
		push_error("RSGolfGame: shot target has no terrain support")
		return
	if state.launch(target):
		if not benchmark_mode:
			_audio.shot(state.motion.mode == RSGolfBall.Mode.ROLL)
		_send_status(p)


func _sync_ball(p: Player, delta := 0.0) -> void:
	var state := _state(p)
	var at := state.render_position(_accumulator / STEP)
	state.camera.update(p.cam, course.surface, at, state.heading, state.motion,
		state.stroke_mode == RSGolfShot.Mode.PUTT, delta)
	if phase == Phase.PLAY and card_elapsed < 0.0 and intro_elapsed < 0.0 and not p.fake and state.rules.ready():
		state.camera.show_aim(course.surface, at, state.heading, state.target_distance)
	else:
		state.camera.hide_aim()
	state.visual.update(at, state.motion.mode, state.done, p.cam, course.surface, delta)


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
		"legends": ["CLUB", "SWING", "MODE", null]})


func _player_recentered(p: Player) -> void:
	_state(p).cancel_input()
	_state(p).stick.capture(p.c.motion_orientation())


func _player_cancel_hold(p: Player, button: int) -> void:
	if button == RSController.BTN_B:
		_state(p).cancel_input()


func _on_controller_disconnected(controller: RSController) -> void:
	var p: Player = players.get(controller.id)
	if p != null:
		_state(p).cancel_input()


func _cancel_disconnected_inputs() -> void:
	for p: Player in players.values():
		if not p.c.connected:
			_state(p).cancel_input()


func _notification(what: int) -> void:
	if what == NOTIFICATION_PAUSED:
		for p: Player in players.values():
			_state(p).cancel_input()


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


func _to_lobby() -> void:
	_audio.stop()
	super._to_lobby()


func go_menu() -> void:
	_audio.stop()
	super.go_menu()


func finish_round() -> void:
	if _result_committed:
		return
	_audio.stop()
	_collect_scorecard()
	ui.results_on_right(true)
	super.finish_round()


func _results_process(delta: float) -> void:
	if phase_time < results_delay:
		for p: Player in _round_players:
			_sync_ball(p, delta)


func _draw_hud(h: PlayerHud, p: Player, k: float) -> void:
	if phase != Phase.PLAY or card_elapsed >= 0.0 or intro_elapsed >= 0.0 or p.data == null:
		return
	var state := _state(p)
	RSGolfHud.draw_player(self, h, state, hole_index, _pars[hole_index],
		_flat(course.pin_pos(hole_index) - state.position).length(), course.lie_at(state.position),
		physics_world.wind, p.cam, k)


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
