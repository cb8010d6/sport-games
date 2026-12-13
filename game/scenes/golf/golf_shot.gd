class_name RSGolfShot
extends RefCounted
## Maps a club and target to an initial velocity. Bots retain their M1 club policy.
## Nominal reaches select a club; drag, wind, terrain and collisions determine the actual shot.

const PUTT_REACH := 20.0  ## m, only on green/fringe/fairway
const PUTT_END_SPEED := 0.55  ## m/s in the analytic flat/slope energy estimate
const PUTT_TAP_SPEED := 0.08 ## m/s, just above the live ball's rest threshold
const PUTT_ARRIVAL_RATE := 0.45 ## 1/s, lowers the intended arrival speed on short manual putts
const REACHES := [60.0, 120.0, 220.0]  ## m; retain the M1 temporary button cycle
const ANGLES := [48.0, 32.0, 12.0]  ## degrees above horizontal
const GRAVITY := 9.81  ## m/s²
const FULL_REACHES := [220.0, 180.0, 125.0, 65.0] ## m
const FULL_ANGLES := [12.0, 18.0, 32.0, 48.0] ## degrees above horizontal
const CHIP_REACH := 25.0 ## m
const MAX_AIM_GRADE := 70.0 ## degrees; a manual shot need not reach impassable terrain
enum Mode { FULL, CHIP, PUTT }

var velocity := Vector3.ZERO
var spin := Vector3.ZERO
var rolling := false


func aim(world: RSGolfWorld, from: Vector3, target: Vector3, reach_index: int,
		mode := -1, side_spin := 0.0, manual := false) -> bool:
	velocity = Vector3.ZERO
	spin = Vector3.ZERO
	rolling = false
	var angles := FULL_ANGLES if mode >= 0 else ANGLES
	if not from.is_finite() or not target.is_finite() or reach_index < 0 or reach_index >= angles.size():
		push_error("RSGolfShot: finite target and valid club required")
		return false
	var flat := Vector3(target.x - from.x, 0.0, target.z - from.z)
	var distance := flat.length()
	if distance < 1.0e-6:
		rolling = true
		return true
	var direction := flat / distance
	var lie := world.lie_at(from)
	rolling = mode == Mode.PUTT or (mode < 0 and distance <= PUTT_REACH and is_puttable(lie)) or (
		mode < 0 and distance <= PUTT_REACH and lie == RSGolfCourse.Lie.TEE)
	if rolling:
		var normal := world.surface.geometric_normal_at(from.x, from.z)
		var friction: float = RSGolfBall.RESISTANCE[lie]
		var arrival := clampf(distance * PUTT_ARRIVAL_RATE, PUTT_TAP_SPEED, PUTT_END_SPEED) if manual else PUTT_END_SPEED
		var energy := 2.0 * friction * distance + 2.0 * GRAVITY * (target.y - from.y) + arrival * arrival
		velocity = direction.slide(normal).normalized() * sqrt(maxf(PUTT_TAP_SPEED * PUTT_TAP_SPEED if manual else arrival * arrival, energy))
		return true
	var angle := deg_to_rad(35.0 if mode == Mode.CHIP else float(angles[reach_index]))
	var height := float(target.y) - from.y
	if mode >= 0:
		height = minf(height, distance * tan(deg_to_rad(MAX_AIM_GRADE)))
	if distance * tan(angle) <= height:
		angle = atan2(height, distance) + deg_to_rad(12.0)
	var cosine := cos(angle)
	var denominator := 2.0 * cosine * cosine * (distance * tan(angle) - height)
	var speed := sqrt(GRAVITY * distance * distance / denominator)
	if mode >= 0:
		speed = minf(speed, RSGolfBall.MAX_SPEED - 0.001)
		spin = Vector3.UP * side_spin
	velocity = direction * (speed * cosine) + Vector3.UP * (speed * sin(angle))
	if not velocity.is_finite() or speed > RSGolfBall.MAX_SPEED:
		push_error("RSGolfShot: target requires an unsupported launch speed")
		return false
	return true


static func is_puttable(lie: int) -> bool:
	return lie in [RSGolfCourse.Lie.GREEN, RSGolfCourse.Lie.FRINGE, RSGolfCourse.Lie.FAIRWAY]


static func manual_target(world: RSGolfWorld, from: Vector3, heading: Vector3, distance: float,
		shot: Vector3, support: RSGolfWorldHit) -> Vector3:
	var target := from + heading.rotated(Vector3.UP, shot.y) * distance * shot.x
	return support.centre if world.support(target, RSGolfBall.RADIUS, support) else target
