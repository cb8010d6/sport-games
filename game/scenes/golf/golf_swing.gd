class_name RSGolfSwing
extends RefCounted
## One tap captures the address pose. The first takeaway defines the swing plane in that
## grip's frame. A swept return through the ball triggers one stroke at impact speed.

enum Failure { NONE, MISSED, SLOW, STALE, CANCELLED, NO_TARGET }

const MAX_SILENCE := 0.3 ## seconds between fresh samples
const MAX_BATCH_SPAN := 0.1
const FULL_START := 2.8 ## rad/s at impact
const FULL_MAX := 12.0
const PUTT_START := 0.48
const PUTT_MAX := 4.0
const FULL_TAKEAWAY := 0.13 ## rad, minimum deliberate backswing
const PUTT_TAKEAWAY := 0.035
const FULL_ARC := 1.20 ## rad per full backswing/follow-through pose
const PUTT_ARC := 0.38
const CLUB_LENGTH := 0.85 ## m from grip to clubhead
const FACE_REACH := 0.043 + RSGolfBall.RADIUS ## half the clubface plus the physical ball radius
const MAX_TWIST := PI / 6.0
const MAX_YAW := deg_to_rad(5.0)
const MAX_PUTT_YAW := deg_to_rad(2.5)
const MAX_SIDE_SPIN := 60.0 ## rad/s

var output := Vector3.ZERO ## power, yaw (rad), side spin (rad/s)
var failure := Failure.NONE
var power_preview := 0.0
var pose_arc := 0.0 ## -1 = backswing, 0 = address, +1 = follow-through
var delivering := false
var _armed := false
var _putt := false
var _quiet := 0.0
var _latest_sample := 0.0
var _address_inverse := Quaternion.IDENTITY
var _axis := Vector3.ZERO
var _previous_tip := Vector3.FORWARD
var _previous_pose := Quaternion.IDENTITY
var _previous_rate := 0.0
var _rate := 0.0


func active() -> bool:
	return _armed


func begin(controller: RSController, putt: bool) -> void:
	cancel()
	_putt = putt
	_latest_sample = controller.sample_time
	var address := controller.motion_orientation()
	if controller.history_size() == 0 or not is_finite(_latest_sample) or not address.is_normalized():
		_fail(Failure.STALE)
		return
	_address_inverse = address.inverse()
	_armed = true


func feed(controller: RSController, count: int) -> void:
	if not _armed:
		return
	if not is_finite(controller.sample_time) or controller.sample_time < _latest_sample:
		_fail(Failure.STALE)
		return
	var n := 0
	while n < mini(count, controller.history_size()):
		if controller.hist_time[controller.history_index(n)] <= _latest_sample:
			break
		n += 1
	if n == 0:
		return
	if controller.sample_time - controller.hist_time[controller.history_index(n - 1)] > MAX_BATCH_SPAN + 1e-8:
		_fail(Failure.STALE)
		return
	for age in range(n - 1, -1, -1):
		var index := controller.history_index(age)
		var stamp := controller.hist_time[index]
		var dt := stamp - _latest_sample
		var pose := _address_inverse * controller.motion_pose(controller.hist_quat[index])
		var gyro := controller.motion_gyro(controller.hist_gyro[index])
		if not is_finite(dt) or dt <= 0.0 or dt > MAX_SILENCE or not pose.is_normalized() or not gyro.is_finite():
			_fail(Failure.STALE)
			return
		_latest_sample = stamp
		_quiet = 0.0
		_sample(pose, gyro, dt)
		if not _armed:
			return


func _sample(pose: Quaternion, gyro: Vector3, dt: float) -> void:
	var tip := pose * Vector3.FORWARD
	var arc := PUTT_ARC if _putt else FULL_ARC
	var takeback := PUTT_TAKEAWAY if _putt else FULL_TAKEAWAY
	var cross := Vector3.FORWARD.cross(tip)
	if _axis == Vector3.ZERO:
		var distance := Vector3.FORWARD.angle_to(tip)
		pose_arc = -clampf(distance / arc, 0.0, 1.0)
		if distance < takeback or cross.length_squared() < 1e-8:
			_previous_tip = tip
			_previous_pose = pose
			return
		_axis = cross.normalized()
	var tangent := _axis.cross(Vector3.FORWARD)
	var along := tip.dot(tangent)
	var previous := _previous_tip.dot(tangent)
	_rate = -(pose * gyro).dot(_axis)
	delivering = _rate > 0.1
	pose_arc = clampf(-atan2(along, tip.dot(Vector3.FORWARD)) / arc, -1.0, 1.0)
	var instant := power_for(_rate, _putt)
	power_preview = lerpf(power_preview, instant, 1.0 - exp(-dt * (34.0 if instant > power_preview else 10.0)))
	if previous > 0.0 and along <= 0.0:
		var fraction := previous / (previous - along)
		var crossing := _previous_tip.lerp(tip, fraction).normalized()
		var speed := lerpf(_previous_rate, _rate, fraction)
		if crossing.dot(Vector3.FORWARD) <= 0.0 or CLUB_LENGTH * crossing.distance_to(Vector3.FORWARD) > FACE_REACH:
			_fail(Failure.MISSED)
		elif speed <= (PUTT_START if _putt else FULL_START):
			_fail(Failure.SLOW)
		else:
			output = map_shot(speed, _twist(_previous_pose.slerp(pose, fraction)), _putt)
			power_preview = output.x
			pose_arc = 0.0
			_armed = false
	_previous_tip = tip
	_previous_pose = pose
	_previous_rate = _rate


func advance(delta: float) -> void:
	if _armed:
		_quiet += delta
		if _quiet >= MAX_SILENCE:
			_fail(Failure.STALE)


func cancel() -> void:
	_armed = false
	output = Vector3.ZERO
	failure = Failure.NONE
	power_preview = 0.0
	pose_arc = 0.0
	delivering = false
	_quiet = 0.0
	_axis = Vector3.ZERO
	_previous_tip = Vector3.FORWARD
	_previous_pose = Quaternion.IDENTITY
	_rate = 0.0
	_previous_rate = 0.0


func prediction() -> Vector3:
	return map_shot(_rate, _twist(_previous_pose), _putt)


func _fail(reason: Failure) -> void:
	cancel()
	failure = reason


static func _twist(pose: Quaternion) -> float:
	# Swing/twist decomposition about the grip's tip axis, independent of address roll.
	return wrapf(2.0 * atan2(-pose.z, pose.w), -PI, PI)


static func power_for(rate: float, putt: bool) -> float:
	var start := PUTT_START if putt else FULL_START
	var limit := PUTT_MAX if putt else FULL_MAX
	var scaled := clampf((rate - start) / (limit - start), 0.0, 1.0)
	return pow(scaled, 1.7 if putt else 1.35)


static func map_shot(rate: float, twist: float, putt: bool) -> Vector3:
	var face := clampf(twist / MAX_TWIST, -1.0, 1.0)
	return Vector3(power_for(rate, putt), -face * (MAX_PUTT_YAW if putt else MAX_YAW),
		0.0 if putt else -face * MAX_SIDE_SPIN)
