extends Node
## Synthetic singles and doubles contacts exercise the ledger without loading a court.


const Phase := RSTableTennisRules.Phase

var _checks := 0
var _failures := 0


func _ready() -> void:
	_serves()
	_rallies()
	_scoring()
	_cutoff()
	_doubles_rotation()
	_doubles_contacts()
	print("RS_TABLE_TENNIS_RULES_TESTS: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(int(_failures != 0))


func _serves() -> void:
	var rules := RSTableTennisRules.new()
	rules.start(1)
	_check(rules.phase == Phase.SERVE_READY and rules.receiver == 1 and rules.hitter == -1, "server starts with the right to hit")
	rules.hit(1)
	_check(rules.phase == Phase.SERVE_OWN and rules.receiver == 0 and rules.hitter == 1, "first serve contact starts flight")
	rules.bounce(1)
	_check(rules.phase == Phase.SERVE_RECEIVE, "first service bounce must be on the serving half")
	rules.net()
	rules.bounce(0)
	_check(rules.phase == Phase.POINT_OVER and rules.is_let and rules.point_winner == -1, "legal net serve is a let")
	_check(rules.points == PackedInt32Array([0, 0]) and rules.server == 1, "let keeps score and server unchanged")
	rules.bounce(0)
	_check(rules.point_serial == 1, "duplicate contacts cannot close a let again")
	rules.next_point()
	_check(rules.phase == Phase.SERVE_READY and rules.receiver == 1 and not rules.is_let, "next serve clears the let")
	rules.hit(1)
	rules.bounce(0)
	_check(rules.points[0] == 1 and rules.point_winner == 0, "serve that starts on the receiving half loses")
	rules.next_point()
	rules.hit(1)
	rules.bounce(1)
	rules.net()
	rules.bounce(1)
	_check(rules.points[0] == 2 and rules.server == 0 and not rules.is_let, "net touch does not excuse a wrong-half serve")
	rules.next_point()
	rules.hit(1)
	_check(rules.points[0] == 3 and rules.point_winner == 0, "a premature contact by the receiver is illegal")
	rules.next_point()
	rules.serve_timeout()
	_check(rules.points[1] == 1 and rules.point_winner == 1, "expired serve preparation loses exactly one point")
	rules.serve_timeout()
	_check(rules.points[1] == 1, "duplicate serve timeout cannot score again")


func _rallies() -> void:
	var rules := RSTableTennisRules.new()
	_serve(rules)
	_check(rules.phase == Phase.RALLY and rules.bounce_count == 1 and rules.receiver == 1, "legal serve enables receiver's swing after the bounce")
	rules.hit(1)
	rules.net()
	_check(rules.phase == Phase.RALLY and rules.receiver == 0 and rules.bounce_count == 0, "net contact during a rally stays live")
	rules.bounce(0)
	rules.bounce(0)
	_check(rules.point_winner == 1, "second receiving-side bounce awards the last hitter")
	rules.out()
	rules.hit(1)
	_check(rules.points == PackedInt32Array([0, 1]) and rules.point_serial == 1, "other contacts after a score do not add points")
	rules.next_point()
	_serve(rules)
	rules.hit(1)
	rules.hit(0)
	_check(rules.point_winner == 1, "contact before the ball bounces is a volley fault")
	rules.start()
	_serve(rules)
	rules.hit(1)
	rules.hit(1)
	_check(rules.point_winner == 0, "consecutive contacts by one side lose the point")
	rules.start()
	_serve(rules)
	rules.hit(1)
	rules.bounce(1)
	_check(rules.point_winner == 0, "rally bounce on the hitter's own half loses the point")
	rules.start()
	_serve(rules)
	rules.hit(1)
	rules.out()
	_check(rules.point_winner == 0, "rally ball going out before a legal bounce loses")
	rules.start()
	_serve(rules)
	rules.out()
	_check(rules.point_winner == 0, "rally ball going out after a legal bounce wins")


func _scoring() -> void:
	var rules := RSTableTennisRules.new()
	for i in 20:
		_award(rules, i % 2)
		_check(rules.server == int((i + 1) % 4 >= 2), "opening service alternates every two points")
	_check(rules.points == PackedInt32Array([10, 10]) and not rules.finished, "10:10 continues")
	_award(rules, 0)
	_check(rules.server == 1 and not rules.finished, "11:10 continues and switches server")
	_award(rules, 1)
	_check(rules.server == 0 and not rules.finished, "11:11 continues and switches server again")
	for i in 6:
		_award(rules, i % 2)
	_check(not rules.finished and rules.points == PackedInt32Array([14, 14]), "14:14 waits for the final point")
	_award(rules, 1)
	_check(rules.finished and rules.winner == 1 and rules.score(1) == 3500 and rules.score(0) == 1400, "15:14 ends and grants one win bonus")
	rules.start()
	for i in 18:
		_award(rules, i % 2)
	_award(rules, 0)
	_check(not rules.finished and rules.points[0] == 10, "two-point lead below eleven is not enough")
	_award(rules, 0)
	_check(rules.finished and rules.winner == 0 and rules.score(0) == 3100 and rules.score(1) == 900, "11:9 ends the match")
	rules.start(1)
	_check(not rules.finished and rules.points == PackedInt32Array([0, 0]) and rules.tick == 0 and rules.point_serial == 0,
		"new match clears previous points elapsed time and result")


func _cutoff() -> void:
	var rules := RSTableTennisRules.new()
	for i in 14:
		_award(rules, i % 2)
	for i in RSTableTennisRules.MATCH_TICKS - 1:
		rules.step()
	_serve(rules)
	_check(not rules.finished and rules.tick == RSTableTennisRules.MATCH_TICKS - 1, "unfinished rally stays live one step before the limit")
	rules.step()
	_check(rules.finished and rules.winner == -1 and rules.score(0) == 700 and rules.score(1) == 700, "240-second tie draws without bonus")
	rules.out()
	rules.step()
	_check(rules.tick == RSTableTennisRules.MATCH_TICKS and rules.point_serial == 14, "events and clock after 240 seconds cannot modify the result")
	rules.start()
	for i in RSTableTennisRules.MATCH_TICKS - 1:
		rules.step()
	_serve(rules)
	rules.out()
	rules.step()
	_check(rules.finished and rules.winner == 0 and rules.score(0) == 2100 and rules.score(1) == 0,
		"point at the last legal step counts before choosing the timeout winner")
	rules.start()
	for i in 10:
		_award(rules, 1)
	for i in RSTableTennisRules.MATCH_TICKS - 1:
		rules.step()
	_award(rules, 1)
	rules.step()
	_check(rules.finished and rules.winner == 1 and rules.tick == RSTableTennisRules.MATCH_TICKS,
		"regulation winner on the last step is locked but includes the last step")


static func _serve(rules: RSTableTennisRules) -> void:
	rules.hit(rules.server)
	var team := RSTableTennisRules.side_of(rules.server)
	rules.bounce(team)
	rules.bounce(1 - team)


static func _award(rules: RSTableTennisRules, side: int) -> void:
	if side == RSTableTennisRules.side_of(rules.server):
		_serve(rules)
		rules.out()
	else:
		rules.serve_timeout()
	rules.next_point()


func _doubles_rotation() -> void:
	var rules := RSTableTennisRules.new()
	for opener in 2:
		rules.start(opener, 2)
		var rotation := [0, 1, 2, 3] if opener == 0 else [1, 0, 3, 2]
		for point in 26:
			var turn := ((point >> 1) if point < 20 else 10 + point - 20) % 4
			var server: int = rotation[turn]
			var receiver: int = rotation[(turn + 1) % 4]
			_check(rules.server == server and rules.first_receiver() == receiver,
				"doubles server/return order at point %d, opening team %d" % [point, opener])
			if point in [1, 19, 20]:
				var score := rules.points.duplicate()
				rules.hit(server)
				rules.net()
				rules.bounce(server & 1)
				rules.bounce(1 - (server & 1))
				_check(rules.is_let and rules.points == score and rules.server == server and rules.first_receiver() == receiver,
					"let preserves score and both player identities")
				rules.next_point()
			_award(rules, point % 2)


func _doubles_contacts() -> void:
	var rules := RSTableTennisRules.new()
	rules.start(0, 2)
	_serve(rules)
	# The serve may land in either lateral half; only the depth-side bounce is reported.
	_check(rules.phase == Phase.RALLY and rules.receiver == 1, "legal serve activates the assigned receiver")
	for player in [1, 2, 3, 0, 1]:
		_check(rules.receiver == player and rules.bounce_count == 1, "every legal shot changes which partner may return")
		rules.hit(player)
		rules.bounce(1 - (player & 1))
	_check(rules.hitter == 1 and rules.receiver == 2 and rules.phase == Phase.RALLY, "stroke order repeats after four players")
	rules.hit(0)
	_check(rules.point_winner == 1 and rules.points[1] == 1, "contact from wrong partner loses the point")
	rules.hit(3)
	_check(rules.points[1] == 1, "end-of-point lock also applies to doubles")
	rules.start(1, 2)
	rules.hit(3)
	_check(rules.point_winner == 0, "wrong player serving costs their team a point")


func _check(passed: bool, message: String) -> void:
	_checks += 1
	if not passed:
		_failures += 1
		push_error("Table tennis rules check failed: " + message)
