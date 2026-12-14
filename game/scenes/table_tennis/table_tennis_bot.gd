class_name RSTableTennisBot
extends RefCounted
## One computer player's decisions. Tiers change only when it commits, where it aims and how
## much spin or pace it chooses; ball and racket limits and the legal hitting order stay the
## same as for people. Each bot draws from its own RNG, seeded from the match seed and its
## participant ID, so one bot's choices never shift another's.

enum Level { EASY, NORMAL, HARD }

const REACTION := [0.24, 0.16, 0.10] ## s after the opponent's contact before it may hit
const SPIN_USE := [0.20, 0.55, 0.85] ## fraction of the full topspin request
const SMASH_CHANCE := [0.05, 0.20, 0.40] ## when the ball sits high enough to smash
const PLACEMENT := 0.08 ## m of aiming error either way at bot_error() = 1
const MISS_CHANCE := 0.18 ## without a solo ability (demo, filler, party computer)
const SMASH_HEIGHT := 1.02 ## m above the floor at contact
const SMASH_SPEED := 7.2 ## m/s, inside the 8 m/s racket limit people have
const SEED_STRIDE := 7919


class Plan:
	var hit := false
	var offset := Vector2.ZERO ## m, x across the table, y along it
	var spin := 0.0 ## 0..1 of the full topspin request
	var smash := false


var level := Level.NORMAL
var error := 1.0
var ability := -1.0
var _rng := RandomNumberGenerator.new()


func _init(seed_value := 0, participant := 0) -> void:
	_rng.seed = seed_value + participant * SEED_STRIDE


func configure(tier: Level, error_scale: float, ability_value: float) -> void:
	## error_scale is RSPartyGame.bot_error(), ability_value bot_ability() (-1 outside solo).
	level = tier
	error = maxf(error_scale, 0.0)
	ability = ability_value


func reaction_ticks() -> int:
	return roundi(REACTION[level] * RSBallFlight.HZ)


func miss_chance() -> float:
	return clampf(1.0 - ability, 0.0, 1.0) if ability >= 0.0 else MISS_CHANCE


func decide(height: float) -> Plan:
	## One decision per incoming ball. Always draws the same number of values so a miss does
	## not change what later decisions see.
	var plan := Plan.new()
	var roll := _rng.randf()
	var across := _rng.randf_range(-1.0, 1.0)
	var along := _rng.randf_range(-1.0, 1.0)
	var spin_roll := _rng.randf_range(0.6, 1.0)
	var smash_roll := _rng.randf()
	plan.hit = roll >= miss_chance()
	plan.offset = Vector2(across, along) * PLACEMENT * error
	plan.spin = SPIN_USE[level] * spin_roll
	plan.smash = height >= SMASH_HEIGHT and smash_roll < SMASH_CHANCE[level]
	return plan
