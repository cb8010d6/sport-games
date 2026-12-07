class_name RSGolfReplay
extends RefCounted
## Keeps the best legal stroke and a bounded candidate. Playback only reads recorded frames.

const CAPTURE_SECONDS := 12.0
const SPEED := 0.5
const PLAY_SECONDS := 8.0

var player := RSReplay.new()
var kind := RSGolfReplayChoice.Kind.NONE
var direction := Vector3.FORWARD
var _clip: Array = []
var _frames: Array = []
var _origin := Vector3.ZERO
var _heading := Vector3.FORWARD
var _stroke := 0
var _teed := false
var _putt := false
var _distance := 0.0


func clear() -> void:
	_clip.clear()
	_frames.clear()
	player.reset([])
	kind = RSGolfReplayChoice.Kind.NONE
	_distance = 0.0


func discard() -> void:
	_frames.clear()


func recording() -> bool:
	return not _frames.is_empty()


func begin(at: Vector3, heading: Vector3, stroke: int, teed: bool, putting: bool) -> void:
	discard()
	_origin = at
	_heading = heading
	_stroke = stroke
	_teed = teed
	_putt = putting


func capture(time: float, at: Vector3, mode: RSGolfBall.Mode, rig: RSGolferRig, force := false) -> void:
	if not force and not RSReplay.due(_frames, time):
		return
	RSReplay.record(_frames, {"t": time, "ball": at, "mode": mode, "rig": rig.global_transform,
		"pose": rig.capture()}, CAPTURE_SECONDS)


func finish(at: Vector3, holed: bool) -> void:
	var candidate := RSGolfReplayChoice.kind(holed, _stroke, _teed, _putt)
	var distance := Vector2(at.x - _origin.x, at.z - _origin.z).length()
	if _frames.size() > 1 and RSGolfReplayChoice.replaces(kind, _distance, candidate, distance):
		kind = candidate
		_distance = distance
		direction = _heading
		_clip = _frames
		_frames = []
	else:
		discard()


func prepare() -> float:
	var timeline := _clip
	if RSReplay.duration(_clip) > PLAY_SECONDS * SPEED:
		timeline = RSReplay.since(_clip, float(_clip.back()["t"]) - PLAY_SECONDS * SPEED)
	player.reset(timeline)
	return RSReplay.duration(timeline) / SPEED


func draw_pose(rig: RSGolferRig) -> Vector3:
	var a := player.a
	var b := player.b
	rig.global_transform = (a["rig"] as Transform3D).interpolate_with(b["rig"], player.weight)
	rig.show_pose(a["pose"])
	return (a["ball"] as Vector3).lerp(b["ball"], player.weight)
