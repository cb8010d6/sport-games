class_name RSTableTennisMatch
extends RefCounted
## One singles match. +Z is side 0 and -Z is side 1. Ball physics and rules use the same 240 Hz clock.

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
const BOT_SERVE_DELAY := roundi(0.50 * RSBallFlight.HZ)
const BOT_MISS_CHANCE := 0.18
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

enum Timing { NONE, EARLY, GOOD, LATE }
const RUN_SPEED := 3.0 ## m/s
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
var _rng := RandomNumberGenerator.new()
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
var _bot_decided := false
var _previous := Vector3.ZERO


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


func reset(seed_value: int, first_server := 0) -> void:
	_rng.seed = seed_value
	rules.start(first_server)
	_debt = 0.0
	runners.fill(0.0)
	_last_hand.fill(-1)
	_feedback.fill(Timing.NONE)
	_sensors[0].invalidate()
	_sensors[1].invalidate()
	_begin_point()


func set_player(side: int, computer: bool, connected: bool) -> void:
	_bots[side] = int(computer)
	if _online[side] and not connected:
		cancel_input(side)
	_online[side] = int(connected)


func command(side: int, pressed: bool, now_ms := -1) -> void:
	## B tosses and may request the bounded assist. Rally contact is motion-only.
	if rules.finished or not _online[side] or _bots[side] \
			or rules.phase != RSTableTennisRules.Phase.SERVE_READY or side != rules.server:
		return
	if now_ms < 0:
		now_ms = Time.get_ticks_msec()
	if pressed:
		if not _tossing and _sensors[side].fresh(now_ms):
			_sensors[side].invalidate()
			_pressed_ms = now_ms
			_toss(side)
	elif _pressed_ms >= 0:
		if _tossing and now_ms - _pressed_ms >= ASSIST_HOLD_MS and _sensors[side].fresh(now_ms):
			_assist_until = rules.tick + ASSIST_WINDOW
		_pressed_ms = -1


func feed_motion(side: int, controller: RSController, count: int, now_ms: int) -> void:
	if rules.finished or not _online[side] or _bots[side]:
		return
	var sensor := _sensors[side]
	var epoch := sensor.epoch
	var strike := sensor.feed(controller, count, float(rules.tick) + _debt, now_ms)
	if sensor.epoch != epoch:
		_discard_motion(side)
	if strike != null:
		_offer_swing(side, strike)


func expire_motion(now_ms: int) -> void:
	for side in _sensors.size():
		var epoch := _sensors[side].epoch
		_sensors[side].expire(now_ms)
		if _sensors[side].epoch != epoch:
			_discard_motion(side)


func cancel_input(side: int, controller: RSController = null) -> void:
	_sensors[side].invalidate(controller)
	_discard_motion(side)
	if _tossing and side == rules.server:
		_tossing = false
		_park_ball()


func tossed() -> bool:
	return _tossing


func feedback(side: int) -> Timing:
	return (_feedback[side] as Timing) if rules.tick < _feedback_until[side] else Timing.NONE


func swing_side(side: int) -> int:
	## The virtual paddle belongs to the side of the shoulder where it met the ball.
	return _last_hand[side]


func _discard_motion(side: int) -> void:
	_pending[side] = null
	_feedback[side] = Timing.NONE
	if _tossing and side == rules.server:
		_pressed_ms = -1
		_assist_until = -1


func _offer_swing(side: int, strike: RSTableTennisSwing.Strike) -> void:
	var serving := _tossing and side == rules.server
	var receiving := (rules.phase in [RSTableTennisRules.Phase.SERVE_OWN, RSTableTennisRules.Phase.SERVE_RECEIVE,
		RSTableTennisRules.Phase.RALLY]) and rules.receiver == side
	if not (serving or receiving) or strike.tick < _shot_tick or not is_finite(_ideal_tick):
		return
	var offset := strike.tick - _ideal_tick
	var delivered_late := strike.received_tick > _ideal_tick + TIMING_WINDOW
	_feedback[side] = Timing.LATE if delivered_late else _timing(offset)
	_feedback_until[side] = rules.tick + FEEDBACK_TIME
	if absf(offset) <= TIMING_WINDOW and not delivered_late:
		_pending[side] = strike


static func _timing(offset: float) -> Timing:
	if offset < -IDEAL_WINDOW:
		return Timing.EARLY
	return Timing.LATE if offset > IDEAL_WINDOW else Timing.GOOD


func _take_swing(side: int) -> RSTableTennisSwing.Strike:
	var strike := _pending[side]
	if strike != null and rules.tick + CLOCK_EPS < strike.received_tick:
		return null
	_pending[side] = null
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


func render_ball() -> Vector3:
	return _previous.lerp(flight.position(), minf(_debt, 1.0))


func can_receive(side: int) -> bool:
	if rules.phase != RSTableTennisRules.Phase.RALLY or rules.receiver != side or rules.bounce_count != 1:
		return false
	var at := flight.position()
	return _return_zone(at, side) and absf(at.x - runners[side]) <= PADDLE_REACH


static func _return_zone(at: Vector3, side: int) -> bool:
	var depth := at.z * side_sign(side)
	return depth >= NEAR_END and depth <= FAR_END and at.y >= RETURN_MIN_Y and at.y <= RETURN_MAX_Y


static func side_sign(side: int) -> float:
	return 1.0 if side == 0 else -1.0


func _begin_point() -> void:
	_phase_tick = rules.tick
	_tossing = false
	_pressed_ms = -1
	_assist_until = -1
	_pending.fill(null)
	_ideal_tick = -INF
	_receive_x = INF
	_bot_decided = false
	_park_ball()


func _park_ball() -> void:
	var at := SERVE_POSITION * Vector3(1.0, 1.0, side_sign(rules.server))
	flight.set_state(at, Vector3.ZERO)
	_previous = at


func _toss(side: int) -> void:
	_tossing = true
	var at := SERVE_POSITION * Vector3(1.0, 1.0, side_sign(side))
	flight.set_state(at, Vector3.UP * sqrt(2.0 * RSBallFlight.GRAVITY * TOSS_HEIGHT))
	_shot_tick = rules.tick
	_ideal_tick = rules.tick + flight.time_to_height(SERVE_POSITION.y, LOOKAHEAD) * RSBallFlight.HZ


func _serve_tick() -> void:
	var side := rules.server
	if _bots[side] and not _tossing and rules.tick - _phase_tick >= BOT_SERVE_DELAY:
		_toss(side)
	if _tossing:
		var before := flight.position()
		var descending := flight.velocity().y < 0.0
		if descending and before.y <= SERVE_POSITION.y + SERVE_WINDOW:
			var strike := _take_swing(side)
			if _bots[side] or strike != null or _assist_until >= rules.tick:
				if _serve_ball(side, strike):
					_tossing = false
					_pressed_ms = -1
					_assist_until = -1
					rules.hit(side)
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


func _serve_ball(side: int, strike: RSTableTennisSwing.Strike) -> bool:
	var desired := SERVE_LAUNCH * Vector3(1.0, 1.0, side_sign(side))
	if strike == null:
		if _bots[side]:
			return _strike(desired)
		return _strike(Vector3.FORWARD * side_sign(side) * _mapped_speed(ASSIST_POWER))
	var twist := _spin_for(strike, side)
	var yaw := _yaw_for(strike) * side_sign(side)
	if not _strike(desired.normalized().rotated(Vector3.UP, yaw) * _mapped_speed(strike.power), twist):
		return false
	_record_hand(side, strike)
	return true


func _rally_tick() -> void:
	var at := flight.position()
	var side := rules.receiver
	if side >= 0:
		var lane := _receive_x if is_finite(_receive_x) else at.x
		var track := clampf(lane, -HALF_WIDTH - PADDLE_REACH, HALF_WIDTH + PADDLE_REACH)
		runners[side] = move_toward(runners[side], track, RUN_SPEED * STEP)
		if can_receive(side) and _online[side]:
			var strike := _take_swing(side)
			if (strike != null or _bot_will_hit(side, at)) and _return_ball(side, strike):
				if strike != null:
					_record_hand(side, strike)
				_bot_decided = false
				rules.hit(side)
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
	var side := rules.receiver
	if _bots[side]:
		return
	# Preview the same collisions and receiving permissions on detached copies. A short
	# ball may bounce twice before reaching the nominal contact plane.
	var preview := flight.copy()
	var ledger := RSTableTennisRules.new()
	ledger.start(rules.server)
	ledger.phase = rules.phase
	ledger.hitter = rules.hitter
	ledger.receiver = side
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
		var eligible := ledger.phase == RSTableTennisRules.Phase.RALLY and ledger.bounce_count == 1 and _return_zone(at, side)
		if not eligible:
			if first >= 0:
				break
			continue
		if first < 0:
			first = offset
		lanes.append(at.x)
		var miss := absf(at.z * side_sign(side) - CONTACT_DEPTH)
		if miss < best:
			best = miss
			ideal = offset
	if lanes.is_empty():
		return
	var margin := mini(roundi(IDEAL_WINDOW), (lanes.size() - 1) >> 1)
	var centre := clampi(ideal - first, margin, lanes.size() - 1 - margin)
	_ideal_tick = rules.tick + first + centre
	_receive_x = lanes[centre]


func _bot_will_hit(side: int, at: Vector3) -> bool:
	if not _bots[side] or _bot_decided or at.z * side_sign(side) < HALF_LENGTH * 0.8:
		return false
	_bot_decided = true
	return _rng.randf() >= BOT_MISS_CHANCE


func _return_ball(side: int, strike: RSTableTennisSwing.Strike) -> bool:
	var at := flight.position()
	var target := Vector3(-at.x * 0.18, TABLE_TOP, -side_sign(side) * HALF_LENGTH * 0.69)
	var distance := absf(target.z - at.z)
	if strike != null:
		target.x += distance * tan(_yaw_for(strike)) * side_sign(side)
	var flat := Vector3(target.x - at.x, 0.0, target.z - at.z)
	var speed := _mapped_speed(strike.power) if strike != null else 3.15 + flat.length() * 0.59
	var spin := _spin_for(strike, side) if strike != null else Vector3.ZERO
	var aimed := flight.aim(at, target, speed, spin, strike == null, 4)
	if aimed == Vector3.ZERO:
		aimed = flat.normalized() * 3.6 + Vector3.UP * 1.9 if strike == null \
			else flat.normalized() * speed * 0.8 + Vector3.UP * speed * 0.43
	return _strike(aimed, spin) if strike == null else _calibrated_strike(aimed, spin)


func _record_hand(side: int, strike: RSTableTennisSwing.Strike) -> void:
	var lateral := (flight.position().x - runners[side]) * side_sign(side)
	if strike.left_handed:
		lateral = -lateral
	if absf(lateral) >= HAND_DEAD_ZONE:
		_last_hand[side] = RSSwingClassifier.Side.FOREHAND if lateral > 0.0 else RSSwingClassifier.Side.BACKHAND
	elif _last_hand[side] < 0:
		_last_hand[side] = strike.hand


func _yaw_for(strike: RSTableTennisSwing.Strike) -> float:
	return TIMING_YAW * clampf((strike.tick - _ideal_tick) / TIMING_WINDOW, -1.0, 1.0)


static func _mapped_speed(power: float) -> float:
	return lerpf(SWING_SPEED_MIN, SWING_SPEED_MAX, power)


static func _spin_for(strike: RSTableTennisSwing.Strike, side: int) -> Vector3:
	var pitch := clampf(strike.pitch / FACE_ANGLE, -1.0, 1.0)
	var roll := clampf(strike.roll / FACE_ANGLE, -1.0, 1.0)
	return Vector3(-side_sign(side) * pitch * TOPSPIN_MAX, roll * SIDESPIN_MAX, 0.0)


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


func _finish_point() -> void:
	if rules.phase in [RSTableTennisRules.Phase.POINT_OVER, RSTableTennisRules.Phase.MATCH_OVER]:
		_phase_tick = rules.tick + 1
		_pending.fill(null)
		_pressed_ms = -1
		_assist_until = -1
