class_name RSGolfSwing
extends RefCounted
## One B hold, mapped from signed forward motion. Fresh samples after release may settle the detector
## but cannot change the stroke or turn an uncommitted backswing into a shot.

enum Failure { NONE, SHORT_HOLD, NO_SWING, EARLY_RELEASE, STALE, HOLD_LIMIT, CANCELLED, NO_TARGET }

const MIN_HOLD := 0.15 ## s
const MAX_HOLD := 4.0
const MAX_SILENCE := 0.3
const RELEASE_WAIT := 0.25
const FULL_START := 2.8 ## rad/s of forward rotation
const FULL_MAX := 12.0
const PUTT_START := 0.48
const PUTT_MAX := 4.0
const FULL_TRAVEL := 0.13 ## rad of forward travel above the start threshold
const PUTT_TRAVEL := 0.035
const ANIMATION_NOISE := 0.10 ## rad/s
const FULL_ARC := 1.20 ## rad per full backswing/follow-through
const PUTT_ARC := 0.38
const MAX_TWIST := PI / 6.0
const MAX_YAW := deg_to_rad(5.0)
const MAX_PUTT_YAW := deg_to_rad(2.5)
const MAX_SIDE_SPIN := 60.0 ## rad/s

var output := Vector3.ZERO ## power, yaw (rad), side spin (rad/s)
var failure := Failure.NONE
var power_preview := 0.0
var pose_arc := 0.0 ## signed procedural pose, -1 = top, 0 = address, +1 = finish
var delivering := false
var _detector: RSSwingDetector
var _putt := false
var _age := 0.0
var _quiet := 0.0
var _pressed_at := 0.0
var _latest_sample := 0.0
var _released := false
var _roll_start := 0.0
var _twist := 0.0
var _peak := 0.0
var _forward_travel := 0.0
var _had_backswing := false


func active() -> bool:
	return _detector != null


func released() -> bool:
	return _released


func begin(controller: RSController, putt: bool) -> void:
	cancel()
	_putt = putt
	_age = 0.0
	_quiet = 0.0
	_pressed_at = controller.sample_time
	_latest_sample = _pressed_at
	_roll_start = controller.motion_roll()
	_detector = RSSwingDetector.new()
	_detector.start_rate = PUTT_START if putt else FULL_START
	_detector.end_rate = 0.24 if putt else 1.2
	_detector.swing_finished.connect(_on_finished)


func feed(controller: RSController, count: int) -> void:
	if not active():
		return
	if not is_finite(controller.sample_time) or controller.sample_time < _latest_sample:
		_fail(Failure.STALE)
		return
	if controller.sample_time == _latest_sample:
		return
	var n := 0
	while n < mini(count, controller.history_size()):
		if controller.hist_time[controller.history_index(n)] <= _latest_sample:
			break
		n += 1
	if n == 0:
		return
	if controller.sample_time - controller.hist_time[controller.history_index(n - 1)] > _detector.max_batch_span:
		_fail(Failure.STALE)
		return
	var cursor := _latest_sample
	var start := PUTT_START if _putt else FULL_START
	var arc := PUTT_ARC if _putt else FULL_ARC
	for age in range(n - 1, -1, -1):
		var index := controller.history_index(age)
		var stamp: float = controller.hist_time[index]
		var gyro := controller.motion_gyro(controller.hist_gyro[index])
		if not is_finite(stamp) or stamp <= cursor or stamp - cursor > MAX_SILENCE or not gyro.is_finite():
			_fail(Failure.STALE)
			return
		var dt := stamp - cursor
		cursor = stamp
		if _released:
			continue
		var forward := gyro.x
		if absf(forward) > ANIMATION_NOISE:
			delivering = forward > 0.0
			pose_arc = clampf(pose_arc + forward * dt / arc, -1.0, 1.0)
		_had_backswing = _had_backswing or pose_arc < -0.07
		if forward >= start:
			_forward_travel += forward * dt
			_peak = maxf(_peak, forward)
		elif forward <= -start * 0.6:
			_forward_travel = 0.0
			_peak = 0.0
		var instant := power_for(maxf(0.0, forward), _putt)
		var response := 34.0 if instant > power_preview else 10.0
		power_preview = lerpf(power_preview, instant, 1.0 - exp(-dt * response))
	_latest_sample = cursor
	_quiet = 0.0
	_detector.feed(controller, n)


func release(controller: RSController) -> void:
	if not active() or _released:
		return
	if maxf(_age, _latest_sample - _pressed_at) < MIN_HOLD:
		_fail(Failure.SHORT_HOLD)
		return
	if _quiet >= MAX_SILENCE:
		_fail(Failure.STALE)
		return
	_released = true
	_twist = wrapf(controller.motion_roll() - _roll_start, -PI, PI)
	_age = 0.0
	if not _detector.is_swinging():
		_finish()


func advance(delta: float) -> void:
	if not active():
		return
	_age += delta
	_quiet += delta
	if _released and _age >= RELEASE_WAIT:
		_finish()
	elif _quiet >= MAX_SILENCE:
		_fail(Failure.STALE)
	elif not _released and _age >= MAX_HOLD:
		_fail(Failure.HOLD_LIMIT)


func cancel() -> void:
	_close()
	output = Vector3.ZERO
	failure = Failure.NONE
	power_preview = 0.0
	pose_arc = 0.0
	delivering = false
	_peak = 0.0
	_forward_travel = 0.0
	_had_backswing = false


func prediction(controller: RSController) -> Vector3:
	if _peak <= 0.0:
		return Vector3.ZERO
	var twist := _twist if _released else wrapf(controller.motion_roll() - _roll_start, -PI, PI)
	return map_shot(_peak, Vector3.RIGHT, 0.0, twist, _putt)


func _close() -> void:
	if _detector != null:
		_detector.swing_finished.disconnect(_on_finished)
	_detector = null
	_released = false


func _fail(reason: Failure) -> void:
	_close()
	output = Vector3.ZERO
	failure = reason
	power_preview = 0.0
	pose_arc = 0.0


func _on_finished(_controller: RSController, _summary: Dictionary) -> void:
	if _released:
		_finish()


func _finish() -> void:
	var minimum := PUTT_TRAVEL if _putt else FULL_TRAVEL
	if _forward_travel < minimum:
		_fail(Failure.EARLY_RELEASE if _had_backswing or _peak > 0.0 else Failure.NO_SWING)
		return
	output = map_shot(_peak, Vector3.RIGHT, 0.0, _twist, _putt)
	if output.x <= 0.0:
		_fail(Failure.NO_SWING)
		return
	_close()


static func power_for(rate: float, putt: bool) -> float:
	var start := PUTT_START if putt else FULL_START
	var limit := PUTT_MAX if putt else FULL_MAX
	var scaled := clampf((rate - start) / (limit - start), 0.0, 1.0)
	# The first half of the putt range is deliberately gentle, for short uphill/downhill taps.
	return pow(scaled, 1.7 if putt else 1.35)


static func map_shot(rate: float, axis: Vector3, _duration: float, twist: float, putt: bool) -> Vector3:
	if axis.x < 0.65:
		return Vector3.ZERO
	var face := clampf(twist / MAX_TWIST, -1.0, 1.0)
	return Vector3(power_for(rate, putt), -face * (MAX_PUTT_YAW if putt else MAX_YAW),
		0.0 if putt else -face * MAX_SIDE_SPIN)
