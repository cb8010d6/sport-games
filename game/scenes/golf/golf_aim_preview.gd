class_name RSGolfAimPreview
extends RefCounted
## Bounded presentation estimate of first landing or stopped roll. No contact events, replays,
## or rule commands are generated. The authoritative simulation still handles collision and cups.

const MAX_SEGMENTS := 64
const PREVIEW_STEP := 1.0 / 30.0 ## s, coarse approximation of the authoritative 120 Hz step
const REBUILD_SECONDS := 0.12 ## s per player while steering or changing stroke power
const FLIGHT_TICKS := 240
const ROLL_TICKS := 720
const FLIGHT_STRIDE := 4
const ROLL_STRIDE := 12
const CONTACT_REFINEMENTS := 6
const CLEARANCE := 0.035 ## m above the sample path for the guide mesh

var points := PackedVector3Array()
var distance := 0.0
var landing := Vector3.INF
var landing_normal := Vector3.UP
var revision := 0
var _aim := RSGolfShot.new()
var _support := RSGolfWorldHit.new()
var _anchor := Vector3.INF
var _target := Vector3.INF
var _spin := INF
var _club := -1
var _mode := -1
var _cooldown := 0.0


func invalidate() -> void:
	_anchor = Vector3.INF
	_cooldown = 0.0
	points.clear()
	landing = Vector3.INF
	distance = 0.0
	revision += 1


func refresh(world: RSGolfWorld, from: Vector3, heading: Vector3, reach: float,
		stroke: Vector3, club: int, mode: int, delta: float) -> void:
	_cooldown = maxf(0.0, _cooldown - delta)
	if _cooldown > 0.0:
		return
	var near := 0.025 if mode == RSGolfShot.Mode.PUTT else 0.18 ## m of meaningful target change
	var nominal := from + heading.rotated(Vector3.UP, stroke.y) * reach * stroke.x
	if from == _anchor and club == _club and mode == _mode and nominal.distance_squared_to(_target) < near * near \
			and absf(stroke.z - _spin) < 0.75:
		return
	_anchor = from
	_target = nominal
	_spin = stroke.z
	_club = club
	_mode = mode
	_cooldown = REBUILD_SECONDS
	points.clear()
	distance = 0.0
	landing = Vector3.INF
	revision += 1
	if stroke.x <= 0.0:
		return
	var target := RSGolfShot.manual_target(world, from, heading, reach, stroke, _support)
	if not _aim.aim(world, from, target, club, mode, stroke.z, true):
		return
	points.append(from + Vector3.UP * CLEARANCE)
	if _aim.rolling:
		_roll(world, from, _aim.velocity)
	else:
		_flight(world, from, _aim.velocity, _aim.spin)
	if landing.is_finite():
		var height := world.surface.height_at(landing.x, landing.z)
		landing_normal = Vector3.UP if world.water_level_at(landing.x, landing.z) > height \
			else world.surface.geometric_normal_at(landing.x, landing.z)
		points.append(landing + Vector3.UP * CLEARANCE)
		distance = Vector2(landing.x - from.x, landing.z - from.z).length()


func _flight(world: RSGolfWorld, at: Vector3, velocity: Vector3, spin: Vector3) -> void:
	for tick in FLIGHT_TICKS:
		var relative := velocity - world.wind
		var lift := (spin.cross(relative) * RSGolfBall.SPIN_LIFT).limit_length(RSGolfBall.MAX_LIFT)
		velocity += (world.gravity - relative * (RSGolfBall.DRAG * relative.length()) + lift) * PREVIEW_STEP
		spin *= 1.0 - RSGolfBall.SPIN_DECAY * PREVIEW_STEP
		var next := at + velocity * PREVIEW_STEP
		if not world.bounds.contains(next) or not world.surface.contains_xz(next.x, next.z):
			points.append(at + Vector3.UP * CLEARANCE)
			return
		if next.y <= _floor(world, next):
			landing = _contact_between(world, at, next)
			return
		at = next
		if (tick + 1) % FLIGHT_STRIDE == 0:
			points.append(at + Vector3.UP * CLEARANCE)


func _roll(world: RSGolfWorld, at: Vector3, velocity: Vector3) -> void:
	for tick in ROLL_TICKS:
		var normal := world.surface.geometric_normal_at(at.x, at.z)
		var gravity := world.gravity.slide(normal)
		var lie := clampi(world.lie_at(at), 0, RSGolfBall.RESISTANCE.size() - 1)
		var friction: float = RSGolfBall.RESISTANCE[lie]
		if velocity.length() < RSGolfBall.REST_SPEED and gravity.length() <= friction:
			landing = at
			return
		velocity = velocity.slide(normal) + gravity * PREVIEW_STEP
		velocity = velocity.move_toward(Vector3.ZERO, friction * PREVIEW_STEP)
		var next := at + velocity * PREVIEW_STEP
		if not world.bounds.contains(next) or not world.surface.contains_xz(next.x, next.z):
			points.append(at + Vector3.UP * CLEARANCE)
			return
		next.y = _floor(world, next)
		at = next
		if (tick + 1) % ROLL_STRIDE == 0:
			points.append(at + Vector3.UP * CLEARANCE)
		if world.water_level_at(at.x, at.z) > world.surface.height_at(at.x, at.z):
			landing = at
			return


static func _contact_between(world: RSGolfWorld, from: Vector3, to: Vector3) -> Vector3:
	for i in CONTACT_REFINEMENTS:
		var midpoint := from.lerp(to, 0.5)
		if midpoint.y > _floor(world, midpoint):
			from = midpoint
		else:
			to = midpoint
	to.y = _floor(world, to)
	return to


static func _floor(world: RSGolfWorld, at: Vector3) -> float:
	var height := world.surface.height_at(at.x, at.z)
	return maxf(height, world.water_level_at(at.x, at.z)) + RSGolfBall.RADIUS
