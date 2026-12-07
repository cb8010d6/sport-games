class_name RSGolfHud
extends RefCounted
## Broadcast HUD and scorecard drawn through RSPartyGame's shared theme.

const CLUBS := ["一号木", "三号木", "7号铁", "挖起杆"]


static func club_name(state: RSGolfState) -> String:
	match state.stroke_mode:
		RSGolfShot.Mode.PUTT:
			return RSLang.t("推杆")
		RSGolfShot.Mode.CHIP:
			return RSLang.t("挖起杆 · 切杆")
	return RSLang.t(CLUBS[state.club])


static func draw_player(game: RSPartyGame, hud: Control, state: RSGolfState, hole: int,
		par: int, distance: float, lie: int, wind: Vector3, camera: Camera3D, k: float) -> void:
	var size := hud.size
	var numbers := RSUi.font_numeric()
	game.draw_text(hud, RSLang.t("第 %d 洞 · 标准杆 %d") % [hole + 1, par],
		Vector2(size.x - 14.0 * k, 29.0 * k), 23.0 * k, RSUi.TEXT, false, true)
	game.draw_text(hud, RSLang.t("到旗杆 %.0f 米") % distance,
		Vector2(size.x - 14.0 * k, 56.0 * k), 23.0 * k, RSUi.TEXT, false, true, numbers)
	var left := 14.0 * k
	game.draw_text(hud, RSLang.t("积分"), Vector2(left, 84.0 * k), 16.0 * k, RSUi.TEXT_MUTED)
	var wind_at := Vector2(size.x - 104.0 * k, 84.0 * k)
	var wind_local := camera.global_basis.inverse() * wind
	var arrow := Vector2(wind_local.x, wind_local.z).normalized() * 10.0 * k
	hud.draw_line(wind_at - arrow, wind_at + arrow, RSUi.ACCENT, 2.0 * k, true)
	hud.draw_line(wind_at + arrow, wind_at + arrow.rotated(2.5) * 0.7, RSUi.ACCENT, 2.0 * k, true)
	game.draw_text(hud, RSLang.t("%.1f 米/秒") % wind.length(),
		Vector2(size.x - left, wind_at.y + 6.0 * k), 17.0 * k, RSUi.TEXT, false, true, numbers)
	var bottom := size.y - 19.0 * k
	game.draw_text(hud, RSLang.t("%s · %s · 第 %d 杆") % [
		club_name(state), RSLang.t(RSGolfCourse.LIE_NAMES[lie]),
		state.rules.stroke_count() + int(not state.done and not state.flying)],
		Vector2(left, bottom - 26.0 * k), 22.0 * k, RSUi.TEXT)
	if state.armed:
		var width := minf(190.0 * k, size.x * 0.5)
		var meter := Rect2(Vector2(left, bottom - 11.0 * k), Vector2(width, 8.0 * k))
		game.draw_box(hud, meter, RSUi.PANEL_BG)
		meter.size.x *= state.swing.power_preview
		if meter.size.x > 0.0:
			game.draw_box(hud, meter, RSUi.ACCENT)
	elif not state.done and not state.flying:
		game.draw_text(hud, RSLang.t("A 选杆 · B 按住挥动 · C 切换打法"),
			Vector2(left, bottom), 16.0 * k, RSUi.TEXT_MUTED)


static func card(game: RSPartyGame, overlay: Control, entries: Array[Dictionary], results: bool,
		can_continue: bool, k: float) -> void:
	if entries.is_empty():
		return
	var available := overlay.size.x * (0.5 if results else 1.0)
	k = minf(k, available / 720.0)
	var width := 670.0 * k
	var left := (available - width) * 0.5
	var height := (155.0 + entries.size() * 37.0) * k
	var top := overlay.size.y - height - 16.0 * k if results else overlay.size.y * 0.5 - 123.0 * k
	if not results:
		game.draw_box(overlay, Rect2(Vector2.ZERO, overlay.size), RSUi.SCRIM)
	game.draw_box(overlay, Rect2(Vector2(left, top), Vector2(width, height)), RSUi.SURFACE)
	game.draw_box(overlay, Rect2(Vector2(left, top), Vector2(width, 3.0 * k)), RSUi.ACCENT)
	var middle := left + width * 0.5
	game.draw_text(overlay, RSLang.t("三洞记分卡"), Vector2(middle, top + 37.0 * k),
		28.0 * k, RSUi.TEXT, true, false, RSUi.font_bold())
	game.draw_text(overlay, RSLang.t("标准杆 2 分，每少 1 杆 +1 分"), Vector2(middle, top + 66.0 * k),
		17.0 * k, RSUi.TEXT_MUTED, true)
	var column := (width - 36.0 * k) / 6.0
	var origin := left + 18.0 * k + column * 0.5
	for i in 3:
		_cell(game, overlay, RSLang.t("第 %d 洞") % (i + 1), origin, column, i + 1, top + 101.0 * k, k, RSUi.TEXT_MUTED)
	_cell(game, overlay, RSLang.t("总杆"), origin, column, 4, top + 101.0 * k, k, RSUi.TEXT_MUTED)
	_cell(game, overlay, RSLang.t("积分"), origin, column, 5, top + 101.0 * k, k, RSUi.ACCENT)
	for i in entries.size():
		var entry := entries[i]
		var y := top + (135.0 + i * 37.0) * k
		_cell(game, overlay, "P%d" % entry["slot"], origin, column, 0, y, k, entry["color"])
		var holes: Array = entry["holes"]
		for j in holes.size():
			var row: Dictionary = holes[j]
			var label := "–"
			var tint := RSUi.TEXT_MUTED
			if row["status"] >= RSGolfRules.Status.HOLED:
				var relative := int(row["strokes"]) - int(row["par"])
				tint = RSUi.GOOD if relative < 0 else (RSUi.HIGHLIGHT if relative > 0 else RSUi.TEXT)
				var cap := _cap_reason(row["reason"]) if row["status"] == RSGolfRules.Status.CAPPED else ""
				label = "%d (%s) / %d %s" % [row["strokes"], _relative(relative), row["points"], cap]
			_cell(game, overlay, label, origin, column, j + 1, y, k, tint)
		_cell(game, overlay, "%d (%s)" % [entry["strokes"], _relative(entry["relative"])],
			origin, column, 4, y, k, RSUi.TEXT)
		_cell(game, overlay, str(entry["score"]), origin, column, 5, y, k, RSUi.ACCENT)
	if can_continue:
		game.draw_pill(overlay, RSLang.t("所有真人按 A 继续"), Vector2(middle, top + height - 15.0 * k), 17.0 * k, RSUi.ACCENT)


static func _cell(game: RSPartyGame, overlay: Control, label: String, origin: float,
		width: float, index: int, y: float, k: float, color: Color) -> void:
	var font := RSUi.font_numeric()
	var size := RSUi.fit_text_size(label, 19.0 * k, width - 8.0 * k, 27.0 * k, 27.0 * k, font, true)
	game.draw_text(overlay, label, Vector2(origin + width * index, y),
		size / RSSettings.TEXT_SCALES[RSSettings.text_size], color, true, false, font)


static func _cap_reason(reason: String) -> String:
	match reason:
		"timeout":
			return RSLang.t("超时")
		"penalty_limit":
			return RSLang.t("罚杆封顶")
	return RSLang.t("上限")


static func _relative(value: int) -> String:
	return "E" if value == 0 else "%+d" % value
