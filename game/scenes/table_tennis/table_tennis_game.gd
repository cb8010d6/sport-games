class_name RSTableTennisGame
extends RSPartyGame
## Hidden singles and doubles. The party shell owns joining, teams, views and results.

const SEED := 603902
const DOUBLES_MIN := 3
const CAMERA_OFFSET := 0.18 ## m between partners' camera positions and the centre

var match_state := RSTableTennisMatch.new()
var _court: RSTableTennisCourt
var _participants: Array[Player] = []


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
	_set_camera(lobby_cam, 0)


func _load_map(index: int) -> void:
	_participants.clear()
	if is_instance_valid(_court):
		remove_child(_court)
		_court.queue_free()
	_court = RSTableTennisCourt.new()
	add_child(_court)
	_court.build(index)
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
	for player in _participants.size():
		var p := _participants[player]
		match_state.set_player(player, p.fake, p.c.connected)
		match_state.cancel_input(player, p.c)
		_set_camera(p.cam, player, size == 2)
	_update_status()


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


func can_record(_p: Player) -> bool:
	return false # Official records start with the single-player challenge in T8.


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
	if phase != Phase.PLAY:
		return
	var rules := match_state.rules
	var score := "%d : %d" % [rules.points[0], rules.points[1]] # no-i18n
	draw_text(o, score, Vector2(o.size.x * 0.5, 48.0 * k), 28.0 * k, RSUi.TEXT, true, false, num_font)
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


static func _set_camera(camera: Camera3D, player: int, doubles := false) -> void:
	if camera != null:
		var side := RSTableTennisMatch.side_sign(player)
		var shift := CAMERA_OFFSET * side * (1.0 if player < 2 else -1.0) if doubles else 0.0
		camera.position = Vector3(shift, 2.35, 3.65 * side)
		camera.look_at(Vector3(0.0, 0.82, 0.0))
		camera.fov = 59.0
