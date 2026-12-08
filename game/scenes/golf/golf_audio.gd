class_name RSGolfAudio
extends Node
## Live golf sound cues and loop ownership. Replay samples never call this node.

const AMBIENCE_IDS := ["links_amb", "park_amb"]
const HIT := "golf_hit"
const PUTT := "golf_putt"
const CUP := "golf_cup"
const SPLASH := "golf_splash"
const CELEBRATION := "applause"
const AMBIENCE_LEVEL := -21.0 ## dB
const CELEBRATION_LEVEL := -16.0 ## dB
const CHEER_SECONDS := 1.4

var _ambience_id := ""
var _ambience: AudioStreamPlayer
var _cheer: AudioStreamPlayer
var _cheer_left := 0.0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	RSSfx.warm_up([HIT, PUTT, CUP, SPLASH, CELEBRATION, "swish", "thud"] + AMBIENCE_IDS)


func begin(ambience: String) -> void:
	stop()
	if ambience in AMBIENCE_IDS:
		_ambience_id = ambience
		if not get_tree().paused:
			_start_ambience()


func stop() -> void:
	_ambience_id = ""
	_stop_loops()


func shot(putting: bool) -> void:
	if not get_tree().paused:
		if not putting:
			RSSfx.play(self, "swish", -11.0)
		RSSfx.play(self, PUTT if putting else HIT)


func land() -> void:
	if not get_tree().paused:
		RSSfx.play(self, "thud", -12.0)


func splash() -> void:
	if not get_tree().paused:
		RSSfx.play(self, SPLASH)


func cup(celebrate: bool) -> void:
	if get_tree().paused:
		return
	RSSfx.play(self, CUP)
	if not celebrate:
		return
	if not is_instance_valid(_cheer):
		_cheer = RSSfx.loop(self, CELEBRATION)
		_cheer.volume_db = CELEBRATION_LEVEL
	_cheer_left = CHEER_SECONDS


func _process(delta: float) -> void:
	if _cheer_left <= 0.0:
		return
	_cheer_left = maxf(0.0, _cheer_left - delta)
	if _cheer_left == 0.0:
		_release(_cheer)
		_cheer = null


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_PAUSED:
			_stop_loops()
		NOTIFICATION_UNPAUSED:
			if not _ambience_id.is_empty():
				_start_ambience()


func _exit_tree() -> void:
	stop()


func _start_ambience() -> void:
	if not is_instance_valid(_ambience):
		_ambience = RSSfx.loop(self, _ambience_id)
		_ambience.volume_db = AMBIENCE_LEVEL


func _stop_loops() -> void:
	_release(_ambience)
	_release(_cheer)
	_ambience = null
	_cheer = null
	_cheer_left = 0.0


static func _release(player: AudioStreamPlayer) -> void:
	if is_instance_valid(player):
		player.stop()
		player.queue_free()
