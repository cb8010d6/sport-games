extends Node
## T7+T8 checks: highlight choice and buffers, scoreboard notices, computer tiers, the opening
## flyover, replay/podium timing without rescoring, restart, and single-player record rules.
## With --demo=2/4 it plays a full bot match through RESULTS; without --demo it runs the solo
## cases. No visuals are inspected.

const SCENE := preload("res://scenes/table_tennis/table_tennis_game.tscn")
const FRAME := 1.0 / 60.0
const MAX_FRAMES := 20000 ## of FRAME, more than the 240 s match limit
const EPS := 0.0001

var _checks := 0
var _failures := 0


func _ready() -> void:
	_highlight_choice()
	_highlight_buffers()
	_scoreboard_notice()
	_bot_tiers()
	_manifest()
	var demo := 0
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--demo="):
			demo = int(a.get_slice("=", 1))
	if demo > 0:
		await _party_flow()
		await _no_highlight()
	else:
		await _solo()
	print("RS_TABLE_TENNIS_SHOW_TESTS: %d checks, %d failures" % [_checks, _failures])
	RSExit.quit(get_tree(), int(_failures != 0))


func _highlight_choice() -> void:
	var plain := RSTableTennisHighlight.Candidate.new(false, 9, 500)
	var smash := RSTableTennisHighlight.Candidate.new(true, 2, 900)
	_check(RSTableTennisHighlight.better(smash, plain) and not RSTableTennisHighlight.better(plain, smash), "a smash winner beats a longer rally")
	_check(RSTableTennisHighlight.better(RSTableTennisHighlight.Candidate.new(false, 10, 900), plain), "more legal contacts beat fewer")
	_check(RSTableTennisHighlight.better(RSTableTennisHighlight.Candidate.new(false, 9, 100), plain), "an earlier rally wins a tie")
	_check(not RSTableTennisHighlight.better(RSTableTennisHighlight.Candidate.new(false, 9, 500), plain), "an equal rally does not replace the best")
	_check(RSTableTennisHighlight.better(plain, null), "any valid rally beats no clip")
	_check(not RSTableTennisHighlight.valid({"winner": -1, "hits": 3, "start": 10}), "a let is not a highlight")
	_check(not RSTableTennisHighlight.valid({"winner": 1, "hits": 0, "start": -1}), "a serve timeout is not a highlight")
	_check(RSTableTennisHighlight.valid({"winner": 0, "hits": 1, "start": 10}), "an ace is a highlight")


func _highlight_buffers() -> void:
	# A bot-only match feeds the recorder the way the game does, at 60 frames per second.
	var m := RSTableTennisMatch.new()
	m.reset(777, 0, 1)
	m.set_player(0, true, true)
	m.set_player(1, true, true)
	var h := RSTableTennisHighlight.new()
	var largest := 0
	var replaced := 0
	var frozen: Array = []
	var frozen_best: RSTableTennisHighlight.Candidate = null
	var frozen_intact := true
	for _i in MAX_FRAMES:
		var serial := m.rules.point_serial
		m.advance(FRAME)
		h.record(m)
		largest = maxi(largest, h.frames())
		if serial != m.rules.point_serial:
			var before := h.best
			if h.point_finished(m.last_point):
				replaced += 1
				_check(RSTableTennisHighlight.better(h.best, before), "the stored clip only changes to a better rally")
				frozen = h.clip.duplicate()
				frozen_best = h.best
			elif frozen_best != null:
				frozen_intact = frozen_intact and h.best == frozen_best and h.clip == frozen
		if m.rules.finished:
			break
	_check(m.rules.finished, "a bot-only match finishes for the highlight recorder")
	_check(replaced > 0 and h.best != null and h.clip.size() >= 2, "a finished match leaves a highlight clip")
	_check(frozen_intact, "later rolling frames and worse rallies never overwrite the frozen clip")
	_check(largest <= RSTableTennisHighlight.MAX_FRAMES and h.clip.size() <= RSTableTennisHighlight.MAX_FRAMES, "both buffers stay within 480 frames")
	_check(RSReplay.duration(h.clip) <= RSTableTennisHighlight.WINDOW + EPS and h.seconds() <= RSTableTennisHighlight.PLAY_SECONDS + EPS,
		"the clip is at most 4 s of play and 8 s of replay")
	var clip_end := float(h.clip.back()["t"])
	_check(h.clip.all(func(frame: Dictionary) -> bool: return float(frame["t"]) <= clip_end),
		"clip frames are in match-clock order")


func _scoreboard_notice() -> void:
	var r := RSTableTennisRules.new()
	r.start(0, 1)
	r.points = PackedInt32Array([10, 9])
	_check(r.match_point(0) and not r.match_point(1), "10:9 is match point for the leader only")
	r.points = PackedInt32Array([10, 10])
	_check(not r.match_point(0) and not r.match_point(1), "10:10 is no match point")
	_check(RSTableTennisHud.notice(r) == RSLang.t("平分 · 每分换发"), "deuce shows the every-point service rule")
	r.points = PackedInt32Array([14, 14])
	_check(r.match_point(0) and r.match_point(1), "14:14 is match point for both sides (15 cap)")
	r.points = PackedInt32Array([3, 0])
	_check(RSTableTennisHud.notice(r).is_empty(), "an early score has no notice")
	r.points = PackedInt32Array([10, 3])
	_check(RSTableTennisHud.notice(r) == RSLang.t("赛点 · %s") % RSTeams.team_name(0), "match point names the side")
	r.forfeit(1)
	_check(not r.match_point(0) and RSTableTennisHud.notice(r).is_empty(), "a finished match has no notice")


func _bot_tiers() -> void:
	var errors := [2.4, 1.0, 0.35]
	var abilities := [0.62, 0.9, 0.99]
	var spreads: Array[float] = []
	for level in 3:
		var bot := RSTableTennisBot.new(42, 1)
		bot.configure(level as RSTableTennisBot.Level, errors[level], abilities[level])
		_check(bot.reaction_ticks() == roundi(RSTableTennisBot.REACTION[level] * RSBallFlight.HZ), "tier %d reaction delay" % level)
		_check(is_equal_approx(bot.miss_chance(), 1.0 - abilities[level]), "tier %d miss chance comes from solo ability" % level)
		var limit: float = RSTableTennisBot.PLACEMENT * errors[level] + EPS
		var total := 0.0
		var bounded := true
		var smashes := 0
		for _i in 400:
			var plan := bot.decide(1.2)
			bounded = bounded and absf(plan.offset.x) <= limit and absf(plan.offset.y) <= limit
			bounded = bounded and plan.spin <= RSTableTennisBot.SPIN_USE[level] + EPS
			total += absf(plan.offset.x)
			smashes += int(plan.smash)
		spreads.append(total / 400.0)
		_check(bounded, "tier %d aim error and spin stay within the table" % level)
		_check(smashes > 0 and smashes < 400, "tier %d smashes sometimes when the ball is high" % level)
	_check(spreads[0] > spreads[1] and spreads[1] > spreads[2], "easier tiers aim less precisely")
	var low := RSTableTennisBot.new(42, 1)
	var low_smash := false
	for _i in 200:
		low_smash = low_smash or low.decide(RSTableTennisBot.SMASH_HEIGHT - 0.01).smash
	_check(not low_smash, "no smash below the smash height")
	_check(RSTableTennisBot.new(-1, 0).miss_chance() == RSTableTennisBot.MISS_CHANCE, "party computers without a solo ability use the default miss chance")
	# Same seed and participant: same decisions, whatever another bot draws meanwhile.
	var a := RSTableTennisBot.new(9, 2)
	var b := RSTableTennisBot.new(9, 2)
	var other := RSTableTennisBot.new(9, 3)
	var same := true
	var differs := false
	for _i in 50:
		other.decide(1.0)
		var pa := a.decide(1.0)
		var pb := b.decide(1.0)
		var po := RSTableTennisBot.new(9, 3).decide(1.0)
		same = same and pa.hit == pb.hit and pa.offset == pb.offset and pa.spin == pb.spin and pa.smash == pb.smash
		differs = differs or pa.offset != po.offset
	_check(same, "a bot's decisions repeat for the same seed and participant")
	_check(differs, "participants draw from separate streams")


func _manifest() -> void:
	_check(RSCatalog.lessons("table_tennis") == PackedStringArray(["SWING"]), "the lesson uses the shared SWING step")
	_check(RSTutorial.new("table_tennis").steps == [RSTutorial.SWING], "the tutorial resolves to the swing step")
	_check(RSCatalog.solo_goals("table_tennis") == [500, 1000, 3100], "three challenge goals from the design")


func _party_flow() -> void:
	var game := SCENE.instantiate() as RSTableTennisGame
	add_child(game)
	game._start_countdown()
	_check(is_equal_approx(game._countdown_time(), RSTableTennisGame.INTRO + RSPartyGame.COUNTDOWN_TIME),
		"4 s flyover before the shared countdown")
	var viewer: RSPartyGame.Player = null
	for p: RSPartyGame.Player in game._participants:
		if p.cam != null:
			viewer = p
			break
	var index := game._participants.find(viewer)
	var doubles := game._participants.size() >= RSTableTennisGame.DOUBLES_MIN
	var final_spot := RSTableTennisGame._camera_spot(index, doubles)
	game.phase_time = RSTableTennisGame.INTRO * 0.4
	game._countdown_process(0.0)
	_check(viewer.cam.position.distance_to(final_spot) > 1.0, "the flyover starts away from the play camera")
	game.phase_time = RSTableTennisGame.INTRO
	game._countdown_process(0.0)
	_check(viewer.cam.position.is_equal_approx(final_spot) and is_equal_approx(viewer.cam.fov, RSTableTennisGame.CAMERA_FOV),
		"the flyover ends on the play camera")
	for p: RSPartyGame.Player in game._participants:
		var participant := game._participants.find(p)
		var bot := game.match_state.bot(participant)
		_check(bot.level == RSTableTennisBot.Level.NORMAL and bot.error == 1.0 and bot.ability < 0.0,
			"demo and filler computers keep the normal tier")
	game.phase = RSPartyGame.Phase.PLAY
	game.phase_time = 0.0
	for _i in MAX_FRAMES:
		game._play_process(FRAME)
		if game.phase == RSPartyGame.Phase.RESULTS:
			break
	_check(game.phase == RSPartyGame.Phase.RESULTS, "the demo match reaches RESULTS")
	var rules := game.match_state.rules
	var tick := rules.tick
	var points := rules.points.duplicate()
	var scores := game.ordered().map(func(p: RSPartyGame.Player) -> int: return p.score)
	var delay := game.results_delay
	_check(game.highlight.best != null and delay > RSTableTennisGame.PODIUM_ENTRY, "a played match waits for its replay")
	_check(delay <= RSTableTennisHighlight.PLAY_SECONDS + 0.3 + RSTableTennisGame.PODIUM_ENTRY + EPS,
		"the results panel waits at most 9.9 s")
	_check(not game.ordered().any(func(p: RSPartyGame.Player) -> bool: return game.can_record(p)),
		"demo and party rounds never write records")
	game.finish_round()
	_check(game.results_delay == delay and not game._podium_on, "a second finish_round leaves the replay timing alone")
	var first: Dictionary = game.highlight.clip[0]
	game.phase_time = 0.0
	game._results_process(0.0)
	_check(game._court.ball.position.is_equal_approx(first["ball"]), "the replay starts on the first clip frame")
	var t := 0.0
	var podium_seen := false
	while t <= delay + 0.5:
		game.phase_time = t
		game._results_process(0.1)
		podium_seen = podium_seen or game._podium_on
		t += 0.1
	_check(rules.tick == tick and rules.points == points, "replay and podium never advance the match or rescore")
	_check(game.ordered().map(func(p: RSPartyGame.Player) -> int: return p.score) == scores, "scores stay as committed")
	_check(podium_seen and game._court.podium.visible and not game.views.visible, "the podium follows the replay")
	var order := game.ranked_players()
	var places := RSTeams.places(game, order)
	var matches := true
	for i in order.size():
		matches = matches and game._court.podium.rank(i) == places[i]
	_check(matches, "the podium uses the team places")
	if order.size() == 4:
		var heights: Dictionary = {}
		for i in order.size():
			var p: RSPartyGame.Player = order[i]
			var y := game._court.podium.spot(i).y
			_check(not heights.has(p.team) or is_equal_approx(heights[p.team], y), "partners stand at the same height")
			heights[p.team] = y
	game.restart_round()
	await get_tree().process_frame
	await get_tree().process_frame
	_check(game.phase == RSPartyGame.Phase.COUNTDOWN and game.highlight.best == null and not game._court.podium.visible
		and game.results_delay == 0.0 and game.match_state.rules.tick == 0, "restart clears the replay, podium and match")
	game.queue_free()
	await get_tree().process_frame


func _no_highlight() -> void:
	var game := SCENE.instantiate() as RSTableTennisGame
	add_child(game)
	game._start_countdown()
	game.phase = RSPartyGame.Phase.PLAY
	game.match_state.rules.forfeit(1)
	game._play_process(FRAME)
	_check(game.phase == RSPartyGame.Phase.RESULTS and game.highlight.best == null
		and is_equal_approx(game.results_delay, RSTableTennisGame.PODIUM_ENTRY), "without a highlight the podium comes straight away")
	game.phase_time = 0.0
	game._results_process(0.0)
	_check(game._podium_on, "no empty replay is awaited")
	game.queue_free()
	await get_tree().process_frame


func _solo() -> void:
	RSSolo.game_id = "table_tennis"
	RSSolo.slot = 1
	RSSolo.difficulty = 2
	var game := SCENE.instantiate() as RSTableTennisGame
	add_child(game)
	_check(game.solo_mode and game.players.size() == 1, "solo adds the single computer opponent")
	var c := RSController.new()
	c.id = 50
	c.player = 1
	c.kind = "test"
	c.connected = true
	var human := game._add_player(c, false)
	game._start_countdown()
	_check(game._participants.size() == 2 and game._participants[0] == human, "one person plays the solo computer 1v1")
	var bot := game.match_state.bot(1)
	_check(bot.level == RSTableTennisBot.Level.HARD and is_equal_approx(bot.error, 0.35) and is_equal_approx(bot.ability, 0.99),
		"the solo computer plays at the chosen tier")
	var computer: RSPartyGame.Player = game._participants[1]
	var rules := game.match_state.rules
	_check(not game.can_record(human), "an unfinished match cannot record")
	rules.points = PackedInt32Array([11, 5])
	rules.winner = 0
	rules.phase = RSTableTennisRules.Phase.MATCH_OVER
	_check(game.can_record(human) and not game.can_record(computer), "a complete solo match records the person only")
	rules.forfeiting_team = 1
	_check(not game.can_record(human), "a forfeit does not record")
	rules.forfeiting_team = -1
	game._disconnected = true
	_check(not game.can_record(human), "a match with a disconnect does not record")
	game._disconnected = false
	rules.abandoned = true
	_check(not game.can_record(human), "a cancelled match does not record")
	RSSolo.clear()
	game.queue_free()
	await get_tree().process_frame


func _check(condition: bool, label: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		push_error("Table tennis show check failed: " + label)
