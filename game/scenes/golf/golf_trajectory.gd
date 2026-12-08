class_name RSGolfTrajectory
extends RefCounted
## A stroke's authoritative fixed-step samples. Preflight runs in short slices before the first
## visible movement. Score events still land on their original 120 Hz tick. One buffer per slot.

const CAPACITY := RSGolfBall.MAX_TICKS + 1
const SLICE_STEPS := 160
const TICK_BUDGET_USEC := 5200 ## shared by all preparing shots in one 120 Hz game tick

var elapsed := 0
var length := -1 ## terminal sample index; -1 while building
var heading := Vector3.FORWARD
var rolling_start := false
var _front := 0
var _hold := 0
var _result := -1
var _positions := PackedVector3Array()
var _velocities := PackedVector3Array()
var _spins := PackedVector3Array()
var _modes := PackedByteArray()


func begin(ball: RSGolfBall) -> void:
	if _positions.is_empty():
		_positions.resize(CAPACITY)
		_velocities.resize(CAPACITY)
		_spins.resize(CAPACITY)
		_modes.resize(CAPACITY)
	elapsed = 0
	length = -1
	_hold = 0
	_front = 0
	_result = -1
	rolling_start = ball.mode == RSGolfBall.Mode.ROLL
	var flat := Vector3(ball.velocity.x, 0.0, ball.velocity.z)
	heading = flat.normalized() if flat.length_squared() > 1e-8 else Vector3.FORWARD
	_save(ball)
	_build_slice(ball, 0) # Prime the timeline, including possible first-tick cup entries.


func _save(ball: RSGolfBall) -> void:
	_positions[_front] = ball.position
	_velocities[_front] = ball.velocity
	_spins[_front] = ball.spin
	_modes[_front] = ball.mode


func _read(ball: RSGolfBall, i: int) -> void:
	ball.age_ticks = i
	ball.previous_position = _positions[maxi(0, i - 1)]
	ball.position = _positions[i]
	ball.velocity = _velocities[i]
	ball.spin = _spins[i]
	ball.mode = _modes[i] as RSGolfBall.Mode
	ball.outcome = _result if i == length else -1


func _build_slice(ball: RSGolfBall, budget_usec: int) -> void:
	# The solver's private contact, recovery path and friction state stay at the frontier.
	# Only its public sample is rewound for presentation. Each physical step runs once.
	_read(ball, _front)
	var until := Time.get_ticks_usec() + budget_usec
	for i in SLICE_STEPS:
		ball.step()
		_front += 1
		_save(ball)
		if not ball.active():
			length = _front
			_result = ball.outcome
			break
		# Two samples ahead per rule tick guarantee the result is known before it is due.
		if i >= 1 and Time.get_ticks_usec() >= until:
			break
	_read(ball, 0)


func advance(ball: RSGolfBall, budget_usec := TICK_BUDGET_USEC) -> void:
	elapsed += 1
	if length < 0:
		_build_slice(ball, budget_usec)
		_hold = elapsed
	if length >= 0:
		_read(ball, floori(display_tick(1.0)))


func stop_at_elapsed(ball: RSGolfBall) -> void:
	_read(ball, mini(elapsed, _front))


func display_tick(alpha: float) -> float:
	if length < 0:
		return 0.0
	var time := elapsed - 1.0 + clampf(alpha, 0.0, 1.0)
	return clampf((time - _hold) * length / maxf(1.0, length - _hold), 0.0, length)


func current_mode() -> RSGolfBall.Mode:
	return _modes[mini(elapsed, _front)] as RSGolfBall.Mode


func position_at(tick: float) -> Vector3:
	var i := floori(tick)
	return _positions[i].lerp(_positions[mini(i + 1, _front)], tick - i)
