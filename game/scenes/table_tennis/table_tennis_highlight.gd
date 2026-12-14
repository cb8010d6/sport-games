class_name RSTableTennisHighlight
extends RefCounted
## The match's best rally for the results replay. A rolling buffer keeps the last WINDOW
## seconds of the shared world (ball and the four virtual paddles); when a point ends and
## beats the stored best, that stretch is frozen as the new best clip. Frames carry match
## clock seconds, so the picked clip does not depend on the frame rate. Never touches physics,
## rules or input. Both buffers hold at most WINDOW * RSReplay.RECORD_HZ frames.

const WINDOW := 4.0 ## s of rolling history and longest clip
const SPEED := 0.5 ## replay speed
const PLAY_SECONDS := WINDOW / SPEED ## s of wall time for the longest replay
const LEAD_IN := 0.5 ## s of the toss kept before the serve contact
const SMASH_SPEED := 6.5 ## m/s off the racket that counts as a smash
const MAX_FRAMES := 480 ## design budget per buffer


class Candidate:
	var smash := false
	var hits := 0
	var start := 0 ## match tick of the serve contact

	func _init(was_smash := false, hit_count := 0, start_tick := 0) -> void:
		smash = was_smash
		hits = hit_count
		start = start_tick


var best: Candidate = null
var clip: Array = []
var _rolling: Array = []


static func valid(point: Dictionary) -> bool:
	## A point with a winner and at least one legal contact; lets and serve timeouts are not.
	return int(point["winner"]) >= 0 and int(point["hits"]) > 0 and int(point["start"]) >= 0


static func better(offered: Candidate, current: Candidate) -> bool:
	## Smash winners first, then more legal contacts, then the earlier rally.
	if current == null:
		return true
	if offered.smash != current.smash:
		return offered.smash
	if offered.hits != current.hits:
		return offered.hits > current.hits
	return offered.start < current.start


func reset() -> void:
	best = null
	clip = []
	_rolling = []


func record(match_state: RSTableTennisMatch) -> void:
	var time := float(match_state.rules.tick) / RSBallFlight.HZ
	if not RSReplay.due(_rolling, time):
		return
	RSReplay.record(_rolling, {"t": time, "ball": match_state.flight.position(),
		"runners": match_state.runners.duplicate()}, WINDOW)


func point_finished(point: Dictionary) -> bool:
	## Offer the point that just ended; returns whether it became the best clip.
	if not valid(point):
		return false
	var offered := Candidate.new(bool(point["smash"]), int(point["hits"]), int(point["start"]))
	if not better(offered, best):
		return false
	var from := float(point["start"]) / RSBallFlight.HZ - LEAD_IN
	var frames := RSReplay.since(_rolling, from)
	if frames.size() < 2:
		return false
	best = offered
	clip = frames # since() builds a new array: later rolling never overwrites it.
	return true


func frames() -> int:
	return _rolling.size()


func seconds() -> float:
	## Wall-clock length of the replay, 0 without a clip.
	return minf(RSReplay.duration(clip) / SPEED, PLAY_SECONDS)
