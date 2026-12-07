class_name RSGolfBot
extends RefCounted
## A player's deterministic approach policy. The round still owns every stroke and its rules.

const NORMAL_ABILITY := 0.90
const DIRECTION_ERROR := 3.0 ## degrees, before the difficulty multiplier
const POWER_ERROR := 0.08 ## fraction, before the difficulty multiplier
const PUTT_ERROR_SCALE := 0.5
const WIND_DRIFT := 0.06 ## estimated wind response per second squared
const SLOPE_DRIFT := 1.5 ## estimated lateral putt drift per metre of distance and grade

var _rng := RandomNumberGenerator.new()


func reset(seed_value: int) -> void:
	_rng.seed = seed_value


static func think_seconds(error: float) -> float:
	if error > 1.0:
		return 2.0
	if error < 1.0:
		return 1.0
	return 1.5


func adjust_target(from: Vector3, target: Vector3, wind: Vector3, normal: Vector3,
		putting: bool, error: float, ability: float) -> Vector3:
	var shot := Vector3(target.x - from.x, 0.0, target.z - from.z)
	var distance := shot.length()
	var confidence := NORMAL_ABILITY if ability < 0.0 else clampf(ability, 0.0, 1.0)
	var sideways := shot.normalized().cross(Vector3.UP)
	if putting:
		shot -= sideways * normal.dot(sideways) * distance * SLOPE_DRIFT * confidence
	else:
		var flight_seconds := minf(sqrt(distance) * 0.28, 4.2)
		shot -= sideways * wind.dot(sideways) * WIND_DRIFT * flight_seconds * flight_seconds * confidence
	var spread := error * (PUTT_ERROR_SCALE if putting else 1.0)
	var yaw := deg_to_rad(_rng.randf_range(-DIRECTION_ERROR, DIRECTION_ERROR) * spread)
	var power := 1.0 + _rng.randf_range(-POWER_ERROR, POWER_ERROR) * spread
	return from + shot.rotated(Vector3.UP, yaw) * power
