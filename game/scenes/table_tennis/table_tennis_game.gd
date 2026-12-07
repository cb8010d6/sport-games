class_name RSTableTennisGame
extends RSPartyGame
## Hidden singles prototype. The party shell owns lobby, countdown, pause and results.

const SEED := 603902
const SINGLES := 2

var match_state := RSTableTennisMatch.new()
var _court: RSTableTennisCourt
var _sides: Array[Player] = []


func _game_name() -> String:
	return tr("乒乓球")


func _oled_name() -> String:
	return "TTENNIS"


func _how_to_play() -> String:
	return tr("两人单打。按住 B 抛球，松开 B 发球。回球时按 B。")


func _maps() -> Array:
	return RSTableTennisCourt.MAPS


func _setup_world() -> void:
	if demo > 0:
		demo = SINGLES
	_set_camera(lobby_cam, 0)


func _load_map(index: int) -> void:
	if is_instance_valid(_court):
		remove_child(_court)
		_court.queue_free()
	_court = RSTableTennisCourt.new()
	add_child(_court)
	_court.build(index)
	_reset_match(index)


func _reset_match(index: int) -> void:
	var toss := RandomNumberGenerator.new()
	toss.seed = SEED + index * 31
	match_state.reset(SEED + index, toss.randi_range(0, SINGLES - 1))
	_court.sync(match_state)


func _start_countdown() -> void:
	if players.size() == SINGLES:
		super._start_countdown()


func _round_started(list: Array) -> void:
	_sides.assign(list)
	_reset_match(map_index)
	for side in _sides.size():
		var p := _sides[side]
		match_state.set_player(side, p.fake, p.c.connected)
		_set_camera(p.cam, side)
	_update_status()


func _play_process(delta: float) -> void:
	var serial := match_state.rules.point_serial
	var phase_before := match_state.rules.phase
	var ready_before := _ready_side()
	for side in _sides.size():
		var p := _sides[side]
		match_state.set_player(side, p.fake, p.c.connected)
	match_state.advance(delta)
	_court.sync(match_state)
	if serial != match_state.rules.point_serial or phase_before != match_state.rules.phase or ready_before != _ready_side():
		_update_status()
	if match_state.rules.finished:
		for side in _sides.size():
			_sides[side].score = match_state.rules.score(side)
		finish_round()


func _player_button(p: Player, button: int, pressed: bool) -> void:
	if phase == Phase.PLAY and not get_tree().paused and button == RSController.BTN_B:
		var side := _sides.find(p)
		if side >= 0:
			match_state.command(side, pressed)


func _player_cancel_hold(p: Player, button: int) -> void:
	if button == RSController.BTN_B:
		var side := _sides.find(p)
		if side >= 0:
			match_state.cancel_input(side)


func _player_recentered(p: Player) -> void:
	_player_cancel_hold(p, RSController.BTN_B)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PAUSED:
		for side in _sides.size():
			match_state.cancel_input(side)


func can_record(_p: Player) -> bool:
	return false # Official records start with the single-player challenge in T8.


func _result_detail(p: Player) -> String:
	var side := _sides.find(p)
	if side < 0:
		return ""
	var points := match_state.rules.points
	if match_state.rules.winner < 0:
		return tr("本局比分 %d:%d · 和局") % [points[side], points[1 - side]]
	return tr("本局比分 %d:%d") % [points[side], points[1 - side]]


func _ready_side() -> int:
	var rules := match_state.rules
	if rules.phase == RSTableTennisRules.Phase.SERVE_READY:
		return rules.server
	return rules.receiver if rules.receiver >= 0 and match_state.can_receive(rules.receiver) else -1


func _draw_hud(hud: PlayerHud, p: Player, k: float) -> void:
	if phase != Phase.PLAY:
		return
	var side := _sides.find(p)
	if side >= 0 and side == _ready_side():
		var serve := match_state.rules.phase == RSTableTennisRules.Phase.SERVE_READY
		draw_pill(hud, tr("B 发球") if serve else tr("B 回球"), Vector2(hud.size.x * 0.5, hud.size.y * 0.82), 21.0 * k, RSUi.ACCENT)


func _draw_overlay(o: Overlay, k: float) -> void:
	if phase != Phase.PLAY:
		return
	var rules := match_state.rules
	var score := "%d : %d" % [rules.points[0], rules.points[1]] # no-i18n
	draw_text(o, score, Vector2(o.size.x * 0.5, 48.0 * k), 28.0 * k, RSUi.TEXT, true, false, num_font)
	draw_clock(o, float(RSTableTennisRules.MATCH_TICKS - rules.tick) * RSBallFlight.STEP, k)
	if rules.phase == RSTableTennisRules.Phase.POINT_OVER and rules.is_let:
		draw_pill(o, tr("擦网重发"), Vector2(o.size.x * 0.5, o.size.y * 0.4), 20.0 * k)


func _update_status() -> void:
	var ready := _ready_side()
	var rules := match_state.rules
	var score := "%d : %d" % [rules.points[0], rules.points[1]] # no-i18n
	for side in _sides.size():
		var action := ""
		if side == ready:
			action = "SERVE" if rules.phase == RSTableTennisRules.Phase.SERVE_READY else "HIT"
		send_ui(_sides[side], {"title": "TTENNIS", "main": score, "sub": action, "legends": ["", action, "", null]})


static func _set_camera(camera: Camera3D, side: int) -> void:
	if camera != null:
		camera.position = Vector3(0.0, 2.35, 3.65 * RSTableTennisMatch.side_sign(side))
		camera.look_at(Vector3(0.0, 0.82, 0.0))
		camera.fov = 59.0
