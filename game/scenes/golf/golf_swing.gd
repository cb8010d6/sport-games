class_name RSGolfSwing
extends RefCounted
## Owns one B hold and its post-release window. All sample times use the hub clock.

const MIN_HOLD := 0.15 ## seconds
const MAX_HOLD := 4.0
const MAX_SILENCE := 0.3
const RELEASE_WAIT := 0.25
const FULL_START := 4.0 ## rad/s
const PUTT_START := 0.8
const FORWARD_AXIS := 0.65
const MAX_TWIST := PI / 6.0 ## radians
const ANIMATION_ARC := 1.4 ## rad of tracked controller travel
const MAX_SIDE_SPIN := 60.0 ## rad/s

var output := Vector3.ZERO ## power, yaw (rad), side spin (rad/s)
var power_preview := 0.0
var backswing := 0.0 ## normalized from the recent signed controller motion
var delivering := false
var _detector: RSSwingDetector
var _candidate: Dictionary = {}
var _putt := false
var _age := 0.0
var _quiet := 0.0
var _pressed_at := 0.0
var _latest_sample := 0.0
var _released_at := INF
var _roll_start := 0.0
var _twist := 0.0


func active() -> bool:
	return _detector != null


func begin(controller: RSController, putt: bool) -> void:
	cancel()
	_putt = putt
	_age = 0.0
	_quiet = 0.0
	_pressed_at = controller.sample_time
	_latest_sample = _pressed_at
	_released_at = INF
	_roll_start = controller.motion_roll()
	_detector = RSSwingDetector.new()
	_detector.start_rate = PUTT_START if putt else FULL_START
	_detector.end_rate = 0.25 if putt else 1.5
	_detector.swing_finished.connect(_on_finished)


func feed(controller: RSController, count: int) -> void:
	if not active():
		return
	if not is_finite(controller.sample_time) or controller.sample_time < _latest_sample:
		cancel()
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
	var cursor := _latest_sample
	for age in range(n - 1, -1, -1):
		var index := controller.history_index(age)
		var sample: float = controller.hist_time[index]
		if not is_finite(sample) or sample <= cursor or sample - cursor > MAX_SILENCE:
			cancel()
			return
		var gyro := controller.motion_gyro(controller.hist_gyro[index])
		backswing = clampf(backswing - gyro.x * (sample - cursor) / ANIMATION_ARC, 0.0, 1.0)
		delivering = gyro.x > FULL_START * 0.25
		cursor = sample
		if _released_at == INF:
			power_preview = maxf(power_preview, power_for(gyro.length(), _putt))
	if cursor - controller.hist_time[controller.history_index(n - 1)] > _detector.max_batch_span:
		cancel()
		return
	_latest_sample = cursor
	_quiet = 0.0
	_detector.feed(controller, n)


func release(controller: RSController) -> void:
	if not active() or _released_at != INF:
		return
	if _age < MIN_HOLD or _age >= MAX_HOLD:
		cancel()
		return
	_released_at = _latest_sample
	_twist = wrapf(controller.motion_roll() - _roll_start, -PI, PI)
	_age = 0.0
	if not _detector.is_swinging():
		_finish()


func advance(delta: float) -> void:
	if not active():
		return
	_age += delta
	_quiet += delta
	if _quiet >= MAX_SILENCE or _age >= (MAX_HOLD if _released_at == INF else RELEASE_WAIT):
		cancel()


func cancel() -> void:
	if _detector != null:
		_detector.swing_finished.disconnect(_on_finished)
	_detector = null
	_candidate.clear()
	output = Vector3.ZERO
	power_preview = 0.0
	backswing = 0.0
	delivering = false


func _on_finished(_controller: RSController, summary: Dictionary) -> void:
	var peak: float = summary["peak_time"]
	if peak > _pressed_at and peak <= _released_at:
		_candidate = summary
	if _released_at != INF:
		_finish()


func _finish() -> void:
	var shot := Vector3.ZERO
	if not _candidate.is_empty():
		shot = map_shot(_candidate["peak_rate"], _candidate["axis_body"], _candidate["duration"], _twist, _putt)
	cancel()
	output = shot


static func power_for(rate: float, putt: bool) -> float:
	var start := PUTT_START if putt else FULL_START
	if rate < start:
		return 0.0
	return clampf((rate - start) / (3.2 if putt else 8.0), 0.05 if putt else 0.1, 1.0)


static func map_shot(rate: float, axis: Vector3, duration: float, twist: float, putt: bool) -> Vector3:
	if axis.x < FORWARD_AXIS:
		return Vector3.ZERO
	var yaw := signf(axis.y) * deg_to_rad(clampf((duration - 0.35) * 10.0, -2.0, 2.0))
	var side_spin := MAX_SIDE_SPIN * clampf(twist / MAX_TWIST, -1.0, 1.0) if not putt else 0.0
	return Vector3(power_for(rate, putt), yaw, side_spin)
