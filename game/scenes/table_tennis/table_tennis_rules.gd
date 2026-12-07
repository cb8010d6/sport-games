class_name RSTableTennisRules
extends RefCounted
## Singles point and match ledger. Submit contacts in physical order, then step the match clock.

enum Phase { SERVE_READY, SERVE_OWN, SERVE_RECEIVE, RALLY, POINT_OVER, MATCH_OVER }

const HZ := RSBallFlight.HZ
const MATCH_TICKS := 240 * HZ  ## 240 effective play seconds
const TARGET := 11
const WIN_MARGIN := 2
const HARD_CAP := 15
const DEUCE := TARGET - 1
const POINT_MULTIPLIER := 100
const WIN_BONUS := 2000

var points := PackedInt32Array([0, 0])
var server := 0
var hitter := -1
var receiver := 0
var bounce_count := 0
var phase := Phase.SERVE_READY
var point_serial := 0
var point_winner := -1
var is_let := false
var winner := -1
var tick := 0
var finished: bool:
	get:
		return phase == Phase.MATCH_OVER

var _serve_touched_net := false
var _count_final_step := false


func start(first_server := 0) -> void:
	assert(first_server == 0 or first_server == 1, "A singles match uses sides 0 and 1")
	points.fill(0)
	server = first_server
	point_serial = 0
	winner = -1
	tick = 0
	_count_final_step = false
	_reset_point()


func next_point() -> void:
	if phase == Phase.POINT_OVER:
		_reset_point()


func hit(side: int) -> void:
	## Only physical contacts enter the ledger. Button presses without contact stay with the game.
	if side < 0 or side > 1 or phase >= Phase.POINT_OVER:
		return
	if phase == Phase.SERVE_READY and side == server:
		phase = Phase.SERVE_OWN
	elif phase != Phase.RALLY or side != receiver or bounce_count != 1:
		_resolve_point(1 - side)
		return
	hitter = side
	receiver = 1 - side
	bounce_count = 0


func bounce(side: int) -> void:
	if side < 0 or side > 1:
		return
	match phase:
		Phase.SERVE_OWN:
			if side == server:
				phase = Phase.SERVE_RECEIVE
			else:
				_resolve_point(receiver)
		Phase.SERVE_RECEIVE:
			if side != receiver:
				_resolve_point(receiver)
			elif _serve_touched_net:
				_resolve_point(-1)
			else:
				phase = Phase.RALLY
				bounce_count = 1
		Phase.RALLY:
			if bounce_count > 0:
				_resolve_point(hitter)
			elif side == receiver:
				bounce_count = 1
			else:
				_resolve_point(receiver)


func net() -> void:
	if phase == Phase.SERVE_OWN or phase == Phase.SERVE_RECEIVE:
		_serve_touched_net = true


func out() -> void:
	match phase:
		Phase.SERVE_OWN, Phase.SERVE_RECEIVE:
			_resolve_point(1 - server)
		Phase.RALLY:
			_resolve_point(hitter if bounce_count > 0 else receiver)


func serve_timeout() -> void:
	if phase == Phase.SERVE_READY:
		_resolve_point(1 - server)


func step() -> void:
	## Contacts on the last step count first. An unresolved rally earns no point at the cutoff.
	if tick >= MATCH_TICKS or (finished and not _count_final_step):
		return
	tick += 1
	_count_final_step = false
	if tick == MATCH_TICKS and not finished:
		if points[0] != points[1]:
			winner = 0 if points[0] > points[1] else 1
		phase = Phase.MATCH_OVER


func score(side: int) -> int:
	assert(side == 0 or side == 1, "A singles match uses sides 0 and 1")
	return points[side] * POINT_MULTIPLIER + (WIN_BONUS if finished and side == winner else 0)


func _reset_point() -> void:
	phase = Phase.SERVE_READY
	hitter = -1
	receiver = server
	bounce_count = 0
	point_winner = -1
	is_let = false
	_serve_touched_net = false


func _resolve_point(side: int) -> void:
	phase = Phase.POINT_OVER
	point_serial += 1
	point_winner = side
	is_let = side == -1
	if is_let:
		return
	points[side] += 1
	var opposing := points[1 - side]
	if points[side] == HARD_CAP or (points[side] >= TARGET and points[side] - opposing >= WIN_MARGIN):
		winner = side
		phase = Phase.MATCH_OVER
		_count_final_step = true
		return
	var total := points[0] + points[1]
	if total % 2 == 0 or mini(points[0], points[1]) >= DEUCE:
		server = 1 - server
