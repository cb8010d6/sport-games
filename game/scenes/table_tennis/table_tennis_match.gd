class_name RSTableTennisMatch
extends RefCounted
## One singles match. +Z is side 0 and -Z is side 1. Ball physics and rules use the same 240 Hz clock.

const STEP := RSBallFlight.STEP
const HALF_WIDTH := RSBallFlight.TABLE_SIZE.x * 0.5 ## m
const HALF_LENGTH := RSBallFlight.TABLE_SIZE.y * 0.5 ## m
const TABLE_TOP := RSBallFlight.TABLE_HEIGHT ## m
const TABLE_THICKNESS := 0.06 ## m
const SERVE_POSITION := Vector3(0.0, 1.04, HALF_LENGTH + 0.22) ## m in side 0 coordinates
const SERVE_LAUNCH := Vector3(0.0, -1.25, -4.60) ## m/s, conservative T1 assisted serve
const TOSS_HEIGHT := 0.20 ## m
const SERVE_WINDOW := 0.08 ## m above the original height, on the way down
const SERVE_TIMEOUT := 8 * RSBallFlight.HZ
const POINT_DELAY := roundi(0.8 * RSBallFlight.HZ)
const BOT_SERVE_DELAY := roundi(0.50 * RSBallFlight.HZ)
const BOT_MISS_CHANCE := 0.18
const RALLY_COMMAND_AGE := roundi(0.18 * RSBallFlight.HZ)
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
var _held := PackedByteArray([0, 0])
var _due := PackedInt32Array([-1, -1])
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
	_begin_point()


func set_player(side: int, computer: bool, connected: bool) -> void:
	_bots[side] = int(computer)
	_online[side] = int(connected)
	if not connected:
		cancel_input(side)


func command(side: int, pressed: bool) -> void:
	if rules.finished or not _online[side]:
		return
	if pressed:
		if _held[side]:
			return
		_held[side] = 1
		if rules.phase == RSTableTennisRules.Phase.SERVE_READY and side == rules.server and not _tossing:
			_toss(side)
		elif rules.phase == RSTableTennisRules.Phase.RALLY and side == rules.receiver:
			_due[side] = rules.tick + RALLY_COMMAND_AGE
	elif _held[side]:
		_held[side] = 0
		if _tossing and side == rules.server:
			_due[side] = rules.tick + RSBallFlight.HZ


func cancel_input(side: int) -> void:
	_held[side] = 0
	_due[side] = -1
	if _tossing and side == rules.server:
		_tossing = false
		_park_ball()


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
	var depth := at.z * side_sign(side)
	return depth >= NEAR_END and depth <= FAR_END and at.y >= RETURN_MIN_Y and at.y <= RETURN_MAX_Y \
		and absf(at.x - runners[side]) <= PADDLE_REACH


static func side_sign(side: int) -> float:
	return 1.0 if side == 0 else -1.0


func _begin_point() -> void:
	_phase_tick = rules.tick
	_tossing = false
	_held.fill(0)
	_due.fill(-1)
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


func _serve_tick() -> void:
	var side := rules.server
	if _bots[side] and not _tossing and rules.tick - _phase_tick >= BOT_SERVE_DELAY:
		_toss(side)
	if _tossing:
		var before := flight.position()
		var descending := flight.velocity().y < 0.0
		if descending and before.y <= SERVE_POSITION.y + SERVE_WINDOW \
				and (_bots[side] or _due[side] >= rules.tick):
			if _strike(SERVE_LAUNCH * Vector3(1.0, 1.0, side_sign(side))):
				_tossing = false
				_due[side] = -1
				rules.hit(side)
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


func _rally_tick() -> void:
	var at := flight.position()
	var side := rules.receiver
	if side >= 0:
		var track := clampf(at.x, -HALF_WIDTH - PADDLE_REACH, HALF_WIDTH + PADDLE_REACH)
		runners[side] = move_toward(runners[side], track, RUN_SPEED * STEP)
		if can_receive(side) and _online[side]:
			var swing := _due[side] >= rules.tick
			if _bots[side] and not _bot_decided and at.z * side_sign(side) >= HALF_LENGTH * 0.8:
				_bot_decided = true
				swing = _rng.randf() >= BOT_MISS_CHANCE
			if swing and _return_ball(side):
				_due[side] = -1
				_bot_decided = false
				rules.hit(side)
	flight.step()
	if not rules.finished and rules.phase != RSTableTennisRules.Phase.POINT_OVER:
		at = flight.position()
		if absf(at.x) > OUT_DISTANCE or absf(at.z) > OUT_DISTANCE or flight.resting:
			rules.out()
			_finish_point()


func _return_ball(side: int) -> bool:
	var at := flight.position()
	var target := Vector3(-at.x * 0.18, TABLE_TOP, -side_sign(side) * HALF_LENGTH * 0.69)
	var flat := Vector3(target.x - at.x, 0.0, target.z - at.z)
	var aimed := flight.aim(at, target, 3.15 + flat.length() * 0.59, Vector3.ZERO, true, 4)
	if aimed == Vector3.ZERO:
		aimed = flat.normalized() * 3.6 + Vector3.UP * 1.9
	return _strike(aimed)


func _strike(desired: Vector3) -> bool:
	# The button selects a virtual racket motion. The common collision response supplies the
	# actual outgoing velocity, spin and energy transfer for this moving racket.
	var current := flight.velocity()
	var change := desired - current
	if change.is_zero_approx():
		return false
	var face := change.normalized()
	var contact := flight.position() - face * flight.ball.radius
	return flight.hit(contact, face, current + change * RACKET_DRIVE, _racket)


func _contact(kind: int, id: StringName, at: Vector3, _speed: float) -> void:
	if _tossing or rules.finished or rules.phase == RSTableTennisRules.Phase.POINT_OVER:
		return
	if kind != RSBallFlight.CONTACT_SURFACE:
		rules.net()
	elif (id == &"table" or id == &"table_side") and at.y > TABLE_TOP:
		rules.bounce(0 if at.z >= 0.0 else 1)
	else:
		rules.out()
	_finish_point()


func _finish_point() -> void:
	if rules.phase in [RSTableTennisRules.Phase.POINT_OVER, RSTableTennisRules.Phase.MATCH_OVER]:
		_phase_tick = rules.tick + 1
		_due.fill(-1)
