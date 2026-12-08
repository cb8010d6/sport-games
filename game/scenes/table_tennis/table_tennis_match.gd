class_name RSTableTennisMatch
extends RefCounted
## Match simulation. +Z is team 0 and -Z is team 1. Ball physics and rules use the same 240 Hz clock.

const STEP := RSBallFlight.STEP
const HALF_WIDTH := RSBallFlight.TABLE_SIZE.x * 0.5 ## m
const HALF_LENGTH := RSBallFlight.TABLE_SIZE.y * 0.5 ## m
const TABLE_TOP := RSBallFlight.TABLE_HEIGHT ## m
const TABLE_THICKNESS := 0.06 ## m
const SERVE_POSITION := Vector3(0.0, 1.04, HALF_LENGTH + 0.22) ## m in side 0 coordinates
const SERVE_LAUNCH := Vector3(0.0, -1.25, -4.60) ## m/s, existing bot serve and live swing direction
const TOSS_HEIGHT := 0.20 ## m
const SERVE_WINDOW := 0.08 ## m above the original height, on the way down
const SERVE_TIMEOUT := 8 * RSBallFlight.HZ
const POINT_DELAY := roundi(0.8 * RSBallFlight.HZ)
const RECONNECT_GRACE := 5 * RSBallFlight.HZ
const BOT_SERVE_DELAY := roundi(0.50 * RSBallFlight.HZ)
const ASSIST_HOLD_MS := 150
const ASSIST_POWER := 0.35 ## normalized stroke strength, with no spin request
const ASSIST_WINDOW := roundi(0.35 * RSBallFlight.HZ) ## fixed ticks after B release
const TIMING_WINDOW := 0.12 * RSBallFlight.HZ ## fixed ticks either side of the projected contact
const IDEAL_WINDOW := 0.04 * RSBallFlight.HZ ## fixed ticks either side of the projected contact
const FEEDBACK_TIME := roundi(0.65 * RSBallFlight.HZ)
const CONTACT_DEPTH := HALF_LENGTH * 0.84 ## m from the net, projected racket contact plane
const LOOKAHEAD := 2.0 ## s of shared ball prediction
const SWING_SPEED_MIN := 2.0 ## m/s
const SWING_SPEED_MAX := 8.0 ## m/s
const TIMING_YAW := deg_to_rad(20.0) ## maximum lateral angle
const FACE_ANGLE := deg_to_rad(30.0) ## pitch or roll at the full spin request
const TOPSPIN_MAX := 80.0 ## rad/s
const SIDESPIN_MAX := 50.0 ## rad/s
const HAND_DEAD_ZONE := 0.08 ## m about the virtual shoulder
const SPIN_DRIVE := 2.0 ## tangent speed multiplier for the racket/ball slip response

enum Timing { NONE, EARLY, GOOD, LATE, WAIT }
const RUN_SPEED := 3.0 ## m/s
const PARTNER_CLEARANCE := 0.78 ## m between active and yielding paddles
const PADDLE_REACH := 0.48 ## m of horizontal reach from the player
const NEAR_END := 0.55 ## m from the net, start of the return zone
const FAR_END := 2.30 ## m from the net, end of the return zone
const RETURN_MIN_Y := 0.78 ## m
const RETURN_MAX_Y := 1.44 ## m
const OUT_DISTANCE := 4.0 ## m from table centre, floor also ends a shot
const RACKET_DRIVE := 0.55 ## virtual racket advances along the requested change in velocity
const CLOCK_EPS := 1e-9 ## tolerance in units of ticks

var rules := RSTableTennisRules.new()
var flight := RSBallFlight.new(RSBallFlight.ball_table_tennis())
var runners := PackedFloat32Array([0.0, 0.0])
var _racket := RSBallFlight.racket_table_tennis()
var _bots_ai: Array[RSTableTennisBot] = []
var _bot_plan: RSTableTennisBot.Plan = null
var _debt := 0.0
var _phase_tick := 0
var _tossing := false
var _pressed_ms := -1
var _assist_until := -1
var _sensors: Array[RSTableTennisSwing] = [RSTableTennisSwing.new(), RSTableTennisSwing.new()]
var _pending: Array[RSTableTennisSwing.Strike] = [null, null]
var _feedback := PackedInt32Array([Timing.NONE, Timing.NONE])
var _feedback_until := PackedInt32Array([0, 0])
var _last_hand := PackedInt32Array([-1, -1])
var _ideal_tick := -INF
var _receive_x := INF
var _shot_tick := 0
var _bots := PackedByteArray([0, 0])
var _online := PackedByteArray([1, 1])
var _disconnect_until := PackedInt32Array([-1, -1])
var _waiting := false
var _bot_decided := false
var _previous := Vector3.ZERO
var _last_hitter := -1
var _last_speed := 0.0
## Stats of the open point, then of the last finished one (for the highlight picker).
var point_hits := 0 ## legal contacts so far, the serve included
var point_start_tick := -1 ## tick of the serve contact, -1 before it
var last_point := {"hits": 0, "smash": false, "start": -1, "end": -1, "winner": -1}


func _init() -> void:
	flight.add_table_tennis_table(Vector3.ZERO)
	var sides := RSBallFlight.surface_table()
	var middle := TABLE_TOP - TABLE_THICKNESS * 0.5
	for side in [-1.0, 1.0]:
		flight.add_plane(&"table_side", sides, Vector3(side * HALF_WIDTH, middle, 0.0),
			Vector3.RIGHT * side, Vector2(HALF_LENGTH, TABLE_THICKNESS * 0.5), Vector3.FORWARD)
		flight.add_plane(&"table_side", sides, Vector3(0.0, middle, side * HALF_LENGTH),
			Vector3.BACK * side, Vector2(HALF_WIDTH, TABLE_THICKNESS * 0.5), Vector3.RIGHT)
	flight.contacted.connect(_contact)


func reset(seed_value: int, first_server := 0, size := 1) -> void:
	rules.start(first_server, size)
	_debt = 0.0
	var count := size * 2
	runners.resize(count)
	_pending.resize(count)
	_feedback.resize(count)
	_feedback_until.resize(count)
	_last_hand.resize(count)
	_bots.resize(count)
	_online.resize(count)
	_disconnect_until.resize(count)
	_sensors.clear()
	_bots_ai.clear()
	last_point = {"hits": 0, "smash": false, "start": -1, "end": -1, "winner": -1}
	for player in count:
		_sensors.append(RSTableTennisSwing.new())
		_bots_ai.append(RSTableTennisBot.new(seed_value, player))
		runners[player] = (1.0 if player < 2 else -1.0) * side_sign(player) * PARTNER_CLEARANCE if size == 2 else 0.0
	_last_hand.fill(-1)
	_feedback.fill(Timing.NONE)
	_bots.fill(0)
	_online.fill(1)
	_disconnect_until.fill(-1)
	_waiting = false
	_begin_point()


func configure_bot(participant: int, tier: RSTableTennisBot.Level, error_scale: float, ability: float) -> void:
	## Call after reset(). Demo, filler and party computers keep the normal tier.
	_bots_ai[participant].configure(tier, error_scale, ability)


func bot(participant: int) -> RSTableTennisBot:
	return _bots_ai[participant]


func set_player(participant: int, computer: bool, connected: bool) -> void:
	_bots[participant] = int(computer)
	if _online[participant] and not connected and not computer:
		_waiting = true
		_disconnect_until[participant] = rules.tick + RECONNECT_GRACE
		# Abandon the input, not the ball position. Grace holds the current snapshot.
		_tossing = false
		_pressed_ms = -1
		_assist_until = -1
		for player in _sensors.size():
			_sensors[player].invalidate()
			_discard_motion(player)
	if connected:
		_disconnect_until[participant] = -1
	_online[participant] = int(connected)


func command(participant: int, pressed: bool, now_ms := -1) -> void:
	## B tosses and may request the bounded assist. Rally contact is motion-only.
	if rules.finished or _waiting or not _online[participant] or _bots[participant]:
		return
	if rules.phase != RSTableTennisRules.Phase.SERVE_READY or participant != rules.server:
		if pressed and _doubles() and rules.phase == RSTableTennisRules.Phase.SERVE_READY:
			_show_feedback(participant, Timing.WAIT)
		return
	if now_ms < 0:
		now_ms = Time.get_ticks_msec()
	if pressed:
		if not _tossing and _sensors[participant].fresh(now_ms):
			_sensors[participant].invalidate()
			_pressed_ms = now_ms
			_toss(participant)
	elif _pressed_ms >= 0:
		if _tossing and now_ms - _pressed_ms >= ASSIST_HOLD_MS and _sensors[participant].fresh(now_ms):
			_assist_until = rules.tick + ASSIST_WINDOW
		_pressed_ms = -1


func feed_motion(participant: int, controller: RSController, count: int, now_ms: int) -> void:
	if rules.finished or _waiting or not _online[participant] or _bots[participant]:
		return
	var sensor := _sensors[participant]
	var epoch := sensor.epoch
	var strike := sensor.feed(controller, count, float(rules.tick) + _debt, now_ms)
	if sensor.epoch != epoch:
		_discard_motion(participant)
	if strike != null:
		_offer_swing(participant, strike)


func expire_motion(now_ms: int) -> void:
	for participant in _sensors.size():
		var epoch := _sensors[participant].epoch
		_sensors[participant].expire(now_ms)
		if _sensors[participant].epoch != epoch:
			_discard_motion(participant)


func cancel_input(participant: int, controller: RSController = null) -> void:
	_sensors[participant].invalidate(controller)
	_discard_motion(participant)
	if _tossing and participant == rules.server:
		_tossing = false
		_park_ball()


func tossed() -> bool:
	return _tossing


func waiting_for_reconnect() -> bool:
	return _waiting


func feedback(participant: int) -> Timing:
	return (_feedback[participant] as Timing) if rules.tick < _feedback_until[participant] else Timing.NONE


func swing_side(participant: int) -> int:
	## The virtual paddle belongs to the side of the shoulder where it met the ball.
	return _last_hand[participant]


func _discard_motion(participant: int) -> void:
	_pending[participant] = null
	_feedback[participant] = Timing.NONE
	if _tossing and participant == rules.server:
		_pressed_ms = -1
		_assist_until = -1


func _offer_swing(participant: int, strike: RSTableTennisSwing.Strike) -> void:
	var serving := _tossing and participant == rules.server
	var receiving := (rules.phase in [RSTableTennisRules.Phase.SERVE_OWN, RSTableTennisRules.Phase.SERVE_RECEIVE,
		RSTableTennisRules.Phase.RALLY]) and rules.receiver == participant
	if _doubles() and rules.phase < RSTableTennisRules.Phase.POINT_OVER and not (serving or receiving):
		var expected := rules.server if rules.phase == RSTableTennisRules.Phase.SERVE_READY else rules.receiver
		if participant != expected:
			_show_feedback(participant, Timing.WAIT)
		return
	if not (serving or receiving) or strike.tick < _shot_tick or not is_finite(_ideal_tick):
		return
	var offset := strike.tick - _ideal_tick
	var delivered_late := strike.received_tick > _ideal_tick + TIMING_WINDOW
	_show_feedback(participant, Timing.LATE if delivered_late else _timing(offset))
	if absf(offset) <= TIMING_WINDOW and not delivered_late:
		_pending[participant] = strike


func _show_feedback(player: int, timing: Timing) -> void:
	_feedback[player] = timing
	_feedback_until[player] = rules.tick + FEEDBACK_TIME


static func _timing(offset: float) -> Timing:
	if offset < -IDEAL_WINDOW:
		return Timing.EARLY
	return Timing.LATE if offset > IDEAL_WINDOW else Timing.GOOD


func _take_swing(participant: int) -> RSTableTennisSwing.Strike:
	var strike := _pending[participant]
	if strike != null and rules.tick + CLOCK_EPS < strike.received_tick:
		return null
	_pending[participant] = null
	if rules.tick > _ideal_tick + TIMING_WINDOW:
		return null
	return strike


func advance(delta: float) -> void:
	if rules.finished or not is_finite(delta) or delta < 0.0:
		return
	_debt += delta * RSBallFlight.HZ
	var count := mini(floori(_debt + CLOCK_EPS), RSBallFlight.MAX_FRAME_STEPS)
	_debt = maxf(0.0, _debt - count)
	for _i in count:
		step()
		if rules.finished:
			_debt = 0.0
			break


func step() -> void:
	if rules.finished:
		return
	if _waiting and _reconnect_tick():
		rules.step()
		return
	_previous = flight.position()
	match rules.phase:
		RSTableTennisRules.Phase.POINT_OVER:
			if rules.tick - _phase_tick >= POINT_DELAY:
				rules.next_point()
				_begin_point()
		RSTableTennisRules.Phase.SERVE_READY:
			_serve_tick()
		_:
			_rally_tick()
	rules.step()


func _reconnect_tick() -> bool:
	var missing := false
	var present_human := false
	var forfeits := 0
	var boundary := rules.tick + 1
	for player in _online.size():
		if _bots[player]:
			continue
		if _online[player]:
			present_human = true
		elif _disconnect_until[player] >= 0:
			missing = true
			if boundary >= _disconnect_until[player]:
				forfeits |= 1 << RSTableTennisRules.side_of(player)
	if not missing:
		_waiting = false
		rules.replay_point()
		_begin_point()
		return false
	if forfeits == 3 or (not present_human and (forfeits != 0 or boundary == RSTableTennisRules.MATCH_TICKS)):
		rules.abandon()
	elif forfeits != 0:
		rules.forfeit(0 if forfeits == 1 else 1)
	return true


func render_ball() -> Vector3:
	if _waiting:
		return flight.position()
	return _previous.lerp(flight.position(), minf(_debt, 1.0))


func can_receive(participant: int) -> bool:
	if _waiting or rules.phase != RSTableTennisRules.Phase.RALLY or rules.receiver != participant or rules.bounce_count != 1:
		return false
	var at := flight.position()
	return _return_zone(at, participant) and absf(at.x - runners[participant]) <= PADDLE_REACH


static func _return_zone(at: Vector3, participant: int) -> bool:
	var depth := at.z * side_sign(participant)
	return depth >= NEAR_END and depth <= FAR_END and at.y >= RETURN_MIN_Y and at.y <= RETURN_MAX_Y


static func side_sign(player: int) -> float:
	return RSTeams.side(RSTableTennisRules.side_of(player))


func _doubles() -> bool:
	return runners.size() > 2


func _position_paddles(player: int, lane: float) -> void:
	runners[player] = move_toward(runners[player], lane, RUN_SPEED * STEP)
	if _doubles():
		var partner := player ^ 2
		var direction := signf(runners[partner] - runners[player])
		if is_zero_approx(direction):
			direction = side_sign(player) * (1.0 if partner < 2 else -1.0)
		var clear_lane := (absf(runners[player]) + PARTNER_CLEARANCE) * direction if runners[player] * direction > 0.0 \
			else PARTNER_CLEARANCE * direction
		runners[partner] = move_toward(runners[partner], clear_lane, RUN_SPEED * STEP)


func _begin_point() -> void:
	_phase_tick = rules.tick
	_tossing = false
	_pressed_ms = -1
	_assist_until = -1
	_pending.fill(null)
	_feedback.fill(Timing.NONE)
	_ideal_tick = -INF
	_receive_x = INF
	_bot_decided = false
	_bot_plan = null
	_last_hitter = -1
	_last_speed = 0.0
	point_hits = 0
	point_start_tick = -1
	_park_ball()


func _park_ball() -> void:
	var at := SERVE_POSITION * Vector3(1.0, 1.0, side_sign(rules.server))
	flight.set_state(at, Vector3.ZERO)
	_previous = at


func _toss(participant: int) -> void:
	_tossing = true
	var at := SERVE_POSITION * Vector3(1.0, 1.0, side_sign(participant))
	flight.set_state(at, Vector3.UP * sqrt(2.0 * RSBallFlight.GRAVITY * TOSS_HEIGHT))
	_shot_tick = rules.tick
	_ideal_tick = rules.tick + flight.time_to_height(SERVE_POSITION.y, LOOKAHEAD) * RSBallFlight.HZ


func _serve_tick() -> void:
	var participant := rules.server
	if _doubles():
		_position_paddles(participant, 0.0)
	if _bots[participant] and not _tossing and rules.tick - _phase_tick >= BOT_SERVE_DELAY:
		_toss(participant)
	if _tossing:
		var before := flight.position()
		var descending := flight.velocity().y < 0.0
		if descending and before.y <= SERVE_POSITION.y + SERVE_WINDOW:
			var strike := _take_swing(participant)
			if _bots[participant] or strike != null or _assist_until >= rules.tick:
				if _serve_ball(participant, strike):
					_tossing = false
					_pressed_ms = -1
					_assist_until = -1
					rules.hit(participant)
					_note_hit(participant)
					_forecast_return()
					flight.step()
					return
		flight.step()
		if flight.position().y < SERVE_POSITION.y - SERVE_WINDOW:
			_tossing = false
			rules.serve_timeout()
			_finish_point()
	elif rules.tick - _phase_tick + 1 >= SERVE_TIMEOUT:
		rules.serve_timeout()
		_finish_point()


func _serve_ball(participant: int, strike: RSTableTennisSwing.Strike) -> bool:
	var desired := SERVE_LAUNCH * Vector3(1.0, 1.0, side_sign(participant))
	if strike == null:
		if _bots[participant]:
			return _strike(desired)
		return _strike(Vector3.FORWARD * side_sign(participant) * _mapped_speed(ASSIST_POWER))
	var twist := _spin_for(strike, participant)
	var yaw := _yaw_for(strike) * side_sign(participant)
	if not _strike(desired.normalized().rotated(Vector3.UP, yaw) * _mapped_speed(strike.power), twist):
		return false
	_record_hand(participant, strike)
	return true


func _rally_tick() -> void:
	var at := flight.position()
	var participant := rules.receiver
	if participant >= 0:
		var lane := _receive_x if is_finite(_receive_x) else at.x
		var track := clampf(lane, -HALF_WIDTH - PADDLE_REACH, HALF_WIDTH + PADDLE_REACH)
		_position_paddles(participant, track)
		if can_receive(participant) and _online[participant]:
			var strike := _take_swing(participant)
			if (strike != null or _bot_will_hit(participant, at)) and _return_ball(participant, strike):
				if strike != null:
					_record_hand(participant, strike)
				_bot_decided = false
				rules.hit(participant)
				_note_hit(participant)
				_forecast_return()
	flight.step()
	if not rules.finished and rules.phase != RSTableTennisRules.Phase.POINT_OVER:
		at = flight.position()
		if absf(at.x) > OUT_DISTANCE or absf(at.z) > OUT_DISTANCE or flight.resting:
			rules.out()
			_finish_point()


func _forecast_return() -> void:
	_pending.fill(null)
	_shot_tick = rules.tick
	_ideal_tick = -INF
	_receive_x = INF
	var participant := rules.receiver
	if _feedback[participant] == Timing.WAIT:
		_feedback[participant] = Timing.NONE
	if _bots[participant]:
		return
	# Preview the same collisions and receiving permissions on detached copies. A short
	# ball may bounce twice before reaching the nominal contact plane.
	var preview := flight.copy()
	var ledger := RSTableTennisRules.new()
	ledger.start(RSTableTennisRules.side_of(rules.server), runners.size() >> 1)
	ledger.server = rules.server
	ledger.phase = rules.phase
	ledger.hitter = rules.hitter
	ledger.receiver = participant
	preview.emit_events = true
	preview.contacted.connect(func(kind: int, id: StringName, at: Vector3, _speed: float) -> void:
		_apply_contact(ledger, kind, id, at))
	var first := -1
	var ideal := -1
	var best := INF
	var lanes := PackedFloat32Array()
	for offset in range(1, roundi(LOOKAHEAD * RSBallFlight.HZ) + 1):
		preview.step()
		if ledger.phase == RSTableTennisRules.Phase.POINT_OVER:
			break
		var at := preview.position()
		var eligible := ledger.phase == RSTableTennisRules.Phase.RALLY and ledger.bounce_count == 1 and _return_zone(at, participant)
		if not eligible:
			if first >= 0:
				break
			continue
		if first < 0:
			first = offset
		lanes.append(at.x)
		var miss := absf(at.z * side_sign(participant) - CONTACT_DEPTH)
		if miss < best:
			best = miss
			ideal = offset
	if lanes.is_empty():
		return
	var margin := mini(roundi(IDEAL_WINDOW), (lanes.size() - 1) >> 1)
	var centre := clampi(ideal - first, margin, lanes.size() - 1 - margin)
	_ideal_tick = rules.tick + first + centre
	_receive_x = lanes[centre]


func _bot_will_hit(participant: int, at: Vector3) -> bool:
	if not _bots[participant] or _bot_decided or at.z * side_sign(participant) < HALF_LENGTH * 0.8:
		return false
	var brain := _bots_ai[participant]
	if rules.tick - _shot_tick < brain.reaction_ticks():
		return false # Still reacting: a ball that leaves the window meanwhile is missed.
	_bot_decided = true
	_bot_plan = brain.decide(at.y)
	return _bot_plan.hit


func _return_ball(participant: int, strike: RSTableTennisSwing.Strike) -> bool:
	var at := flight.position()
	var target := Vector3(-at.x * 0.18, TABLE_TOP, -side_sign(participant) * HALF_LENGTH * 0.69)
	var distance := absf(target.z - at.z)
	var plan := _bot_plan if strike == null else null
	if strike != null:
		target.x += distance * tan(_yaw_for(strike)) * side_sign(participant)
	elif plan != null:
		target.x = clampf(target.x + plan.offset.x, -HALF_WIDTH, HALF_WIDTH)
		target.z -= plan.offset.y * side_sign(participant)
	var flat := Vector3(target.x - at.x, 0.0, target.z - at.z)
	var speed := _mapped_speed(strike.power) if strike != null else 3.15 + flat.length() * 0.59
	var spin := _spin_for(strike, participant) if strike != null else Vector3.ZERO
	var lob := strike == null
	if plan != null:
		spin = Vector3(-side_sign(participant) * plan.spin * TOPSPIN_MAX, 0.0, 0.0) # topspin
		if plan.smash:
			speed = RSTableTennisBot.SMASH_SPEED
			lob = false
	var aimed := flight.aim(at, target, speed, spin, lob, 4)
	if aimed == Vector3.ZERO:
		aimed = flat.normalized() * 3.6 + Vector3.UP * 1.9 if strike == null \
			else flat.normalized() * speed * 0.8 + Vector3.UP * speed * 0.43
	return _strike(aimed, spin) if strike == null else _calibrated_strike(aimed, spin)


func _record_hand(participant: int, strike: RSTableTennisSwing.Strike) -> void:
	var lateral := (flight.position().x - runners[participant]) * side_sign(participant)
	if strike.left_handed:
		lateral = -lateral
	if absf(lateral) >= HAND_DEAD_ZONE:
		_last_hand[participant] = RSSwingClassifier.Side.FOREHAND if lateral > 0.0 else RSSwingClassifier.Side.BACKHAND
	elif _last_hand[participant] < 0:
		_last_hand[participant] = strike.hand


func _yaw_for(strike: RSTableTennisSwing.Strike) -> float:
	return TIMING_YAW * clampf((strike.tick - _ideal_tick) / TIMING_WINDOW, -1.0, 1.0)


static func _mapped_speed(power: float) -> float:
	return lerpf(SWING_SPEED_MIN, SWING_SPEED_MAX, power)


static func _spin_for(strike: RSTableTennisSwing.Strike, participant: int) -> Vector3:
	var pitch := clampf(strike.pitch / FACE_ANGLE, -1.0, 1.0)
	var roll := clampf(strike.roll / FACE_ANGLE, -1.0, 1.0)
	return Vector3(-side_sign(participant) * pitch * TOPSPIN_MAX, roll * SIDESPIN_MAX, 0.0)


func _calibrated_strike(aimed: Vector3, spin: Vector3) -> bool:
	# aim() plans the ball after contact. Solve the virtual racket against the common
	# impact model on a copy so dwell and incoming spin do not shift that target.
	var preview := flight.copy()
	var original := preview.snapshot()
	var desired := aimed
	const VELOCITY_TOLERANCE := 0.01 ## m/s
	for _attempt in 4:
		preview.restore(original)
		if not _strike(desired, spin, preview):
			return false
		var difference := aimed - preview.velocity()
		if difference.length_squared() < VELOCITY_TOLERANCE * VELOCITY_TOLERANCE:
			break
		desired += difference
	return _strike(desired, spin)


func _strike(desired: Vector3, spin := Vector3.ZERO, ball: RSBallFlight = null) -> bool:
	# Use the common racket response for contact, energy transfer and tangential slip.
	if ball == null:
		ball = flight
	var current := ball.velocity()
	var change := desired - current
	if change.is_zero_approx():
		return false
	var face := change.normalized()
	var contact := ball.position() - face * ball.ball.radius
	var brush := face.cross(spin) * ball.ball.radius * SPIN_DRIVE
	return ball.hit(contact, face, current + change * RACKET_DRIVE + brush, _racket)


func _contact(kind: int, id: StringName, at: Vector3, _speed: float) -> void:
	if _tossing or rules.finished or rules.phase == RSTableTennisRules.Phase.POINT_OVER:
		return
	_apply_contact(rules, kind, id, at)
	_finish_point()


static func _apply_contact(ledger: RSTableTennisRules, kind: int, id: StringName, at: Vector3) -> void:
	if kind != RSBallFlight.CONTACT_SURFACE:
		ledger.net()
	elif (id == &"table" or id == &"table_side") and at.y > TABLE_TOP:
		ledger.bounce(0 if at.z >= 0.0 else 1)
	else:
		ledger.out()


func _note_hit(participant: int) -> void:
	if rules.phase >= RSTableTennisRules.Phase.POINT_OVER:
		return
	if point_hits == 0:
		point_start_tick = rules.tick
	point_hits += 1
	_last_hitter = participant
	_last_speed = flight.velocity().length()


func _finish_point() -> void:
	if rules.phase in [RSTableTennisRules.Phase.POINT_OVER, RSTableTennisRules.Phase.MATCH_OVER]:
		var winner := -1 if rules.is_let else rules.point_winner
		var smash := _last_hitter >= 0 and winner == RSTableTennisRules.side_of(_last_hitter) \
			and point_hits > 1 and _last_speed >= RSTableTennisHighlight.SMASH_SPEED
		last_point = {"hits": point_hits, "smash": smash, "start": point_start_tick, "end": rules.tick, "winner": winner}
		_phase_tick = rules.tick + 1
		_pending.fill(null)
		_pressed_ms = -1
		_assist_until = -1
