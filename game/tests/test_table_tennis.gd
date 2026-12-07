extends Node
## Physics and party-shell checks for the hidden singles prototype.

const Phase := RSTableTennisRules.Phase
const SCENE := preload("res://scenes/table_tennis/table_tennis_game.tscn")
const CADENCES := [30, 60, 144]
const TRACE_CHECKPOINTS := 12
const CAPTURE_HZ := 6

var _checks := 0
var _failures := 0


func _ready() -> void:
	_frame_cadence()
	_live_buttons()
	_live_geometry()
	await _party_lifecycle()
	print("RS_TABLE_TENNIS_TESTS: %d checks, %d failures" % [_checks, _failures])
	RSExit.quit(get_tree(), int(_failures != 0))


func _frame_cadence() -> void:
	var baseline := _trace(CADENCES[0])
	for fps: int in CADENCES.slice(1):
		var candidate := _trace(fps)
		_check(baseline == candidate, "same batched input has identical clock, trajectory, spin and score at %d Hz" % fps)
	_check(baseline.any(func(frame: PackedFloat64Array) -> bool: return frame[13] == Phase.SERVE_OWN and absf(frame[6]) > 1.0),
		"fixed input trace includes a live moving serve")
	_check(baseline.any(func(frame: PackedFloat64Array) -> bool: return frame[13] == Phase.RALLY),
		"fixed input trace includes the receiving-side bounce")
	var last: PackedFloat64Array = baseline.back()
	_check(last[14] == 1.0 and last[15] == 0.0, "fixed input trace includes the unreturned point")


static func _trace(fps: int) -> Array[PackedFloat64Array]:
	var match_state := RSTableTennisMatch.new()
	match_state.reset(11)
	match_state.command(0, true)
	match_state.command(0, false)
	var samples: Array[PackedFloat64Array] = []
	for checkpoint in TRACE_CHECKPOINTS:
		for frame in fps / CAPTURE_HZ:
			match_state.advance(1.0 / fps)
		var snapshot := match_state.flight.snapshot().slice(0, 12)
		snapshot.append(float(match_state.rules.tick))
		snapshot.append(float(match_state.rules.phase))
		snapshot.append(float(match_state.rules.points[0]))
		snapshot.append(float(match_state.rules.points[1]))
		samples.append(snapshot)
	return samples


func _live_buttons() -> void:
	var match_state := RSTableTennisMatch.new()
	for serving_side in 2:
		match_state.reset(11, serving_side)
		match_state.command(1 - serving_side, true)
		match_state.command(1 - serving_side, false)
		match_state.step()
		_check(is_zero_approx(match_state.flight.velocity().length()), "wrong side cannot toss")
		match_state.command(serving_side, true)
		match_state.command(serving_side, false)
		var receiver := 1 - serving_side
		var own_bounce := false
		for frame in 2 * RSBallFlight.HZ:
			match_state.step()
			own_bounce = own_bounce or match_state.rules.phase == Phase.SERVE_RECEIVE
			if match_state.can_receive(receiver) or match_state.rules.phase == Phase.POINT_OVER:
				break
		_check(own_bounce, "assisted serve lands on serving half first")
		_check(match_state.can_receive(receiver), "live serve reaches the legal return window")
		match_state.command(receiver, true)
		match_state.command(receiver, false)
		match_state.step()
		_check(match_state.rules.hitter == receiver and match_state.rules.phase == Phase.RALLY,
			"button applies a real racket return after the receiving bounce")
		for frame in 2 * RSBallFlight.HZ:
			match_state.step()
			if match_state.can_receive(serving_side) or match_state.rules.phase == Phase.POINT_OVER:
				break
		_check(match_state.can_receive(serving_side), "live return crosses and lands on the first player's half")
	match_state.reset(11)
	match_state.command(0, true)
	match_state.cancel_input(0)
	match_state.command(0, false)
	match_state.advance(0.2)
	_check(match_state.rules.phase == Phase.SERVE_READY and match_state.flight.velocity() == Vector3.ZERO,
		"cancelled toss and late release cannot strike")


func _live_geometry() -> void:
	var match_state := RSTableTennisMatch.new()
	match_state.reset(11)
	match_state.rules.hit(0)
	match_state.flight.set_state(Vector3(RSTableTennisMatch.HALF_WIDTH + 0.008, 0.91, 0.85), Vector3.DOWN * 35.0)
	for frame in 2:
		match_state.step()
	_check(match_state.rules.phase == Phase.SERVE_RECEIVE, "a high-speed upper-edge bounce counts as a table bounce")
	match_state.reset(11)
	match_state.rules.hit(0)
	match_state.flight.set_state(Vector3(RSTableTennisMatch.HALF_WIDTH + 0.12, 0.727, 0.85), Vector3.LEFT * 35.0)
	for frame in 2:
		match_state.step()
	_check(match_state.rules.phase == Phase.POINT_OVER and match_state.rules.points[1] == 1,
		"a vertical table side is out")
	match_state.reset(11)
	match_state.rules.hit(0)
	match_state.rules.bounce(0)
	match_state.flight.set_state(Vector3(0.0, 0.83, 0.1), Vector3.FORWARD * 85.0)
	match_state.step()
	_check(match_state.flight.velocity().z > 0.0 and match_state.rules.phase == Phase.SERVE_RECEIVE,
		"continuous net collision cannot tunnel or award a point on its own")


func _party_lifecycle() -> void:
	var game := SCENE.instantiate() as RSTableTennisGame
	add_child(game)
	_check(game.players.size() == 2 and game.demo == 2, "the demo uses exactly two singles players")
	game._start_countdown()
	game.phase = RSPartyGame.Phase.PLAY
	game._play_process(0.1)
	game.open_pause()
	var tick := game.match_state.rules.tick
	var ball := game.match_state.flight.position()
	for frame in 3:
		await get_tree().process_frame
	_check(get_tree().paused and game.match_state.rules.tick == tick and game.match_state.flight.position() == ball,
		"pause freezes the match clock and ball")
	game.ui.pause.close()
	game.restart_round()
	await get_tree().process_frame
	await get_tree().process_frame
	_check(game.phase == RSPartyGame.Phase.COUNTDOWN and game.match_state.rules.tick == 0
		and game.match_state.rules.points == PackedInt32Array([0, 0]), "the public restart resets the match")
	_check(not game.can_record(game.ordered()[0]), "the hidden build cannot write records")
	game.queue_free()
	await get_tree().process_frame


func _check(condition: bool, label: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		push_error("Table tennis check failed: " + label)
