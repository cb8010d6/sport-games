extends RefCounted
## RSTeams (#39 F5): modes, side assignment and ranking on scene-free games with hand-built
## players (_game), and fillers / results on a minimal game in the tree (_live). TeamGame
## overrides only _team_mode(), game_id() and _ready(); the rest is the framework default.

class TeamGame extends RSPartyGame:
	var mode := RSTeams.Mode.INDIVIDUAL
	var id := "skate"   ## a catalog id, so RSTournament.record() accepts the round
	var oled := {}      ## player number -> the last controller screen sent (people and bots)

	func _team_mode() -> int:
		return mode

	func game_id() -> String:
		return id

	func send_ui(p: Player, screen: Dictionary) -> void:
		oled[p.c.player] = screen

	func _ready() -> void:
		## Only the frame's views, panels and music: no world, hub signals, bots or lobby.
		set_process(false)
		font = RSUi.font()
		num_font = RSUi.font_numeric()
		_build_ui()
		_music = RSMusic.attach(self)


static func _live(mode: int, specs: Array) -> TeamGame:
	## A TeamGame in the tree; specs: [[slot, fake, kind], ...] joined through _add_player().
	## People are "replay" controllers by default, so they skip lessons and records.
	var game := TeamGame.new()
	game.mode = mode
	(Engine.get_main_loop() as SceneTree).root.add_child(game)
	for spec: Array in specs:
		var c := RSController.new()
		c.player = int(spec[0])
		c.id = 100 + c.player
		c.kind = str(spec[2]) if spec.size() > 2 else "replay"
		c.display_name = "T%d" % c.player
		c.connected = true
		game._add_player(c, bool(spec[1]))
	return game


static func _drop(game: TeamGame) -> void:
	game.get_parent().remove_child(game)
	game.free()


static func _ids(list: Array) -> Array:
	return list.map(func(p: RSPartyGame.Player) -> int: return p.c.id)


static func _game(mode: int, specs: Array) -> TeamGame:
	## specs: [[slot, score, fake], ...]
	var game := TeamGame.new()
	game.mode = mode
	for spec: Array in specs:
		var p := RSPartyGame.Player.new()
		p.c = RSController.new()
		p.c.id = 100 + int(spec[0])
		p.c.player = int(spec[0])
		p.slot = p.c.player
		p.score = int(spec[1])
		p.fake = bool(spec[2]) if spec.size() > 2 else false
		game.players[p.c.id] = p
	return game


static func _slots(list: Array) -> Array:
	return list.map(func(p: RSPartyGame.Player) -> int: return p.c.player)


static func _teams(game: RSPartyGame) -> Array:
	## Player.team in slot order.
	return game.ordered().map(func(p: RSPartyGame.Player) -> int: return p.team)


static func _legacy_ranked(game: RSPartyGame) -> Array:
	## ranked_players() and its places as finish_round() computed them before #39.
	var list := game.ordered()
	list.sort_custom(func(a: RSPartyGame.Player, b: RSPartyGame.Player) -> bool:
		return a.score > b.score if a.score != b.score else a.c.player < b.c.player)
	var places := PackedInt32Array()
	var rank := 1
	for i in list.size():
		if i > 0 and (list[i] as RSPartyGame.Player).score != (list[i - 1] as RSPartyGame.Player).score:
			rank = i + 1
		places.append(rank)
	return [list, places]


static func run(check: Callable) -> void:
	check.call(RSTeams.MODE_IDS == RSGameModule.MODES, "team mode ids match the manifest modes")
	check.call(RSTeams.mode_from_id("individual") == RSTeams.Mode.INDIVIDUAL
		and RSTeams.mode_from_id("versus") == RSTeams.Mode.VERSUS
		and RSTeams.mode_from_id("teams") == RSTeams.Mode.TEAMS, "mode ids map to modes")
	check.call(RSTeams.mode_from_id("ffa") == RSTeams.Mode.INDIVIDUAL and RSTeams.mode_from_id("") == RSTeams.Mode.INDIVIDUAL,
		"unknown mode ids are individual")
	check.call(RSTeams.mode_of("skate") == RSTeams.Mode.INDIVIDUAL and RSTeams.mode_of("missing") == RSTeams.Mode.INDIVIDUAL,
		"existing and unknown games are individual")
	check.call(RSTeams.default_size(RSTeams.Mode.INDIVIDUAL, 4) == 0 and RSTeams.default_size(RSTeams.Mode.VERSUS, 2) == 1
		and RSTeams.default_size(RSTeams.Mode.TEAMS, 4) == 2, "default side sizes")
	var plain := RSPartyGame.new()
	check.call(not RSTeams.teamed(plain) and plain._team_mode() == RSTeams.Mode.INDIVIDUAL, "framework default reads the manifest")
	plain.free()
	_individual_cases(check)
	_versus_cases(check)
	_teams_cases(check)
	_fill_cases(check)
	_view_cases(check)
	_result_cases(check)


static func _individual_cases(check: Callable) -> void:
	for scores: Array in [[30, 30, 10], [5, 40, 40, 2], [0], [7, 7, 7, 7], [1, 9, 3, 9]]:
		var specs: Array = []
		for i in scores.size():
			specs.append([i + 1, scores[i], i == 3])
		var game := _game(RSTeams.Mode.INDIVIDUAL, specs)
		var legacy := _legacy_ranked(game)
		var list := game.ranked_players()
		check.call(list == legacy[0], "individual ranking unchanged: %s" % [scores])
		check.call(RSTeams.places(game, list) == legacy[1], "individual places unchanged: %s" % [scores])
		RSTeams.begin_round(game)
		check.call(_teams(game).all(func(t: int) -> bool: return t == -1), "individual games get no sides: %s" % [scores])
		game.free()
	var tie := _game(RSTeams.Mode.INDIVIDUAL, [[1, 30], [2, 30], [3, 10]])
	check.call(RSTeams.places(tie, tie.ranked_players()) == PackedInt32Array([1, 1, 3]), "individual 30/30/10 -> 1, 1, 3")
	check.call(RSTeams.side_size(tie, 3) == 0, "individual side size is 0")
	tie.free()


static func _versus_cases(check: Callable) -> void:
	var game := _game(RSTeams.Mode.VERSUS, [[1, 3], [2, 5]])
	check.call(RSTeams.side_size(game, 2) == 1, "versus sides of one")
	RSTeams.begin_round(game)
	check.call(_teams(game) == [0, 1], "versus: P1 red, P2 blue")
	var list := game.ranked_players()
	check.call(_slots(list) == [2, 1] and RSTeams.places(game, list) == PackedInt32Array([1, 2]), "versus winner 1, loser 2")
	game.players[101].score = 5
	list = game.ranked_players()
	check.call(_slots(list) == [1, 2] and RSTeams.places(game, list) == PackedInt32Array([1, 1]), "versus tie 1, 1 (red listed first)")
	# A solo computer (fake) still lines up after the person, whatever its slot.
	var solo := _game(RSTeams.Mode.VERSUS, [[1, 0, true], [2, 0]])
	RSTeams.begin_round(solo)
	check.call(_slots(RSTeams.lineup(solo)) == [2, 1] and _teams(solo) == [1, 0], "versus: the person takes red, the computer blue")
	solo.free()
	RSTeams.end_round(game)
	check.call(_teams(game) == [-1, -1], "end_round clears the sides")
	game.free()


static func _teams_cases(check: Callable) -> void:
	var game := _game(RSTeams.Mode.TEAMS, [[1, 10], [2, 4], [3, 20], [4, 6]])
	check.call(RSTeams.side_size(game, 4) == 2, "teams sides of two")
	RSTeams.begin_round(game)
	check.call(_teams(game) == [0, 1, 0, 1], "teams: P1 / P3 red, P2 / P4 blue")
	check.call(_slots(RSTeams.members(game, 0)) == [1, 3] and _slots(RSTeams.members(game, 1)) == [2, 4], "team members by slot")
	check.call(RSTeams.team_score(game, 0) == 30 and RSTeams.team_score(game, 1) == 10, "team score sums the members")
	var list := game.ranked_players()
	check.call(_slots(list) == [3, 1, 4, 2], "teams ranked by side, then personal score")
	check.call(RSTeams.places(game, list) == PackedInt32Array([1, 1, 2, 2]), "teams places 1, 1, 2, 2")
	game.players[102].score = 24   # blue 30, red 30
	list = game.ranked_players()
	check.call(_slots(list) == [3, 1, 2, 4] and RSTeams.places(game, list) == PackedInt32Array([1, 1, 1, 1]),
		"tied teams all first, red listed first")
	game.players[102].score = 40   # blue ahead
	list = game.ranked_players()
	check.call(_slots(list) == [2, 4, 3, 1] and RSTeams.places(game, list) == PackedInt32Array([1, 1, 2, 2]), "blue ahead takes first")
	RSTeams.end_round(game)
	check.call(_teams(game) == [-1, -1, -1, -1], "end_round clears every side")
	game.free()
	# Three people and a computer on slot 2: the people alternate first, the computer comes last.
	var mixed := _game(RSTeams.Mode.TEAMS, [[1, 0], [2, 0, true], [3, 0], [4, 0]])
	RSTeams.begin_round(mixed)
	check.call(_slots(RSTeams.lineup(mixed)) == [1, 3, 4, 2], "lineup: people by slot, then computers")
	check.call(_teams(mixed) == [0, 1, 1, 0], "people alternate (P1 red, P3 blue, P4 red), the computer blue")
	mixed.free()
	# The party result rows rank every member at its side's place.
	var party := _game(RSTeams.Mode.TEAMS, [[1, 1], [2, 2], [3, 3], [4, 4]])
	RSTeams.begin_round(party)
	list = party.ranked_players()
	var places := RSTeams.places(party, list)
	check.call(RSTournament.begin(["skate", "ski", "basketball"], [1, 2, 3, 4]), "party with four entrants")
	var rows: Array = []
	for i in list.size():
		rows.append({"slot": (list[i] as RSPartyGame.Player).c.player, "rank": places[i]})
	RSTournament.record("skate", rows)
	var pts: Array = [1, 2, 3, 4].map(func(s: int) -> int: return RSTournament.entrants[s]["points"])
	check.call(pts == [RSTournament.POINTS[1], RSTournament.POINTS[0], RSTournament.POINTS[1], RSTournament.POINTS[0]],
		"party points: winners share first-place points, losers second")
	RSTournament.clear()
	party.free()


static func _fill_cases(check: Callable) -> void:
	var game := _live(RSTeams.Mode.VERSUS, [[1, false]])
	RSTeams.begin_round(game)
	var bots := RSTeams.fillers(game)
	check.call(bots.size() == 1 and _ids(bots) == [RSTeams.FILLER_ID] and _slots(bots) == [2], "versus, one person: one filler on P2")
	var bot: RSPartyGame.Player = bots[0]
	check.call(bot.fake and bot.c.kind == "bot" and bot.c.display_name == RSLang.t("电脑"), "the filler is a fake computer with the CPU name")
	check.call(game.color_of(bot) == RSTeams.BOT_COLOR and _teams(game) == [0, 1], "filler is grey and takes blue")
	RSTeams.end_round(game)
	check.call(game.players.size() == 1 and RSTeams.fillers(game).is_empty() and _teams(game) == [-1], "end_round removes the filler")
	_drop(game)
	game = _live(RSTeams.Mode.VERSUS, [[1, false], [3, false]])
	RSTeams.begin_round(game)
	check.call(RSTeams.fillers(game).is_empty() and _teams(game) == [0, 1], "versus, two people: no filler")
	_drop(game)
	game = _live(RSTeams.Mode.TEAMS, [[1, false], [2, false], [4, false]])
	RSTeams.begin_round(game)
	bots = RSTeams.fillers(game)
	check.call(_slots(bots) == [3] and _ids(bots) == [-10], "teams, three people: one filler on the free P3, id -10")
	check.call(_teams(game) == [0, 1, 1, 0], "three people alternate (P1 red, P2 blue, P4 red), the filler is blue")
	_drop(game)
	game = _live(RSTeams.Mode.TEAMS, [[2, false]])
	RSTeams.begin_round(game)
	bots = RSTeams.fillers(game)
	check.call(_slots(bots) == [1, 3, 4] and _ids(bots) == [-10, -11, -12], "teams, one person: fillers on P1 / P3 / P4, ids -10 / -11 / -12")
	check.call(_teams(game) == [1, 0, 0, 1] and RSTeams.members(game, 0)[0].c.player == 2, "the person leads red")
	RSTeams.end_round(game)
	check.call(_slots(game.ordered()) == [2], "end_round removes all three fillers")
	_drop(game)
	game = _live(RSTeams.Mode.VERSUS, [[1, false], [2, true, "bot"]])
	game.solo_mode = true
	RSTeams.begin_round(game)
	check.call(RSTeams.fillers(game).is_empty() and _teams(game) == [0, 1], "solo computer is the versus opponent: no filler")
	_drop(game)
	game = _live(RSTeams.Mode.TEAMS, [[1, true], [2, true], [3, true]])
	RSTeams.begin_round(game)
	check.call(_slots(RSTeams.fillers(game)) == [4], "three demo bots in teams: one filler")
	_drop(game)
	game = _live(RSTeams.Mode.INDIVIDUAL, [[1, false]])
	RSTeams.begin_round(game)
	check.call(game.players.size() == 1 and _teams(game) == [-1], "individual games get no fillers")
	_drop(game)
	# A filler on an entrant's slot takes no party points: the slot counts as absent.
	check.call(RSTournament.begin(["skate", "ski", "basketball"], [1, 2, 3, 4]), "party with four entrants")
	game = _live(RSTeams.Mode.TEAMS, [[1, false], [2, false], [4, false]])
	RSTeams.begin_round(game)
	for p: RSPartyGame.Player in game.players.values():
		p.score = 10 if p.team == 1 else 1
	game.finish_round()
	var pts: Array = [1, 2, 3, 4].map(func(s: int) -> int: return RSTournament.entrants[s]["points"])
	check.call(pts == [RSTournament.POINTS[1], RSTournament.POINTS[0], 0, RSTournament.POINTS[1]], "finish_round leaves fillers out of the party points")
	RSTournament.clear()
	_drop(game)


static func _cells(game: TeamGame) -> Array:
	## [slot, column, row] of each cell in viewers() order, from its laid-out position.
	game.views.layout()
	var half := game.views.get_viewport().get_visible_rect().size * 0.5
	return game.views.viewers().map(func(p: RSPartyGame.Player) -> Array:
		return [p.c.player, int(p.cell.position.x >= half.x), int(p.cell.position.y >= half.y)])


static func _view_cases(check: Callable) -> void:
	check.call(RSTeams.side(0) == 1.0 and RSTeams.side(1) == -1.0 and RSTeams.side(-1) == 1.0, "red plays from +Z, blue from -Z")
	var game := _live(RSTeams.Mode.TEAMS, [[1, false], [2, false], [3, false]])
	RSTeams.begin_round(game)
	var bot: RSPartyGame.Player = RSTeams.fillers(game)[0]
	check.call(not RSTeams.wants_view(game, bot) and bot.cell == null and bot.cam == null and bot.hud == null, "a filler has no cell, camera or HUD")
	bot.popup("x")
	check.call(game.views.viewers().size() == 3 and game.ranked_players().has(bot), "the filler still ranks, without a view")
	check.call(_cells(game) == [[1, 0, 0], [3, 0, 1], [2, 1, 0]], "three views by side: red P1 / P3 left, blue P2 top right, one cell blank")
	RSTeams.end_round(game)
	check.call(_slots(game.views.viewers()) == [1, 2, 3] and _cells(game) == [[1, 0, 0], [2, 1, 0], [3, 0, 1]],
		"back in the lobby: player order again")
	_drop(game)
	game = _live(RSTeams.Mode.TEAMS, [[1, false], [2, false], [3, false], [4, false]])
	RSTeams.begin_round(game)
	check.call(_cells(game) == [[1, 0, 0], [3, 0, 1], [2, 1, 0], [4, 1, 1]], "2v2: red down the left column, blue down the right")
	_drop(game)
	game = _live(RSTeams.Mode.VERSUS, [[1, false], [2, false]])
	RSTeams.begin_round(game)
	check.call(_cells(game) == [[1, 0, 0], [2, 1, 0]], "1v1: red left, blue right")
	_drop(game)
	game = _live(RSTeams.Mode.VERSUS, [[1, false], [2, true, "bot"]])
	game.solo_mode = true
	RSTeams.begin_round(game)
	game.views.layout()
	check.call(_slots(game.views.viewers()) == [1] and game.players.size() == 2, "versus against the solo computer: only the person has a view")
	check.call(game.views.viewers()[0].cell.size.x > game.views.get_viewport().get_visible_rect().size.x * 0.9, "the person fills the screen")
	_drop(game)
	# Individual games: every participant keeps a cell, in player order (solo computer and demo bots too).
	game = _live(RSTeams.Mode.INDIVIDUAL, [[1, false], [2, true, "bot"]])
	check.call(_cells(game) == [[1, 0, 0], [2, 1, 0]], "individual solo: the computer keeps its half")
	_drop(game)
	game = _live(RSTeams.Mode.INDIVIDUAL, [[3, true], [1, true], [4, true], [2, true]])
	RSTeams.begin_round(game)
	check.call(_cells(game) == [[1, 0, 0], [2, 1, 0], [3, 0, 1], [4, 1, 1]], "individual demo: quarters in player order")
	_drop(game)


static func _results_source(game: TeamGame) -> String:
	return str(game.ui._results_text.get_meta("rs_text_source", ""))


static func _header(place: int, team: int, score: int) -> String:
	var medal: Color = RSPodium.TRIMS[place - 1]
	return RSLang.t("[font_size=30][color=#%s]第 %d 名[/color]  [color=#%s]%s[/color]  %d 分[/font_size]") % [
		medal.to_html(false), place, RSTeams.color(team).to_html(false), RSTeams.team_name(team), score]


static func _result_cases(check: Callable) -> void:
	# Individual results: the text is exactly what finish_round() wrote before #39.
	var game := _live(RSTeams.Mode.INDIVIDUAL, [[1, false], [2, false], [3, true]])
	var scores := {1: 30, 2: 30, 3: 10}
	for p: RSPartyGame.Player in game.players.values():
		p.score = scores[p.c.player]
	game.finish_round()
	var old := PackedStringArray()
	var places := [1, 1, 3]
	var list := game.ranked_players()
	for i in list.size():
		var p: RSPartyGame.Player = list[i]
		var medal: Color = RSPodium.TRIMS[places[i] - 1]
		old.append(RSLang.t("[font_size=30][color=#%s]第 %d 名[/color]  [color=#%s]P%d[/color]  %d 分[/font_size]\n[color=#%s]%s[/color]") % [
			medal.to_html(false), places[i], game.color_of(p).to_html(false), p.c.player, p.score,
			RSUi.TEXT_MUTED.to_html(false), RSProfiles.bbcode(game.name_of(p)) + " · " + game._result_detail(p)])
	check.call(_results_source(game) == "\n".join(old), "individual results text unchanged")
	check.call(game.oled[1]["main"] == "#1" and game.oled[1]["sub"] == "30 PTS" and game.oled[3]["main"] == "#3", "individual OLED unchanged")
	check.call(RSTeams.lobby_line(game) == "", "individual lobby has no pairing line")
	_drop(game)
	# 2v2: one block per side, members under it; OLED shows the side's place and score.
	game = _live(RSTeams.Mode.TEAMS, [[1, false], [2, false], [3, false], [4, false]])
	RSTeams.begin_round(game)
	scores = {1: 5, 2: 20, 3: 7, 4: 1}
	for p: RSPartyGame.Player in game.players.values():
		p.score = scores[p.c.player]
	list = game.ranked_players()
	var lines := RSTeams.result_lines(game, list, RSTeams.places(game, list))
	check.call(lines.size() == 6 and lines[0] == _header(1, 1, 21) and lines[3] == _header(2, 0, 12), "2v2 results: blue first with 21, red second with 12")
	check.call(lines[1].contains("P2") and lines[2].contains("P4") and lines[4].contains("P3") and lines[5].contains("P1"), "members listed under their side")
	game.finish_round()
	check.call(_results_source(game).begins_with("\n".join(lines)), "finish_round shows the side blocks")
	check.call(game.oled[2]["main"] == "#1" and game.oled[2]["sub"] == "21 PTS" and game.oled[1]["main"] == "#2" and game.oled[1]["sub"] == "12 PTS",
		"2v2 OLED: side place and side score")
	_drop(game)
	game = _live(RSTeams.Mode.TEAMS, [[1, false], [2, false], [3, false], [4, false]])
	RSTeams.begin_round(game)
	for p: RSPartyGame.Player in game.players.values():
		p.score = 4
	list = game.ranked_players()
	lines = RSTeams.result_lines(game, list, RSTeams.places(game, list))
	check.call(lines[0] == _header(1, 0, 8) and lines[3] == _header(1, 1, 8), "tied sides are both first")
	_drop(game)
	# Lobby preview: pure, fillers included, no Player touched.
	game = _live(RSTeams.Mode.TEAMS, [[1, false], [2, false], [3, false]])
	var line := RSTeams.lobby_line(game)
	var cpu := RSLang.t("电脑")
	check.call(line.count(cpu) == 1 and line.find("P3") < line.find("P2") and line.find(cpu) > line.find("P2"),
		"lobby preview: P1 / P3 red, P2 and one computer blue")
	check.call(game.players.size() == 3 and _teams(game) == [-1, -1, -1], "lobby preview changes no player")
	_drop(game)
	game = _live(RSTeams.Mode.TEAMS, [])
	check.call(RSTeams.lobby_line(game) == "", "empty lobby has no pairing line")
	_drop(game)

