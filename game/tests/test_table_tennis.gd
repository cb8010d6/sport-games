extends Node
## Physics, sensor and lifecycle regression checks for the table-tennis prototype.

const Phase := RSTableTennisRules.Phase
const SCENE := preload("res://scenes/table_tennis/table_tennis_game.tscn")
const CADENCES := [30, 60, 144]
const TRACE_CHECKPOINTS := 12
const CAPTURE_HZ := 6
const PEAK_LAG_TICKS := 0.012 * RSBallFlight.HZ


class TestController extends RSController:
	var mirror := false

	func left_handed() -> bool:
		return mirror

var _checks := 0
var _failures := 0


func _ready() -> void:
	_frame_cadence()
	_live_motion()
	_freshness()
	_serve_input()
	_timing_and_spin()
	_live_geometry()
	await _party_lifecycle()
	print("RS_TABLE_TENNIS_TESTS: %d checks, %d failures" % [_checks, _failures])
	RSExit.quit(get_tree(), int(_failures != 0))


func _frame_cadence() -> void:
	var baseline := _trace(CADENCES[0])
	for fps: int in CADENCES.slice(1):
		var candidate := _trace(fps)
		_check(baseline == candidate, "same sensor batches have identical clock, trajectory, spin and score at %d Hz" % fps)
	_check(baseline.any(func(frame: PackedFloat64Array) -> bool: return frame[13] == Phase.SERVE_OWN and absf(frame[6]) > 1.0),
		"fixed input trace includes a moving serve")
	_check(baseline.any(func(frame: PackedFloat64Array) -> bool: return frame[13] == Phase.RALLY),
		"fixed input trace includes the receiving-side bounce")
	_check(baseline.any(func(frame: PackedFloat64Array) -> bool: return frame[16] == 1.0),
		"fixed input trace includes a real sensor-driven return")


static func _trace(fps: int) -> Array[PackedFloat64Array]:
	var match_state := RSTableTennisMatch.new()
	match_state.reset(11)
	var server := RSController.new()
	var receiver := RSController.new()
	_begin_toss(match_state, 0, server)
	var sent := false
	var samples: Array[PackedFloat64Array] = []
	for checkpoint in TRACE_CHECKPOINTS:
		for frame in fps / CAPTURE_HZ:
			match_state.advance(1.0 / fps)
		if checkpoint == 0:
			_push(server, 100.0)
			match_state.feed_motion(0, server, 1, 1170)
			match_state.command(0, false, 1170)
		if not sent and match_state.rules.receiver == 1 \
				and absf(match_state.rules.tick - PEAK_LAG_TICKS - match_state._ideal_tick) <= 0.08 * RSBallFlight.HZ:
			_add_swing(receiver, 100.0)
			match_state.feed_motion(1, receiver, 5, 1400)
			sent = true
		var snapshot := match_state.flight.snapshot().slice(0, 12)
		snapshot.append(float(match_state.rules.tick))
		snapshot.append(float(match_state.rules.phase))
		snapshot.append(float(match_state.rules.points[0]))
		snapshot.append(float(match_state.rules.points[1]))
		snapshot.append(float(match_state.rules.hitter))
		samples.append(snapshot)
	return samples


func _live_motion() -> void:
	for serving_side in 2:
		var match_state := RSTableTennisMatch.new()
		match_state.reset(11, serving_side)
		var wrong_side := RSController.new()
		_begin_toss(match_state, 1 - serving_side, wrong_side)
		match_state.command(1 - serving_side, false, 1180)
		match_state.step()
		_check(is_zero_approx(match_state.flight.velocity().length()), "wrong side cannot toss")
		_assist(match_state, serving_side)
		var receiver := 1 - serving_side
		var own_bounce := false
		var assisted_without_spin := false
		for frame in 2 * RSBallFlight.HZ:
			match_state.step()
			if match_state.rules.phase == Phase.SERVE_OWN:
				assisted_without_spin = match_state.flight.spin().length_squared() < 0.001
			own_bounce = own_bounce or match_state.rules.phase == Phase.SERVE_RECEIVE
			if match_state.can_receive(receiver) and match_state.rules.tick >= match_state._ideal_tick:
				break
		_check(own_bounce, "assisted serve lands on serving half first")
		_check(assisted_without_spin, "the fixed P=0.35 assisted serve launches without spin")
		_check(match_state.can_receive(receiver), "live serve reaches the projected return window")
		match_state.command(receiver, true, 1400)
		match_state.command(receiver, false, 1580)
		match_state.step()
		_check(match_state.rules.hitter == serving_side, "B cannot drive a rally return")
		var controller := RSController.new()
		_add_swing(controller, 100.0)
		match_state.feed_motion(receiver, controller, 5, 1450)
		match_state.step()
		_check(match_state.rules.hitter == receiver and match_state.rules.phase == Phase.RALLY,
			"physical sensor swing applies one real racket return")
		_check(match_state.feedback(receiver) == RSTableTennisMatch.Timing.GOOD and match_state.swing_side(receiver) >= 0,
			"receiver gets timing and virtual paddle-side feedback")
		match_state.feed_motion(receiver, controller, 5, 1451)
		match_state.step()
		_check(match_state.rules.hitter == receiver and match_state.rules.point_serial == 0,
			"duplicate sample batch cannot cause a second hit")
		for frame in 2 * RSBallFlight.HZ:
			match_state.step()
			if match_state.can_receive(serving_side) or match_state.rules.phase == Phase.POINT_OVER:
				break
		_check(match_state.can_receive(serving_side), "the real sensor return crosses and bounces on the serving half")


func _freshness() -> void:
	var c := TestController.new()
	var gate := RSTableTennisSwing.new()
	_add_swing(c, 100.0, RSSwingClassifier.Side.FOREHAND, true, 0.2, -0.17)
	var first := gate.feed(c, 5, 303.0, 1000)
	_check(first != null and absf(first.tick - (303.0 - PEAK_LAG_TICKS)) < 0.001,
		"peak uses the batch-relative hub offset and receive tick")
	if first == null:
		return
	_check(gate.feed(c, 5, 304.0, 1001) == null, "same ring batch cannot replay a peak")
	var epoch := gate.epoch
	_push(c, 100.046)
	_check(gate.feed(c, 1, 305.0, 1002) == null and gate.epoch > epoch, "equal timestamp in a new slot invalidates the stream")
	epoch = gate.epoch
	_push(c, 99.5)
	_check(gate.feed(c, 1, 310.0, 1010) == null and gate.epoch > epoch, "even a small backwards hub jump invalidates the stream")
	_add_swing(c, 99.51)
	_check(gate.feed(c, 5, 320.0, 1050) != null, "after clock reset a new rest and swing recover")
	epoch = gate.epoch
	gate.expire(1350)
	_check(not gate.fresh(1350) and gate.epoch > epoch, "0.30 seconds of silence ends the input epoch")
	_push(c, 99.71)
	_push(c, 99.84)
	epoch = gate.epoch
	_check(gate.feed(c, 2, 350.0, 1370) == null and gate.epoch > epoch, "an accumulated batch over 0.10 seconds is discarded")
	var reverse := TestController.new()
	var reverse_gate := RSTableTennisSwing.new()
	_add_swing(reverse, 1.0, RSSwingClassifier.Side.FOREHAND, false)
	_check(reverse_gate.feed(reverse, 5, 303.0, 1000) == null, "backward sweep cannot become a shot")
	var mirror := TestController.new()
	mirror.mirror = true
	var mirrored_gate := RSTableTennisSwing.new()
	_add_swing(mirror, 5100.0, RSSwingClassifier.Side.FOREHAND, true, 0.2, -0.17)
	var shot := mirrored_gate.feed(mirror, 5, 303.0, 1000)
	_check(shot != null and shot.left_handed and first.hand == shot.hand and absf(first.tick - shot.tick) < 0.001
		and is_equal_approx(first.power, shot.power) and is_equal_approx(first.pitch, shot.pitch)
		and is_equal_approx(first.roll, shot.roll), "mirrored grip and shifted hub origin produce the same normalized shot")
	var backhand := TestController.new()
	_add_swing(backhand, 1.0, RSSwingClassifier.Side.BACKHAND)
	var from_backhand := RSTableTennisSwing.new().feed(backhand, 5, 303.0, 1000)
	_check(from_backhand != null and from_backhand.hand == RSSwingClassifier.Side.BACKHAND,
		"a forward backhand is accepted too")


func _serve_input() -> void:
	var idle := RSTableTennisMatch.new()
	idle.reset(11)
	idle.command(0, true, 1000)
	_check(not idle.tossed(), "a button press without fresh motion cannot toss")
	var stale := RSController.new()
	_push(stale, 99.6)
	idle.feed_motion(0, stale, 1, 700)
	idle.command(0, true, 1000)
	_check(not idle.tossed(), "a new B press requires motion newer than the silence limit")
	for scenario in 5:
		var match_state := RSTableTennisMatch.new()
		var controller := RSController.new()
		match_state.reset(11)
		if scenario == 0:
			_add_swing(controller, 100.0)
			match_state.feed_motion(0, controller, 5, 900)
			match_state.command(0, true, 1000)
		else:
			_begin_toss(match_state, 0, controller)
		for frame in 42:
			match_state.step()
		if scenario == 0:
			match_state.feed_motion(0, controller, 5, 1175)
		elif scenario != 1:
			_push(controller, 100.1)
			match_state.feed_motion(0, controller, 1, 1120 if scenario == 4 else 1175)
		if scenario == 2:
			match_state.expire_motion(1480)
		if scenario == 3:
			match_state.cancel_input(0, controller)
		match_state.command(0, false, 1120 if scenario == 4 else 1175)
		for frame in RSBallFlight.HZ:
			match_state.step()
		if scenario == 3:
			_check(match_state.rules.phase == Phase.SERVE_READY and match_state.flight.velocity() == Vector3.ZERO,
				"cancelled toss and old release cannot strike")
		else:
			_check(match_state.rules.point_serial == 1 and match_state.rules.point_winner == 1,
				"old, missing, stalled or short-hold input cannot trigger assisted serve (case %d)" % scenario)
	var match_state := RSTableTennisMatch.new()
	var controller := RSController.new()
	match_state.reset(11)
	_begin_toss(match_state, 0, controller)
	while match_state.rules.tick < match_state._ideal_tick + PEAK_LAG_TICKS:
		match_state.step()
	_add_swing(controller, 100.0)
	match_state.feed_motion(0, controller, 5, 1400)
	match_state.step()
	_check(match_state.rules.phase == Phase.SERVE_OWN and match_state.rules.hitter == 0,
		"new swing can serve in the descending toss window without B release")
	match_state.command(0, false, 1420)
	match_state.step()
	_check(match_state.rules.hitter == 0 and match_state.rules.point_serial == 0, "later release cannot double-serve")
	var own_bounce := false
	for frame in 2 * RSBallFlight.HZ:
		match_state.step()
		own_bounce = own_bounce or match_state.rules.phase == Phase.SERVE_RECEIVE
		if match_state.rules.phase == Phase.RALLY or match_state.rules.phase == Phase.POINT_OVER:
			break
	_check(own_bounce and match_state.rules.phase == Phase.RALLY, "sensor serve bounces on the proper halves")


func _timing_and_spin() -> void:
	var ideal := 100.0
	for i in 5:
		var m := RSTableTennisMatch.new()
		m.reset(11)
		m.rules.hit(0)
		m.rules.bounce(0)
		m.rules.bounce(1)
		m._ideal_tick = ideal
		m.rules.tick = 100
		var controller := RSController.new()
		var offsets := [-33.0, -19.0, 0.0, 19.0, 33.0]
		var kinds := [RSTableTennisMatch.Timing.EARLY, RSTableTennisMatch.Timing.EARLY, RSTableTennisMatch.Timing.GOOD,
			RSTableTennisMatch.Timing.LATE, RSTableTennisMatch.Timing.LATE]
		m.rules.tick = roundi(ideal + offsets[i] + PEAK_LAG_TICKS)
		_add_swing(controller, 100.0)
		m.feed_motion(1, controller, 5, 1000)
		_check(m.feedback(1) == kinds[i], "timing maps through early, ideal and late (case %d)" % i)
		_check((m._pending[1] != null) == (i > 0 and i < 4), "only peaks within ±0.12 seconds queue a shot (case %d)" % i)
		if i == 1:
			m.expire_motion(1300)
			_check(m._pending[1] == null, "silence cancels a waiting swing before contact")
	var delayed := RSTableTennisMatch.new()
	delayed.rules.tick = 100
	delayed._ideal_tick = ideal
	var arrival := RSTableTennisSwing.Strike.new()
	arrival.tick = 100.0
	arrival.received_tick = 105.0
	delayed._pending[1] = arrival
	_check(delayed._take_swing(1) == null and delayed._pending[1] == arrival,
		"simulation debt cannot consume a swing before the batch's delivery tick")
	delayed.rules.tick = 105
	_check(delayed._take_swing(1) == arrival and delayed._take_swing(1) == null,
		"the delivered swing is consumed exactly once")
	var up := _hit_fixture(0.28, 0.20)
	var down := _hit_fixture(-0.28, -0.20)
	var left := _hit_fixture(0.28, 0.20, true)
	var spin_up := up.flight.spin()
	var spin_down := down.flight.spin()
	_check(spin_up.x * spin_down.x < 0.0 and spin_up.y * spin_down.y < 0.0,
		"opposite peak pitch and wrist roll generate opposite physical spin")
	_check(up.swing_side(1) == RSSwingClassifier.Side.BACKHAND and left.swing_side(1) == RSSwingClassifier.Side.FOREHAND,
		"the ball's side of the virtual shoulder determines the stroke hand")
	_check(spin_up.is_equal_approx(left.flight.spin()), "mirrored equivalent motion produces equal physical spin")


static func _hit_fixture(pitch: float, roll: float, mirror := false) -> RSTableTennisMatch:
	var m := RSTableTennisMatch.new()
	m.reset(11)
	m.rules.hit(0)
	m.rules.bounce(0)
	m.rules.bounce(1)
	m.rules.tick = 100
	m._ideal_tick = 100.0
	m.flight.set_state(Vector3(0.14, 0.98, -1.15), Vector3(0.0, 0.5, -3.0))
	var controller := TestController.new()
	controller.mirror = mirror
	_add_swing(controller, 100.0, RSSwingClassifier.Side.FOREHAND, true, pitch, roll)
	m.feed_motion(1, controller, 5, 1000)
	m.step()
	return m


static func _assist(match_state: RSTableTennisMatch, side: int) -> void:
	var controller := RSController.new()
	_begin_toss(match_state, side, controller)
	for frame in 42:
		match_state.step()
	_push(controller, 100.0)
	match_state.feed_motion(side, controller, 1, 1175)
	match_state.command(side, false, 1175)


static func _begin_toss(match_state: RSTableTennisMatch, side: int, controller: RSController) -> void:
	_push(controller, 99.9)
	match_state.feed_motion(side, controller, 1, 1000)
	match_state.command(side, true, 1000)


static func _add_swing(controller: RSController, first: float, hand := RSSwingClassifier.Side.FOREHAND,
		forward := true, pitch := 0.0, roll := 0.0) -> void:
	var sign_y := 1.0 if hand == RSSwingClassifier.Side.FOREHAND else -1.0
	var direction := sign_y if forward else -sign_y
	_push(controller, first)
	_push(controller, first + 0.010, -0.55 * sign_y, 6.0 * direction)
	_push(controller, first + 0.022, -0.39 * sign_y, 9.0 * direction)
	_push(controller, first + 0.034, -0.27 * sign_y, 10.0 * direction, pitch, roll)
	_push(controller, first + 0.046, -0.17 * sign_y, 2.0 * direction)


static func _push(controller: RSController, stamp: float, yaw := 0.0, rate := 0.0, pitch := 0.0, roll := 0.0) -> void:
	var orientation := Quaternion.from_euler(Vector3(pitch, yaw, roll))
	if controller.left_handed():
		orientation = Quaternion(orientation.x, -orientation.y, -orientation.z, orientation.w)
		rate = -rate
	controller.push_sample(stamp, orientation, Vector3.UP * rate, Vector3.ZERO, Vector3.ZERO)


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
	_check(game.players.size() == game.demo and game.demo in [2, 4], "the demo keeps the requested participant count")
	game._start_countdown()
	game.phase = RSPartyGame.Phase.PLAY
	var server := game.match_state.rules.server
	var player: RSPartyGame.Player = game.ordered()[server]
	player.fake = false
	game._play_process(0.1)
	var controller: RSController = player.c
	_push(controller, 99.9)
	ControllerHub.samples_received.emit(controller, 1)
	game._player_button(player, RSController.BTN_B, true)
	_push(controller, 100.0)
	_push(controller, 100.01, -0.55, 6.0)
	_push(controller, 100.022, -0.39, 9.0)
	_push(controller, 100.034, -0.27, 10.0)
	ControllerHub.samples_received.emit(controller, 4)
	_check(game.match_state.tossed(), "real player B starts a toss through the shell")
	game.open_pause()
	var tick := game.match_state.rules.tick
	var ball := game.match_state.flight.position()
	_push(controller, 100.046, -0.17, 2.0)
	ControllerHub.samples_received.emit(controller, 1)
	for frame in 3:
		await get_tree().process_frame
	_check(get_tree().paused and game.match_state.rules.tick == tick and game.match_state.flight.position() == ball,
		"pause freezes the match clock and ball")
	game.ui.pause.close()
	ControllerHub.samples_received.emit(controller, 5)
	game._player_button(player, RSController.BTN_B, false)
	game._play_process(0.1)
	_check(not game.match_state.tossed() and game.match_state.flight.velocity() == Vector3.ZERO,
		"pause cancels the toss and a peak or release from before resume cannot serve")
	_push(controller, 100.060)
	ControllerHub.samples_received.emit(controller, 1)
	game._player_button(player, RSController.BTN_B, true)
	ControllerHub.controller_event.emit(controller, "recentered")
	_check(not game.match_state.tossed(), "recenter cancels the toss and buffered motion")
	_push(controller, 100.075)
	ControllerHub.samples_received.emit(controller, 1)
	game._player_button(player, RSController.BTN_B, true)
	controller.connected = false
	ControllerHub.controller_disconnected.emit(controller)
	_check(not game.match_state.tossed(), "disconnect cancels the active toss")
	controller.connected = true
	player.fake = true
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
