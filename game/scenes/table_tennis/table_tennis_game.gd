class_name RSTableTennisGame
extends RSPartyGame
## Singles and doubles. The party shell owns joining, teams, views and results; this script adds
## the opening flyover, the broadcast scoreboard, the best-rally replay, the podium, computer
## tiers and the single-player record rules.

const SEED := 603902
const DOUBLES_MIN := 3
const CAMERA_OFFSET := 0.18 ## m between partners' camera positions and the centre
const CAMERA_FOV := 59.0 ## degrees
const INTRO := 4.0 ## s of flyover before the shared 3 s countdown
const INTRO_FOV := 68.0 ## degrees at the start of the flyover
const PODIUM_ENTRY := 1.6 ## s
const PODIUM_FOV := 43.0 ## degrees
const PODIUM_EYE := Vector3(7.5, 2.4, 0.0) ## m from the podium, along its facing (+X)
const PODIUM_LOOK := 1.1 ## m above the podium origin
const TABLE_LOOK := Vector3(0.0, 0.82, 0.0) ## m, where play cameras aim

var match_state := RSTableTennisMatch.new()
var highlight := RSTableTennisHighlight.new()
var _court: RSTableTennisCourt
var _participants: Array[Player] = []
var _replay := RSReplay.new()
var _replay_end := 0.0
var _podium_at := 0.0
var _podium_on := false
var _disconnected := false


func _game_name() -> String:
	return tr("乒乓球")


func _oled_name() -> String:
	return "TTENNIS"


func _how_to_play() -> String:
	return tr("单打或双打。按 B 抛球，挥拍发球或稍后松开 B 辅助发球。双打队友轮流接球。")


func _maps() -> Array:
	return RSTableTennisCourt.MAPS


func _setup_world() -> void:
	ControllerHub.samples_received.connect(_on_samples_received)
	ControllerHub.controller_disconnected.connect(_on_controller_disconnected)
	_lobby_camera()


func _load_map(index: int) -> void:
	_participants.clear()
	if is_instance_valid(_court):
		remove_child(_court)
		_court.queue_free()
	_court = RSTableTennisCourt.new()
	add_child(_court)
	_court.build(index)
	_court.build_podium(font)
	_reset_match(index)


func _reset_match(index: int, size := 1) -> void:
	var toss := RandomNumberGenerator.new()
	toss.seed = SEED + index * 31
	match_state.reset(SEED + index, toss.randi_range(0, 1), size)
	_court.sync(match_state)


func _team_size(count: int) -> int:
	return 2 if count >= DOUBLES_MIN else 1


func _team_score(members: Array) -> int:
	return 0 if members.is_empty() else (members[0] as Player).score


func _round_started(_list: Array) -> void:
	# Use the same stable order as the framework's A1, B1, A2, B2 assignment.
	_participants.assign(RSTeams.lineup(self))
	var size := _team_size(_participants.size())
	_reset_match(map_index, size)
	_reset_results()
	_disconnected = false
	for player in _participants.size():
		var p := _participants[player]
		match_state.set_player(player, p.fake, p.c.connected)
		match_state.cancel_input(player, p.c)
		if p.fake:
			# Only the solo computer plays at the chosen tier; demo and filler bots stay normal.
			var solo_bot := solo_mode and not p.filler and p.c.kind == "bot"
			var tier := RSSolo.difficulty as RSTableTennisBot.Level if solo_bot else RSTableTennisBot.Level.NORMAL
			match_state.configure_bot(player, tier, bot_error() if solo_bot else 1.0, bot_ability() if solo_bot else -1.0)
		_set_camera(p.cam, player, size == 2)
	_update_status()


func _countdown_time() -> float:
	return INTRO + COUNTDOWN_TIME


func _countdown_process(_delta: float) -> void:
	var doubles := _participants.size() >= DOUBLES_MIN
	for player in _participants.size():
		var camera := _participants[player].cam
		if camera == null:
			continue
		if phase_time >= INTRO:
			_set_camera(camera, player, doubles)
			continue
		# Venue corner -> over the table -> behind the player's own end.
		var side := RSTableTennisMatch.side_sign(player)
		RSIntro.apply(camera, phase_time, INTRO, Vector3(4.2 * side, 4.6, -3.4 * side), Vector3(0.0, 3.1, 0.7 * side),
			_camera_spot(player, doubles), Vector3(0.0, RSTableTennisMatch.TABLE_TOP, 0.0), TABLE_LOOK, INTRO_FOV, CAMERA_FOV)


func _play_started() -> void:
	for player in _participants.size():
		_set_camera(_participants[player].cam, player, _participants.size() >= DOUBLES_MIN)


func _play_process(delta: float) -> void:
	var serial := match_state.rules.point_serial
	var phase_before := match_state.rules.phase
	var ready_before := _ready_player()
	var waiting := match_state.waiting_for_reconnect()
	for player in _participants.size():
		var p := _participants[player]
		match_state.set_player(player, p.fake, p.c.connected)
	match_state.expire_motion(Time.get_ticks_msec())
	match_state.advance(delta)
	if waiting and not match_state.waiting_for_reconnect():
		_cancel_inputs()
	_court.sync(match_state)
	highlight.record(match_state)
	if serial != match_state.rules.point_serial:
		highlight.point_finished(match_state.last_point)
	if serial != match_state.rules.point_serial or phase_before != match_state.rules.phase \
			or ready_before != _ready_player() or waiting != match_state.waiting_for_reconnect():
		_update_status()
	if match_state.rules.finished:
		for p: Player in _participants:
			p.score = match_state.rules.score(p.team)
		if match_state.rules.abandoned and not benchmark_mode and RSTournament.active():
			# Commit an empty result before the shared results screen tries to award ranks.
			RSTournament.record(game_id(), [])
		finish_round()


func finish_round() -> void:
	if _result_committed:
		return # A second call during RESULTS must not restart the replay or the podium.
	ui.results_on_right(true)
	var longest := 0.0 if match_state.rules.abandoned else highlight.seconds()
	_replay.reset(highlight.clip if longest > 0.0 else [])
	_replay_end = longest
	_podium_at = RSReplay.lead_out(longest, RSTableTennisHighlight.PLAY_SECONDS)
	_podium_on = false
	results_delay = _podium_at + PODIUM_ENTRY
	super.finish_round()


func _results_process(_delta: float) -> void:
	if phase_time < _podium_at:
		# Replay only samples recorded frames: no physics, rules, input or scoring run here.
		if _replay.sample(minf(phase_time, _replay_end), RSTableTennisHighlight.SPEED):
			var a := _replay.a
			var b := _replay.b
			var runners: PackedFloat32Array = (a["runners"] as PackedFloat32Array).duplicate()
			var next: PackedFloat32Array = b["runners"]
			for i in mini(runners.size(), next.size()):
				runners[i] = lerpf(runners[i], next[i], _replay.weight)
			_court.show_frame((a["ball"] as Vector3).lerp(b["ball"], _replay.weight), runners)
	elif not _podium_on:
		_start_podium()


func _start_podium() -> void:
	_podium_on = true
	var order := ranked_players()
	var podium := _court.podium
	podium.present_places(RSTeams.places(self, order))
	views.hide()
	lobby_cam.current = true
	lobby_cam.fov = PODIUM_FOV
	lobby_cam.global_position = podium.global_position + podium.global_basis.z * PODIUM_EYE.x + Vector3.UP * PODIUM_EYE.y
	lobby_cam.look_at(podium.global_position + Vector3.UP * PODIUM_LOOK)
	podium.fit_left(lobby_cam)
	var spots: Array[Vector3] = []
	spots.resize(_participants.size())
	var tags := PackedStringArray()
	tags.resize(_participants.size())
	for i in order.size():
		var player := _participants.find(order[i])
		if player >= 0:
			spots[player] = podium.spot(i)
			tags[player] = RSTableTennisHud.side_label([order[i]], 0)
	_court.show_podium(spots, tags, lobby_cam.global_position)


func _reset_results() -> void:
	highlight.reset()
	_replay.reset([])
	_replay_end = 0.0
	_podium_at = 0.0
	_podium_on = false
	results_delay = 0.0
	ui.results_on_right(false)
	if is_instance_valid(_court):
		_court.podium.reset()


func _to_lobby() -> void:
	_reset_results()
	_lobby_camera()
	if is_instance_valid(_court):
		_court.sync(match_state)
	super._to_lobby()


func _lobby_camera() -> void:
	_set_camera(lobby_cam, 0)


func _player_button(p: Player, button: int, pressed: bool) -> void:
	if phase == Phase.PLAY and not get_tree().paused and button == RSController.BTN_B:
		var player := _participants.find(p)
		if player >= 0 and not p.fake and p.c.connected:
			match_state.command(player, pressed)


func _player_cancel_hold(p: Player, button: int) -> void:
	if button == RSController.BTN_B:
		var player := _participants.find(p)
		if player >= 0:
			if phase == Phase.PLAY and not p.c.connected and not p.fake and not match_state.rules.finished:
				match_state.set_player(player, false, false)
			match_state.cancel_input(player, p.c)


func _on_samples_received(controller: RSController, count: int) -> void:
	if phase != Phase.PLAY or get_tree().paused or not controller.connected:
		return
	var player := _controller_player(controller)
	if player >= 0 and not _participants[player].fake:
		match_state.feed_motion(player, controller, count, Time.get_ticks_msec())


func _on_controller_disconnected(controller: RSController) -> void:
	if phase != Phase.PLAY or match_state.rules.finished:
		return
	var player := _controller_player(controller)
	if player >= 0 and not _participants[player].fake:
		_disconnected = true
		match_state.set_player(player, false, false)
		_cancel_inputs()
		_update_status()


func _controller_player(controller: RSController) -> int:
	for player in _participants.size():
		if _participants[player].c == controller:
			return player
	return -1


func _player_recentered(p: Player) -> void:
	_player_cancel_hold(p, RSController.BTN_B)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PAUSED or what == NOTIFICATION_UNPAUSED:
		_cancel_inputs()


func _cancel_inputs() -> void:
	for player in _participants.size():
		match_state.cancel_input(player, _participants[player].c)


func can_record(p: Player) -> bool:
	## Official records come only from a complete single-player match against the computer:
	## no doubles or party rounds, forfeits, cancelled matches or disconnects.
	var rules := match_state.rules
	return solo_mode and rules.finished and not rules.abandoned and rules.forfeiting_team < 0 \
		and not _disconnected and super.can_record(p)


func _result_detail(p: Player) -> String:
	var rules := match_state.rules
	if rules.abandoned:
		return tr("比赛取消 · 无派对积分")
	if rules.forfeiting_team >= 0:
		return tr("断线弃权") if p.team == rules.forfeiting_team else tr("对方断线弃权")
	if p.team < 0:
		return ""
	var points := rules.points
	if rules.winner < 0:
		return tr("本局比分 %d:%d · 和局") % [points[p.team], points[1 - p.team]]
	return tr("本局比分 %d:%d") % [points[p.team], points[1 - p.team]]


func _ready_player() -> int:
	if match_state.waiting_for_reconnect():
		return -1
	var rules := match_state.rules
	if rules.phase == RSTableTennisRules.Phase.SERVE_READY:
		return rules.server
	if _participants.size() >= DOUBLES_MIN and rules.phase < RSTableTennisRules.Phase.POINT_OVER:
		return rules.receiver
	return rules.receiver if rules.receiver >= 0 and match_state.can_receive(rules.receiver) else -1


func _draw_hud(hud: PlayerHud, p: Player, k: float) -> void:
	if phase != Phase.PLAY:
		return
	var player := _participants.find(p)
	if player < 0 or match_state.waiting_for_reconnect():
		return
	var prompt := _timing_text(match_state.feedback(player))
	if prompt.is_empty() and player == _ready_player():
		var serve := match_state.rules.phase == RSTableTennisRules.Phase.SERVE_READY
		prompt = tr("该你接") if _participants.size() >= DOUBLES_MIN else tr("挥拍回球")
		if serve:
			prompt = tr("挥拍发球或稍后松开 B") if match_state.tossed() else tr("B 抛球")
	if not prompt.is_empty():
		draw_pill(hud, prompt, Vector2(hud.size.x * 0.5, hud.size.y * 0.82), 21.0 * k, RSUi.ACCENT)


func _timing_text(timing: RSTableTennisMatch.Timing) -> String:
	match timing:
		RSTableTennisMatch.Timing.EARLY:
			return tr("挥拍偏早")
		RSTableTennisMatch.Timing.GOOD:
			return tr("挥拍正好")
		RSTableTennisMatch.Timing.LATE:
			return tr("挥拍偏晚")
		RSTableTennisMatch.Timing.WAIT:
			return tr("等待轮到你")
	return ""


func _draw_overlay(o: Overlay, k: float) -> void:
	if phase == Phase.COUNTDOWN:
		var alpha := RSIntro.fade(phase_time, INTRO)
		if alpha > 0.0:
			draw_title_card(o, tr(str(RSTableTennisCourt.MAPS[map_index]["name"])), tr("一局 11 分 · 15 分封顶"), alpha, k)
		return
	if phase == Phase.RESULTS:
		if phase_time < _podium_at and highlight.best != null:
			var label := tr("扣杀制胜回放") if highlight.best.smash else tr("精彩回合回放 · %d 拍") % highlight.best.hits
			draw_pill(o, label, Vector2(o.size.x * 0.5, 40.0 * k), 21.0 * k, RSUi.ACCENT)
		return
	if phase != Phase.PLAY:
		return
	var rules := match_state.rules
	RSTableTennisHud.draw_board(self, o, rules, _participants, k)
	draw_clock(o, float(RSTableTennisRules.MATCH_TICKS - rules.tick) * RSBallFlight.STEP, k)
	if match_state.waiting_for_reconnect():
		draw_pill(o, tr("等待手柄重连"), Vector2(o.size.x * 0.5, o.size.y * 0.4), 20.0 * k)
	elif rules.phase == RSTableTennisRules.Phase.POINT_OVER and rules.is_let:
		draw_pill(o, tr("擦网重发"), Vector2(o.size.x * 0.5, o.size.y * 0.4), 20.0 * k)


func _update_status() -> void:
	var ready := _ready_player()
	var rules := match_state.rules
	var score := "%d : %d" % [rules.points[0], rules.points[1]] # no-i18n
	for player in _participants.size():
		var action := "RECONNECT" if match_state.waiting_for_reconnect() else ""
		if player == ready:
			action = "TOSS" if rules.phase == RSTableTennisRules.Phase.SERVE_READY else "SWING"
		var toss := "TOSS" if action == "TOSS" else ""
		send_ui(_participants[player], {"title": "TTENNIS", "main": score, "sub": action, "legends": ["", toss, "", null]})


static func _camera_spot(player: int, doubles := false) -> Vector3:
	var side := RSTableTennisMatch.side_sign(player)
	var shift := CAMERA_OFFSET * side * (1.0 if player < 2 else -1.0) if doubles else 0.0
	return Vector3(shift, 2.35, 3.65 * side)


static func _set_camera(camera: Camera3D, player: int, doubles := false) -> void:
	if camera != null:
		camera.position = _camera_spot(player, doubles)
		camera.look_at(TABLE_LOOK)
		camera.fov = CAMERA_FOV
