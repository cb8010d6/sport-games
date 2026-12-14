extends RefCounted
## Exercise aim recovery through the same button and sample callbacks as a human player.

const DT := 0.02


static func _sample(game: RSGolfGame, p: RSPartyGame.Player, pose: Quaternion, rate := Vector3.ZERO) -> void:
	p.c.push_sample(p.c.sample_time + DT, pose, rate, Vector3.ZERO, Vector3.ZERO)
	game._on_samples_received(p.c, 1)
	game._advance_input(p, DT)


static func run(game: RSGolfGame, p: RSPartyGame.Player, check: Callable) -> void:
	var state := p.data as RSGolfState
	var initial_distance := state.target_distance
	for reason in [RSGolfSwing.Failure.MISSED, RSGolfSwing.Failure.SLOW,
			RSGolfSwing.Failure.STALE, RSGolfSwing.Failure.CANCELLED]:
		_sample(game, p, Quaternion.IDENTITY)
		game._player_recentered(p)
		state.target_distance = 20.0
		var heading := state.heading
		game._player_button(p, RSController.BTN_B, true)
		game._player_button(p, RSController.BTN_B, false)
		_sample(game, p, Quaternion(Vector3.RIGHT, 0.18), Vector3.RIGHT * 9.0)
		match reason:
			RSGolfSwing.Failure.MISSED:
				_sample(game, p, Quaternion(Vector3.UP, 0.32) * Quaternion(Vector3.RIGHT, -0.08), Vector3.LEFT * 13.0)
			RSGolfSwing.Failure.SLOW:
				for step in 10:
					_sample(game, p, Quaternion(Vector3.RIGHT, 0.18 - 0.02 * (step + 1)), Vector3.LEFT)
			RSGolfSwing.Failure.STALE:
				game._advance_input(p, RSGolfSwing.MAX_SILENCE + 0.01)
			RSGolfSwing.Failure.CANCELLED:
				game._player_button(p, RSController.BTN_C, true)
		check.call(not state.armed and not state.requested and state.notice == RSGolfHud.failure_text(reason),
			"real swing exits with the expected reason %s" % reason)
		# A moving follow-through, followed by a hold at a very different grip.
		var resting := Quaternion.from_euler(Vector3(0.42, 0.0, 0.38))
		for i in 15:
			_sample(game, p, Quaternion.IDENTITY.slerp(resting, (i + 1) / 15.0), Vector3.RIGHT * 1.5)
		game._advance_input(p, 0.19)
		check.call(state.aim_waiting and state.heading == heading and state.target_distance == 20.0,
			"moving or repeating the last sample cannot steer after exit %s" % reason)
		for i in 18:
			_sample(game, p, resting)
		check.call(not state.aim_waiting and state.heading == heading and state.target_distance == 20.0,
			"settling captures a fresh neutral without displacing either aim axis after %s" % reason)
		for i in 20:
			_sample(game, p, resting * Quaternion(Vector3.BACK, 0.30))
		check.call(state.heading.angle_to(heading) > 0.001, "deliberate tilt works again after %s" % reason)
	_sample(game, p, Quaternion.IDENTITY)
	game._player_recentered(p)
	var before := state.heading
	state.target_distance = 20.0
	var address := Quaternion.from_euler(Vector3(-0.83, 0.0, 0.24))
	for i in 25:
		_sample(game, p, Quaternion.IDENTITY.slerp(address, (i + 1) / 25.0), Vector3.LEFT * 1.66)
	for i in 12:
		_sample(game, p, address)
	game._player_button(p, RSController.BTN_B, true)
	check.call(state.armed and before.angle_to(state.heading) < 0.001 and absf(state.target_distance - 20.0) < 0.05,
		"lowering the phone to address preserves the target when B is tapped")
	game._player_button(p, RSController.BTN_C, true)
	game._player_button(p, RSController.BTN_B, true)
	check.call(state.armed and state.heading == before and state.target_distance == 20.0,
		"a fresh B tap can immediately retry at address without neutral drift")
	game._player_button(p, RSController.BTN_C, true)
	_sample(game, p, Quaternion.IDENTITY)
	game._player_recentered(p)
	for i in 20:
		_sample(game, p, Quaternion(Vector3.RIGHT, deg_to_rad(-31.0)))
	check.call(state.target_distance > 21.0, "holding deliberate forward tilt still reaches full steering speed")
	_sample(game, p, Quaternion.IDENTITY)
	game._player_recentered(p)
	state.target_distance = initial_distance
	var heading := state.heading
	for i in 10:
		_sample(game, p, Quaternion(Vector3.BACK, deg_to_rad(3.0)))
	check.call(state.heading == heading, "repeated slight tremor is inside the captured aim deadzone")
	for i in 20:
		_sample(game, p, Quaternion(Vector3.BACK, deg_to_rad(16.0)))
	check.call(state.heading.angle_to(heading) > 0.001 and state.heading.angle_to(heading) < deg_to_rad(3.0),
		"tilt makes a bounded fine adjustment")
	game._player_recentered(p)
	check.call(state.heading.is_equal_approx(heading), "D's recenter event aims at the same flag")
