extends Node
## Verifies the owned golf loops and live cue routing with the dummy audio driver.

var _checks := 0
var _failures := 0


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var cues := RSGolfAudio.new()
	add_child(cues)
	for id: String in ["golf_hit", "golf_putt", "golf_cup", "golf_splash", "links_amb", "park_amb"]:
		var loop := id in RSGolfAudio.AMBIENCE_IDS
		var stream := RSSfx.stream(id) as AudioStreamWAV
		_check(ResourceLoader.exists("res://assets/sfx/" + id + ".wav") and stream != null, id + " resolves to a recorded WAV")
		if stream != null:
			_check((stream.loop_mode == AudioStreamWAV.LOOP_FORWARD) == loop, id + " has the expected loop mode")
			_check(RSAudio.bus_for(id) == (RSAudio.AMBIENCE if loop else RSAudio.SFX), id + " uses the shared bus")
	cues.begin("links_amb")
	var first := cues._ambience
	_check(is_instance_valid(first) and first.playing, "round starts its ambient loop")
	cues.cup(true)
	var cheer := cues._cheer
	cues.cup(true)
	_check(cheer == cues._cheer and cheer.playing, "simultaneous celebrations share one loop")
	cues._process(RSGolfAudio.CHEER_SECONDS)
	_check(not cheer.playing and cues._cheer == null and first.playing, "cheer expires without cutting ambience")
	get_tree().paused = true
	await get_tree().process_frame
	_check(cues._ambience == null and cues._cheer == null, "pause releases both loops")
	get_tree().paused = false
	await get_tree().process_frame
	_check(is_instance_valid(cues._ambience) and cues._ambience.playing, "resume restores the current map ambience")
	var previous := cues._ambience
	cues.begin("park_amb")
	_check(not previous.playing and cues._ambience != previous and cues._ambience.stream == RSSfx.stream("park_amb"),
		"restart or map change drops the old ambience")
	var current := cues._ambience
	cues.stop()
	_check(not current.playing and cues._ambience == null and cues._cheer == null, "results or lobby stop the live loops")
	cues.queue_free()
	await get_tree().process_frame
	await _round_lifecycle()
	print("RS_GOLF_AUDIO_TESTS: %d checks, %d failures" % [_checks, _failures])
	RSExit.quit(get_tree(), int(_failures != 0))


func _round_lifecycle() -> void:
	var golf := preload("res://scenes/golf/golf_game.tscn").instantiate() as RSGolfGame
	add_child(golf)
	golf._start_countdown()
	var first := golf._audio._ambience
	_check(is_instance_valid(first) and first.playing, "golf countdown starts live ambience")
	golf.restart_round()
	_check(golf.phase == RSPartyGame.Phase.LOBBY and golf._audio._ambience == null,
		"game restart stops the previous round loop")
	golf._load_map(1)
	golf._start_countdown()
	var park := golf._audio._ambience
	_check(is_instance_valid(park) and park.stream == RSSfx.stream("park_amb"),
		"the next countdown uses the changed map")
	golf.finish_round()
	_check(golf.phase == RSPartyGame.Phase.RESULTS and golf._audio._ambience == null,
		"game results stop the round ambience")
	golf._start_countdown()
	var exiting := golf._audio._ambience
	remove_child(golf)
	_check(is_instance_valid(exiting) and not exiting.playing, "leaving the game tree stops playback")
	golf.queue_free()
	await get_tree().process_frame


func _check(ok: bool, message: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		push_error("Golf audio check failed: " + message)
