class_name RSTableTennisRules
extends RefCounted
## Singles and doubles ledger. Player IDs alternate teams: A1, B1, A2, B2.
## Submit contacts in physical order, then step the match clock.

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
var abandoned := false
var forfeiting_team := -1
var tick := 0
var finished: bool:
	get:
		return phase == Phase.MATCH_OVER

var _serve_touched_net := false
var _count_final_step := false
var _serve_order := PackedInt32Array([0, 1])
var _serve_turn := 0


func start(first_team := 0, size := 1) -> void:
	assert(first_team in [0, 1] and size in [1, 2], "Two teams of one or two players are required")
	points.fill(0)
	_serve_order = PackedInt32Array([first_team, 1 - first_team])
	if size == 2:
		_serve_order.append_array(PackedInt32Array([first_team + 2, 3 - first_team]))
	_serve_turn = 0
	server = first_team
	point_serial = 0
	winner = -1
	abandoned = false
	forfeiting_team = -1
	tick = 0
	_count_final_step = false
	_reset_point()


func next_point() -> void:
	if phase == Phase.POINT_OVER:
		_reset_point()


func replay_point() -> void:
	## A reconnect replays the open point without resetting points, the clock or service.
	if not finished:
		_reset_point()


func hit(player: int) -> void:
	## Only physical contacts enter the ledger. Button presses without contact stay with the game.
	if player < 0 or player >= _serve_order.size() or phase >= Phase.POINT_OVER:
		return
	if phase == Phase.SERVE_READY and player == server:
		phase = Phase.SERVE_OWN
	elif phase != Phase.RALLY or player != receiver or bounce_count != 1:
		_resolve_point(1 - side_of(player))
		return
	hitter = player
	receiver = _next_hitter(player)
	bounce_count = 0


func bounce(side: int) -> void:
	if side < 0 or side > 1:
		return
	var receiving_team := side_of(receiver)
	match phase:
		Phase.SERVE_OWN:
			if side == side_of(server):
				phase = Phase.SERVE_RECEIVE
			else:
				_resolve_point(receiving_team)
		Phase.SERVE_RECEIVE:
			if side != receiving_team:
				_resolve_point(receiving_team)
			elif _serve_touched_net:
				_resolve_point(-1)
			else:
				phase = Phase.RALLY
				bounce_count = 1
		Phase.RALLY:
			if bounce_count > 0:
				_resolve_point(side_of(hitter))
			elif side == receiving_team:
				bounce_count = 1
			else:
				_resolve_point(receiving_team)


func net() -> void:
	if phase == Phase.SERVE_OWN or phase == Phase.SERVE_RECEIVE:
		_serve_touched_net = true


func out() -> void:
	match phase:
		Phase.SERVE_OWN, Phase.SERVE_RECEIVE:
			_resolve_point(1 - side_of(server))
		Phase.RALLY:
			_resolve_point(side_of(hitter if bounce_count > 0 else receiver))


func serve_timeout() -> void:
	if phase == Phase.SERVE_READY:
		_resolve_point(1 - side_of(server))


func forfeit(team: int) -> void:
	if not finished:
		forfeiting_team = team
		winner = 1 - team
		phase = Phase.MATCH_OVER
		_count_final_step = true


func abandon() -> void:
	if not finished:
		abandoned = true
		phase = Phase.MATCH_OVER
		_count_final_step = true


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
	assert(side == 0 or side == 1, "A match uses sides 0 and 1")
	if abandoned:
		return 0
	return points[side] * POINT_MULTIPLIER + (WIN_BONUS if finished and side == winner else 0)


func match_point(side: int) -> bool:
	## Whether the side's next point ends the match (the HUD's 赛点); false once it is over.
	if finished or side < 0 or side > 1:
		return false
	var mine := points[side] + 1
	return mine == HARD_CAP or (mine >= TARGET and mine - points[1 - side] >= WIN_MARGIN)


static func side_of(player: int) -> int:
	return player & 1


func first_receiver() -> int:
	return _serve_order[(_serve_turn + 1) % _serve_order.size()]


func _next_hitter(player: int) -> int:
	if _serve_order.size() == 2:
		return 1 - player
	var first := first_receiver()
	if player == server:
		return first
	if player == first:
		return server ^ 2
	return (first ^ 2) if player == (server ^ 2) else server  # IDs 0↔2 and 1↔3 are teammates.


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
		_serve_turn = (_serve_turn + 1) % _serve_order.size()
		server = _serve_order[_serve_turn]
