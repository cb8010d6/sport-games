class_name RSGolfReplayChoice
extends RefCounted
## Selects the kind of best stroke independently of any recording or playback.

enum Kind { NONE, FIRST_VALID, DRIVE, LONG_PUTT, ACE }


static func kind(holed: bool, stroke_number: int, teed: bool, putting: bool) -> Kind:
	if holed and stroke_number == 1:
		return Kind.ACE
	if holed and putting:
		return Kind.LONG_PUTT
	if teed:
		return Kind.DRIVE
	return Kind.FIRST_VALID


static func replaces(current: Kind, current_distance: float, offered: Kind, offered_distance: float) -> bool:
	if current != offered:
		return offered > current
	return offered in [Kind.LONG_PUTT, Kind.DRIVE] and offered_distance > current_distance
