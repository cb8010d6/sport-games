class_name RSTableTennisHud
extends RefCounted
## Broadcast scoreboard on the shared overlay: both sides' names (player numbers, not only
## colour), raw 0–15 points, who serves, 赛点 and the deuce service rule. Reads the rules and
## never changes them. Sizes are pixels at text scale k = 1.

const BOARD_WIDTH := 470.0
const BOARD_HEIGHT := 58.0
const BOARD_TOP := 12.0
const STRIPE := 6.0
const MARK := 10.0 ## serve marker square
const NAME_SIZE := 18.0
const SCORE_SIZE := 34.0
const NOTE_SIZE := 18.0


static func side_label(players: Array, team: int) -> String:
	## "P1" or "P1 · P3" in participant order; computers read 电脑. players are in the match's
	## participant order (A1, B1, A2, B2), so team members are every other entry.
	var names := PackedStringArray()
	for i in range(team, players.size(), 2):
		var p: RSPartyGame.Player = players[i]
		names.append(RSLang.t("电脑") if p.filler or p.c.kind == "bot" else "P%d" % p.c.player)
	return " · ".join(names)


static func notice(rules: RSTableTennisRules) -> String:
	## The line under the board: match point first, then the deuce service rule.
	for team in 2:
		if rules.match_point(team):
			return RSLang.t("赛点 · %s") % RSTeams.team_name(team)
	if mini(rules.points[0], rules.points[1]) >= RSTableTennisRules.DEUCE and not rules.finished:
		return RSLang.t("平分 · 每分换发")
	return ""


static func draw_board(game: RSPartyGame, o: Control, rules: RSTableTennisRules, players: Array, k: float) -> void:
	var width := BOARD_WIDTH * k
	var height := BOARD_HEIGHT * k
	var rect := Rect2(o.size.x * 0.5 - width * 0.5, BOARD_TOP * k, width, height)
	game.draw_box(o, rect, RSUi.PANEL_BG)
	var serving := RSTableTennisRules.side_of(rules.server)
	for team in 2:
		var left := team == 0
		var colour := RSTeams.color(team)
		var stripe_x := rect.position.x if left else rect.end.x - STRIPE * k
		game.draw_box(o, Rect2(stripe_x, rect.position.y, STRIPE * k, height), colour, 0.0)
		var inset := (STRIPE + 10.0) * k
		if team == serving and not rules.finished:
			# Serve marker: a square beside the stripe, so it does not depend on colour alone.
			var mark := Rect2(0.0, rect.position.y + height * 0.5 - MARK * k * 0.5, MARK * k, MARK * k)
			mark.position.x = rect.position.x + inset if left else rect.end.x - inset - MARK * k
			game.draw_box(o, mark, RSUi.ACCENT, 0.0)
			inset += (MARK + 8.0) * k
		var edge := rect.position.x + inset if left else rect.end.x - inset
		game.draw_text(o, side_label(players, team), Vector2(edge, rect.position.y + height * 0.62),
			NAME_SIZE * k, RSUi.TEXT, false, not left)
		var score_x := rect.position.x + width * (0.40 if left else 0.60)
		game.draw_text(o, str(rules.points[team]), Vector2(score_x, rect.position.y + height * 0.72),
			SCORE_SIZE * k, colour.lightened(0.35), true, false, game.num_font)
	game.draw_text(o, ":", Vector2(rect.position.x + width * 0.5, rect.position.y + height * 0.68),  # no-i18n
		SCORE_SIZE * 0.8 * k, RSUi.TEXT_MUTED, true, false, game.num_font)
	var note := notice(rules)
	if not note.is_empty():
		game.draw_pill(o, note, Vector2(o.size.x * 0.5, rect.end.y + 22.0 * k), NOTE_SIZE * k, RSUi.HIGHLIGHT)
