class_name RSTeams
extends RefCounted
## Versus and teams for RSPartyGame: static helpers with no state of their own. The sides live
## in Player.team (0 = 红队, 1 = 蓝队, -1 = none); RSPartyGame calls begin_round() when the
## countdown starts and end_round() back in the lobby, and asks ranked_players() / places() for
## the results. A game's mode comes from its manifest (RSGameModule.mode) through the
## _team_mode() hook:
##   INDIVIDUAL "individual" 各打各的: no sides. Nothing here changes the round (ranking, places,
##                           results stay exactly as they were).
##   VERSUS     "versus"     同场对战: two sides of one (1v1).
##   TEAMS      "teams"      组队: two sides of two (2v2).
## A game may size the sides by player count with _team_size(count) (table tennis: 1v1 for two
## players, 2v2 for three or four); a side never holds more than MAX_SIDE.
##
## When the countdown starts, fill() completes the sides with computer fillers (Player.filler,
## also fake) on free player numbers; end_round() removes them, so the lobby, readiness and
## tournament entry never see them.
##
## Ranking with sides: a side scores game._team_score(members) (default: the sum of Player.score).
## Sides are ranked by that score, best first (ties: lower team number first); inside a side by
## personal score, then player number. Every member takes the side's place (1 + the number of
## sides with a strictly higher score), so a tie puts both sides first, and RSTournament.record()
## gives all members of a side the same party points.

enum Mode { INDIVIDUAL, VERSUS, TEAMS }

const MODE_IDS := ["individual", "versus", "teams"]   ## must equal RSGameModule.MODES
const MAX_SIDE := 2
const NAMES := ["红队", "蓝队"]                          ## translation keys
const COLORS := [Color("ef4444"), Color("3b82f6")]
const ACCESSIBLE_COLORS := [Color("d55e00"), Color("0072b2")]   ## Okabe-Ito, for RSSettings.color_safe
## Filler controller ids are FILLER_ID - k (k = 0, 1, ...). Real controllers are 0..255, the
## solo computer -1 and --demo bots 200+, so they never collide.
const FILLER_ID := -10
const BOT_COLOR := RSUi.TEXT_MUTED   ## fillers are neutral grey, never a player colour


static func mode_from_id(id: String) -> int:
	## A manifest mode id; unknown ids are INDIVIDUAL.
	return maxi(MODE_IDS.find(id), Mode.INDIVIDUAL)


static func mode_of(game_id: String) -> int:
	## The mode in a game's manifest (hidden games included); INDIVIDUAL when there is none.
	var m := RSCatalog.module(game_id, true)
	return Mode.INDIVIDUAL if m == null else mode_from_id(m.mode)


static func default_size(mode: int, _count: int) -> int:
	## Players per side for a mode: none for INDIVIDUAL, one for VERSUS, two for TEAMS.
	match mode:
		Mode.VERSUS:
			return 1
		Mode.TEAMS:
			return 2
	return 0


static func teamed(game: RSPartyGame) -> bool:
	return game._team_mode() != Mode.INDIVIDUAL


static func side_size(game: RSPartyGame, count: int) -> int:
	## Players per side for `count` participants; 0 without sides.
	if not teamed(game):
		return 0
	return clampi(game._team_size(count), 1, MAX_SIDE)


static func color(team: int) -> Color:
	var colors: Array = ACCESSIBLE_COLORS if RSSettings.color_safe else COLORS
	return colors[clampi(team, 0, 1)]


static func team_name(team: int) -> String:
	return RSLang.t(NAMES[clampi(team, 0, 1)])


# --------------------------------------------------------------------------- sides ----

static func assign(list: Array, size: int) -> void:
	## Default _assign_teams: `list` (lineup() order) alternates sides 0, 1, 0, 1, so people
	## face each other before any computer does: H1 -> 0, H2 -> 1, H3 -> 0, H4 -> 1. `size` is
	## the side capacity; a game's manifest player range keeps the list within 2 * size.
	for i in list.size():
		(list[i] as RSPartyGame.Player).team = i % 2 if size > 0 else -1


static func begin_round(game: RSPartyGame) -> void:
	## Countdown: complete the sides with fillers, then assign them (or clear them when the
	## game has none). The side size comes from the count before the fillers join.
	if not teamed(game):
		_unassign(game)
		return
	var size := side_size(game, game.players.size())
	fill(game)
	game._assign_teams(lineup(game), size)


static func end_round(game: RSPartyGame) -> void:
	## Lobby: drop the fillers and forget the sides.
	clear(game)
	_unassign(game)


static func fill(game: RSPartyGame) -> void:
	## Add computer fillers on the free player numbers (lowest first) until both sides are
	## full: 2 * side_size(game, current count) participants. Demo bots and the solo computer
	## count as participants. Fillers are fake (the game drives them like demo bots), never
	## record, never get solo stars or party points, and leave again in end_round().
	var need := 2 * side_size(game, game.players.size())
	var k := 0
	for slot in range(1, 5):
		if game.players.size() >= need:
			return
		if game.players.values().any(func(p: RSPartyGame.Player) -> bool: return p.c.player == slot):
			continue
		var c := RSController.new()
		c.id = FILLER_ID - k
		c.player = slot
		c.kind = "bot"
		c.display_name = RSLang.t("电脑")
		c.connected = true
		game._add_player(c, true, true)
		k += 1


static func clear(game: RSPartyGame) -> void:
	## Remove every filler from the game.
	for p: RSPartyGame.Player in fillers(game):
		game._remove_player(p.c.id)


static func fillers(game: RSPartyGame) -> Array:
	## The current fillers, by player number.
	return game.ordered().filter(func(p: RSPartyGame.Player) -> bool: return p.filler)


static func lineup(game: RSPartyGame) -> Array:
	## Assignment order: people (not fake) by player number, then computer players by number.
	var list := game.ordered()
	list.sort_custom(func(a: RSPartyGame.Player, b: RSPartyGame.Player) -> bool:
		return not a.fake if a.fake != b.fake else a.c.player < b.c.player)
	return list


static func members(game: RSPartyGame, team: int) -> Array:
	## A side's players by player number.
	return game.ordered().filter(func(p: RSPartyGame.Player) -> bool: return p.team == team)


static func sum_score(list: Array) -> int:
	## Default _team_score: the side's total.
	var total := 0
	for p: RSPartyGame.Player in list:
		total += p.score
	return total


static func team_score(game: RSPartyGame, team: int) -> int:
	return game._team_score(members(game, team))


static func side(team: int) -> float:
	## Which end of a shared court a side plays from: red +1.0 (the +Z end, facing -Z, the
	## camera's default forward), blue -1.0; 1.0 without a side. Games put p.cam behind it.
	return -1.0 if team == 1 else 1.0


# --------------------------------------------------------------------------- views ----

static func wants_view(game: RSPartyGame, p: RSPartyGame.Player) -> bool:
	## Whether a participant gets a split-screen cell: never a filler, nor the solo computer
	## (kind "bot") of a game with sides, so one person against the computer fills the screen.
	## Decided when the player joins: it reads only filler and kind, never team.
	if p.filler:
		return false
	return not (teamed(game) and p.c.kind == "bot")


static func view_order(game: RSPartyGame) -> Array:
	## The participants with a cell, in layout order. Without sides: player number (as always).
	## With sides: red, then blue, each by player number (anyone not yet on a side last);
	## RSPartyViews.layout() puts red in the left column and blue in the right.
	var list: Array = game.ordered().filter(func(p: RSPartyGame.Player) -> bool: return p.cell != null)
	if not teamed(game):
		return list
	var result: Array = []
	for team in [0, 1, -1]:
		result.append_array(list.filter(func(p: RSPartyGame.Player) -> bool: return p.team == team))
	return result


static func _unassign(game: RSPartyGame) -> void:
	for p: RSPartyGame.Player in game.players.values():
		p.team = -1


# ------------------------------------------------------------------------- ranking ----

static func _groups(game: RSPartyGame) -> Array:
	## [[score, members, build order]] best first: each side with members, then everyone without a side
	## (only before the countdown) on their own with their own score.
	var rows: Array = []
	for team in 2:
		var list := members(game, team)
		if not list.is_empty():
			list.sort_custom(_by_score)
			rows.append([game._team_score(list), list, rows.size()])
	var loose: Array = game.ordered().filter(func(p: RSPartyGame.Player) -> bool: return p.team < 0)
	loose.sort_custom(_by_score)
	for p: RSPartyGame.Player in loose:
		rows.append([p.score, [p], rows.size()])
	# sort_custom is not stable: equal scores keep the order built above (red, blue, loose).
	rows.sort_custom(func(a: Array, b: Array) -> bool:
		return int(a[0]) > int(b[0]) if a[0] != b[0] else int(a[2]) < int(b[2]))
	return rows


static func _by_score(a: RSPartyGame.Player, b: RSPartyGame.Player) -> bool:
	return a.score > b.score if a.score != b.score else a.c.player < b.c.player


static func ranked_players(game: RSPartyGame) -> Array:
	## Sides by side score (ties: red first), members by personal score then player number.
	var list: Array = []
	for row: Array in _groups(game):
		list.append_array(row[1])
	return list


static func places(game: RSPartyGame, list: Array) -> PackedInt32Array:
	## The place of each player in `list` (ranked_players() order).
	## Without sides: competition ranking along `list` (30 / 30 / 10 -> 1, 1, 3), as always.
	## With sides: 1 + the number of sides scoring strictly more (two sides -> 1, 1, 2, 2;
	## a tie -> 1, 1, 1, 1), the same for every member.
	var result := PackedInt32Array()
	if not teamed(game):
		var rank := 1
		for i in list.size():
			if i > 0 and (list[i] as RSPartyGame.Player).score != (list[i - 1] as RSPartyGame.Player).score:
				rank = i + 1
			result.append(rank)
		return result
	var rows := _groups(game)
	var place_of := {}
	for row: Array in rows:
		var above := 0
		for other: Array in rows:
			above += int(int(other[0]) > int(row[0]))
		for p: RSPartyGame.Player in row[1]:
			place_of[p] = 1 + above
	for p: RSPartyGame.Player in list:
		result.append(int(place_of.get(p, list.size())))
	return result
