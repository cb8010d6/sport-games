extends Node
## F5 views and scoring, doubles input and the fixed-tick reconnect policy.

const SCENE := preload("res://scenes/table_tennis/table_tennis_game.tscn")
const Phase := RSTableTennisRules.Phase
const STEP := RSTableTennisMatch.STEP
const GRACE := RSTableTennisMatch.RECONNECT_GRACE

var _checks := 0
var _failures := 0


func _ready() -> void:
	_layouts()
	_doubles_input()
	_reconnect()
	_party_results()
	print("RS_TABLE_TENNIS_DOUBLES_TESTS: %d checks, %d failures" % [_checks, _failures])
	RSExit.quit(get_tree(), int(_failures != 0))


func _game(slots: Array[int]) -> RSTableTennisGame:
	var game := SCENE.instantiate() as RSTableTennisGame
	add_child(game)
	game.set_process(false)
	for slot in slots:
		var controller := RSController.new()
		controller.id = slot + 50
		controller.player = slot
		controller.kind = "replay"
		controller.connected = true
		game._add_player(controller, false)
	if not slots.is_empty():
		game._start_countdown()
		game.phase = RSPartyGame.Phase.PLAY
	return game


func _layouts() -> void:
	var game := _game([])
	_check(game.phase == RSPartyGame.Phase.LOBBY and game.players.is_empty(), "empty lobby does not fill itself with bots")
	game.free()
	for count in range(1, 5):
		var slots: Array[int] = []
		if count == 3:
			slots.assign([1, 3, 4])
		else:
			for slot in range(1, count + 1):
				slots.append(slot)
		game = _game(slots)
		var lineup := RSTeams.lineup(game)
		var fillers := RSTeams.fillers(game)
		_check(lineup.size() == (2 if count < 3 else 4), "F5 fills only the required participant count")
		_check(game.views.viewers().size() == count and game.match_state.runners.size() == lineup.size(),
			"participant count and view count differ only for fillers")
		_check(fillers.size() == count % 2, "odd counts have exactly one CPU")
		for player in lineup.size():
			var p := lineup[player] as RSPartyGame.Player
			_check(p.team == (player & 1), "stable players alternate teams")
			if p.filler:
				_check(p.fake and p.cam == null and p.hud == null and p.cell == null, "CPU filler has no viewport or HUD")
			else:
				_check(p.c.player == slots[player] and signf(p.cam.position.z) == RSTeams.side(p.team), "camera is on the player's team end")
				_check(not game.can_record(p), "hidden prototype cannot write records")
		if count == 4:
			_check(lineup[0].cam.position.x != lineup[2].cam.position.x and lineup[1].cam.position.x != lineup[3].cam.position.x,
				"same-side cameras have separate positions")
		game._to_lobby()
		_check(RSTeams.fillers(game).is_empty() and game.players.size() == count, "restart removes the old filler and keeps people")
		game.free()
	# The hidden module cannot start the menu challenge yet. Inject its future solo context
	# to exercise the existing framework opponent path without enabling the challenge.
	RSSolo.game_id = "table_tennis"
	RSSolo.slot = 3
	game = _game([3])
	var roster := RSTeams.lineup(game)
	_check(game.solo_mode and roster.size() == 2 and roster[1].c.kind == "bot" and not roster[1].filler
		and roster[1].cam == null and game.views.viewers().size() == 1, "an existing solo opponent is reused without a filler or second view")
	game.free()
	RSSolo.clear()


func _doubles_input() -> void:
	var match_state := RSTableTennisMatch.new()
	match_state.reset(71, 0, 2)
	var rules := match_state.rules
	rules.hit(0)
	rules.bounce(0)
	rules.bounce(1)
	match_state._ideal_tick = 0.0
	var shot := RSTableTennisSwing.Strike.new()
	shot.tick = 0.0
	shot.received_tick = 0.0
	match_state._offer_swing(3, shot)
	_check(match_state.feedback(3) == RSTableTennisMatch.Timing.WAIT and match_state._pending[3] == null,
		"out-of-turn teammate receives wait feedback without a queued strike")
	_check(rules.points == PackedInt32Array([0, 0]) and rules.receiver == 1, "air swing does not penalize or advance order")
	match_state._offer_swing(1, shot)
	_check(match_state._pending[1] == shot and match_state.feedback(1) == RSTableTennisMatch.Timing.GOOD,
		"assigned receiver uses the normal timing window")


func _reconnect() -> void:
	var game := _game([1, 2, 3, 4])
	var m := game.match_state
	var rules := m.rules
	for point in 4:
		rules.serve_timeout()
		rules.next_point()
	m._begin_point()
	var server := rules.server
	var receiver := rules.first_receiver()
	var score := rules.points.duplicate()
	var serial := rules.point_serial
	var lineup := RSTeams.lineup(game)
	var serving_player := lineup[server] as RSPartyGame.Player
	var returning_player := lineup[receiver] as RSPartyGame.Player
	_push_rest(serving_player.c, 100.0)
	game._player_button(serving_player, RSController.BTN_B, true)
	m.advance(STEP * 23.0)
	var position_before := m.flight.position()
	var momentum_before := m.flight.velocity()
	var tick := rules.tick
	var pending_epoch := m._sensors[receiver].epoch
	_check(server >= 2 and m.tossed() and momentum_before.y > 0.0, "case disconnects a real rising toss by a rotated partner")
	_disconnect(serving_player.c, true)
	_ticks(m, GRACE - 1)
	_check(m.waiting_for_reconnect() and not rules.finished and rules.tick == tick + GRACE - 1,
		"five-second grace advances PLAY clock but remains open before its deadline")
	_check(m.flight.position() == position_before and m.flight.velocity() == momentum_before and m.render_ball() == position_before,
		"controller loss freezes the live ball including a tossed ball")
	_push_rest(returning_player.c, 100.1)
	serving_player.c.connected = true
	game._play_process(STEP)
	_check(not m.waiting_for_reconnect() and rules.phase == Phase.SERVE_READY and rules.server == server and rules.first_receiver() == receiver,
		"reconnect reissues the point with the same server and receiver")
	_check(rules.tick == tick + GRACE and rules.points == score and rules.point_serial == serial
		and m.flight.velocity() == Vector3.ZERO and game.players[serving_player.c.id] == serving_player,
		"reconnect retains participants, point serial, score and clock")
	_push_rest(serving_player.c, 100.12)
	game._player_button(serving_player, RSController.BTN_B, true)
	ControllerHub.samples_received.emit(returning_player.c, 1)
	_check(m.tossed() and m._sensors[receiver].epoch > pending_epoch
		and not m._sensors[receiver].fresh(Time.get_ticks_msec()), "hold-era sample replay cannot refresh or strike the new point")
	game.free()

	m = RSTableTennisMatch.new()
	m.reset(71, 0, 2)
	m.rules.hit(0)
	m.rules.bounce(0)
	m.rules.bounce(1)
	m.flight.set_state(Vector3(0.1, 1.1, -1.0), Vector3(0.0, 0.1, -3.0))
	position_before = m.flight.position()
	m.set_player(3, false, false)
	_ticks(m, GRACE)
	_check(m.flight.position() == position_before and m.rules.finished and m.rules.forfeiting_team == 1
		and m.rules.winner == 0 and m.rules.tick == GRACE, "disconnect in a rally holds flight and forfeits at exactly five seconds")

	m.reset(71, 0, 2)
	m.rules.tick = RSTableTennisRules.MATCH_TICKS - 1
	for index in 4:
		m.set_player(index, false, false)
	m.step()
	_check(m.rules.abandoned and m.rules.tick == RSTableTennisRules.MATCH_TICKS,
		"the overall limit ends an unattended match even when grace remains")


func _party_results() -> void:
	var game := _game([1, 3, 4])
	_begin_party()
	game.match_state.rules.points = PackedInt32Array([10, 9])
	game.match_state.rules._resolve_point(0)
	game._play_process(STEP)
	var places := RSTeams.places(game, game.ranked_players())
	_check(game.phase == RSPartyGame.Phase.RESULTS and places == PackedInt32Array([1, 1, 2, 2]), "team results expand places without skipping ranks")
	_check(RSTeams.team_score(game, 0) == 3100 and RSTeams.team_score(game, 1) == 900, "team score contains one bonus, not one per player")
	var people := RSTournament.entrants
	_check(people[1].points == 10 and people[4].points == 10 and people[3].points == 7 and people[2].points == 0,
		"winning and losing humans receive team-rank points while the filler slot gets zero")
	game.free()
	game = _game([1, 2, 3, 4])
	_begin_party()
	var rules := game.match_state.rules
	rules.points = PackedInt32Array([7, 7])
	var team := RSTableTennisRules.side_of(rules.server)
	rules.hit(rules.server)
	rules.bounce(team)
	rules.bounce(1 - team)
	game.match_state.flight.set_state(Vector3.UP * 2.0, Vector3.ZERO)
	rules.tick = RSTableTennisRules.MATCH_TICKS - 1
	game._play_process(STEP)
	_check(RSTeams.places(game, game.ranked_players()) == PackedInt32Array([1, 1, 1, 1])
		and RSTournament.entrants.values().all(func(person: Dictionary) -> bool: return person.points == 10),
		"timed draw shares first place and awards each human ten points")
	game.free()

	game = _game([1, 2, 3, 4])
	_begin_party()
	var lineup := RSTeams.lineup(game)
	_disconnect(lineup[0].c)
	_disconnect(lineup[1].c)
	_ticks(game.match_state, GRACE - 1)
	game._play_process(STEP)
	_check(game.match_state.rules.abandoned and game.phase == RSPartyGame.Phase.RESULTS and RSTournament.round_done,
		"simultaneous opposite-side forfeits complete the event as cancelled")
	_check(RSTournament.entrants.values().all(func(person: Dictionary) -> bool: return person.points == 0),
		"a cancelled event grants no party points even if both teams still had a connected player")
	RSTournament.clear()
	game.free()


static func _begin_party() -> void:
	RSTournament.clear()
	RSTournament.games = ["table_tennis"]
	for slot in range(1, 5):
		RSTournament.entrants[slot] = {"name": "P%d" % slot, "points": 0}


static func _disconnect(c: RSController, held := false) -> void:
	c.connected = false
	if held:
		ControllerHub.button_cancelled.emit(c, RSController.BTN_B)
	ControllerHub.controller_disconnected.emit(c)


static func _push_rest(c: RSController, stamp: float) -> void:
	c.push_sample(stamp, Quaternion.IDENTITY, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO)
	ControllerHub.samples_received.emit(c, 1)


static func _ticks(match_state: RSTableTennisMatch, count: int) -> void:
	for frame in count:
		match_state.step()


func _check(condition: bool, label: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		push_error("Table tennis doubles check failed: " + label)
