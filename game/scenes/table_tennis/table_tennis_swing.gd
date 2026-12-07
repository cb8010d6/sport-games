class_name RSTableTennisSwing
extends RefCounted
## Maps each controller's ordered hub samples to at most one candidate per physical swing.
## Hub timestamps are relative to their own batch; receive time is in fixed match ticks.

const START_RATE := 5.0 ## rad/s
const FULL_RATE := 12.0 ## rad/s
const REST_RATE := 1.5 ## rad/s
const MIN_SWEEP := 0.12 ## rad, rejects an isolated speed spike before the peak is reported
const MAX_GAP := 0.30 ## s
const MAX_BATCH_SPAN := 0.10 ## s of hub time
const FRESH_MS := 300


class Strike extends RefCounted:
	var tick: float ## peak on the match timeline
	var received_tick: float ## earliest simulation time that can consume this command
	var power: float
	var pitch: float
	var roll: float
	var hand: RSSwingClassifier.Side
	var left_handed: bool


var epoch := 0
var _controller: RSController
var _detector: RSSwingDetector
var _params := RSSwingClassifier.Params.new()
var _last_index := -1
var _last_hub := -INF
var _last_received_ms := -1
var _need_rest := true
var _receive_tick := 0.0
var _last_peak_id := -1
var _candidate: Strike


func _init() -> void:
	_params.rate_min = START_RATE
	_params.rate_full = FULL_RATE
	_new_detector()


func invalidate(controller: RSController = null) -> void:
	## Keep the newest observed ring slot. A cancelled batch cannot be played again.
	epoch += 1
	_last_received_ms = -1
	_need_rest = true
	_candidate = null
	if controller != null:
		_controller = controller
		_last_index = controller.history_index(0) if controller.history_size() > 0 else -1
		_last_hub = controller.hist_time[_last_index] if _last_index >= 0 else -INF
	_new_detector()


func fresh(now_ms: int) -> bool:
	return _last_received_ms >= 0 and now_ms >= _last_received_ms and now_ms - _last_received_ms < FRESH_MS


func expire(now_ms: int) -> void:
	if _last_received_ms >= 0 and not fresh(now_ms):
		invalidate()


func feed(controller: RSController, count: int, receive_tick: float, now_ms: int) -> Strike:
	if _controller != controller:
		if _controller != null:
			invalidate()
		_controller = controller
		_last_index = -1
		_last_hub = -INF
	expire(now_ms)
	var n := clampi(count, 0, controller.history_size())
	for age in n:
		var index := controller.history_index(age)
		if index == _last_index and controller.hist_time[index] == _last_hub:
			n = age
			break
	if n == 0:
		return null
	var newest := controller.history_index(0)
	var end := controller.hist_time[newest]
	var first := controller.hist_time[controller.history_index(n - 1)]
	var previous := _last_hub
	for age in range(n - 1, -1, -1):
		var index := controller.history_index(age)
		var stamp := controller.hist_time[index]
		var bad_time := not is_finite(stamp) or (is_finite(previous) and (stamp <= previous or stamp - previous > MAX_GAP))
		var pose := controller.hist_quat[index]
		if bad_time or end - first > MAX_BATCH_SPAN or not pose.is_finite() or not controller.hist_gyro[index].is_finite():
			invalidate(controller)
			return null
		previous = stamp
	_last_index = newest
	_last_hub = end
	_last_received_ms = now_ms
	if _need_rest:
		n = _after_rest(controller, n)
		if n == 0:
			return null
	_receive_tick = receive_tick
	_candidate = null
	_detector.feed(controller, n)
	return _candidate


func _after_rest(controller: RSController, count: int) -> int:
	for age in range(count - 1, -1, -1):
		if controller.hist_gyro[controller.history_index(age)].length() <= REST_RATE:
			_need_rest = false
			return age + 1
	return 0


func _new_detector() -> void:
	_detector = RSSwingDetector.new()
	_detector.start_rate = START_RATE
	_detector.end_rate = REST_RATE
	_detector.swing_peaked.connect(_on_peak)
	_last_peak_id = -1


func _on_peak(_controller: RSController, swing: Dictionary) -> void:
	var id: int = swing["id"]
	if id <= _last_peak_id or int(swing["epoch"]) != _detector.epoch() or float(swing["angle"]) < MIN_SWEEP:
		return
	_last_peak_id = id
	# RSController already publishes poses in its recentered frame; the detector reflects handedness.
	var classification := RSSwingClassifier.classify(swing, Quaternion.IDENTITY, _params)
	if not bool(classification.get("toward", false)):
		return
	var shot := Strike.new()
	shot.tick = _receive_tick - (_last_hub - float(swing["peak_time"])) * RSBallFlight.HZ
	shot.received_tick = _receive_tick
	shot.power = float(classification["power"])
	shot.pitch = float(classification["face_pitch"])
	shot.roll = float(classification["face_roll"])
	shot.hand = int(classification["side"]) as RSSwingClassifier.Side
	shot.left_handed = bool(swing["left_handed"])
	_candidate = shot
