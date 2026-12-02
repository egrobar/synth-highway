class_name RivalReplay
extends RefCounted
## Plays a rival's run on a Highway from their reports (Battle.live): which lanes they hit and missed
## since their last report, and their running count of hits. Used by the miniature road in their battle
## panel (RivalHighway) and by the full-screen view you watch after running out of gas (BattleSpectate).
## (Split out of RivalHighway on 2026-12-02 so both draw the same replay.)
##
## Reports arrive about ten times a second, so the view runs behind the race (the caller's DELAY): by
## the time a note reaches the line here, the report that covers it has come in, and a hit lands on the
## note it was for (the earliest open note in that lane near the report's time; a report with more hits
## than lanes claims more notes in those lanes). A note no report claimed is a miss: it turns red and
## slides on, as on your own road. A miss with no note near it is a wrong key: the key flashes red.

## A note the rival hit reached the line here (for the spectator's melody: BattleSpectate).
signal note_hit(n: Chart.Note)

## A hit reported at race time t is for a note from MATCH_BEFORE before t to MATCH_AFTER after it: the
## report left up to a tenth of a second after the hit, plus the trip, and a hit can be a little early.
const MATCH_BEFORE := 0.6
const MATCH_AFTER := 0.2
## How long after its time an unclaimed note counts as missed here (the judge's good window).
const MISS_AFTER := 0.2

var chart: Chart
var highway: Highway
## Notes this rival has hit, by instance id: applied when the view reaches them.
var _claimed: Dictionary = {}
## The first note not yet settled (hit or missed) in time order.
var _next: int = 0
## Hit notes still being held, and keys to let up: [lane, view time].
var _holding: Array[Chart.Note] = []
var _keys_up: Array = []
## Wrong keys to flash when the view gets there: [lane, view time].
var _wrong: Array = []
var _hits_seen: int = 0


func _init(on_chart: Chart, on_highway: Highway) -> void:
	chart = on_chart
	highway = on_highway


## Joining a run already under way (the spectator's view): the notes before `view_now` are settled
## out of sight, and the hits already counted (`hits_total`) are not claimed again.
func skip_to(view_now: float, hits_total: int) -> void:
	_hits_seen = hits_total
	var notes: Array[Chart.Note] = chart.notes
	while _next < notes.size() and notes[_next].t < view_now:
		notes[_next].state = Chart.NoteState.HIT
		if notes[_next].is_hold:
			notes[_next].hold_state = Chart.HoldState.COMPLETE
		_next += 1


## True while a hit hold is still being held (the highway's hold glow, the spectator's melody).
func holding() -> bool:
	return not _holding.is_empty()


## A report from this rival arrived at race time `race_now`: the lanes hit and missed since their
## last one, and their running count of hits.
func report(hit_lanes: int, miss_lanes: int, hits_total: int, race_now: float) -> void:
	var new_hits: int = maxi(hits_total - _hits_seen, 0)
	_hits_seen = maxi(hits_total, _hits_seen)
	var lanes: Array[int] = []
	for lane: int in KeyMap.COUNT + KeyMap.SHARPS.size():
		if hit_lanes & (1 << lane):
			lanes.append(lane)
	# One note per lane named, then more in those lanes while the count says there were more hits.
	var claimed: int = 0
	var passes: int = 0
	while not lanes.is_empty() and passes < 4:
		var any := false
		for lane: int in lanes:
			if passes > 0 and claimed >= new_hits:
				break
			if _claim(lane, race_now):
				claimed += 1
				any = true
		passes += 1
		if not any or claimed >= new_hits:
			break
	for lane: int in KeyMap.COUNT + KeyMap.SHARPS.size():
		if miss_lanes & (1 << lane) and _open_note(lane, race_now) == null:
			_wrong.append([lane, race_now - 0.1])


## Claims the earliest open note in `lane` near `race_now` as hit. False when there is none.
func _claim(lane: int, race_now: float) -> bool:
	var n: Chart.Note = _open_note(lane, race_now)
	if n == null:
		return false
	_claimed[n.get_instance_id()] = true
	return true


func _open_note(lane: int, race_now: float) -> Chart.Note:
	var notes: Array[Chart.Note] = chart.notes
	for i: int in range(_next, notes.size()):
		var n: Chart.Note = notes[i]
		if n.t > race_now + MATCH_AFTER:
			break
		if n.lane == lane and n.t >= race_now - MATCH_BEFORE and not _claimed.has(n.get_instance_id()) \
				and n.state != Chart.NoteState.HIT:
			return n
	return null


## Every frame, with the view's time (the race's song time minus the caller's delay): settles the notes
## that reached the line, lets keys up, flashes wrong keys and moves the highway on.
func advance(now: float, delta: float) -> void:
	var notes: Array[Chart.Note] = chart.notes
	var i: int = _next
	while i < notes.size() and notes[i].t <= now:
		var n: Chart.Note = notes[i]
		if n.state == Chart.NoteState.PENDING:
			if _claimed.has(n.get_instance_id()):
				_hit(n, now)
			elif now - n.t > MISS_AFTER:
				n.state = Chart.NoteState.MISSED
		i += 1
	while _next < notes.size() and notes[_next].state != Chart.NoteState.PENDING:
		_next += 1
	# A late report can still claim a note shown as missed a moment ago: it was a hit after all.
	for j: int in range(maxi(_next - 8, 0), _next):
		var late: Chart.Note = notes[j]
		if late.state == Chart.NoteState.MISSED and _claimed.has(late.get_instance_id()) and now - late.t < 0.6:
			_hit(late, now)
	for k: int in range(_holding.size() - 1, -1, -1):
		if now >= _holding[k].end_time():
			_holding[k].hold_state = Chart.HoldState.COMPLETE
			_holding.remove_at(k)
	for k: int in range(_keys_up.size() - 1, -1, -1):
		if now >= float(_keys_up[k][1]):
			highway.set_key_pressed(int(_keys_up[k][0]), false)
			_keys_up.remove_at(k)
	for k: int in range(_wrong.size() - 1, -1, -1):
		if now >= float(_wrong[k][1]):
			highway.flash_wrong(int(_wrong[k][0]))
			_wrong.remove_at(k)
	highway.update_view(now, delta, not _holding.is_empty())


func _hit(n: Chart.Note, now: float) -> void:
	n.state = Chart.NoteState.HIT
	highway.celebrate(n.lane, false)
	highway.set_key_pressed(n.lane, true)
	if n.is_hold:
		n.hold_state = Chart.HoldState.HOLDING
		_holding.append(n)
		_keys_up.append([n.lane, n.end_time()])
	else:
		_keys_up.append([n.lane, now + 0.1])
	note_hit.emit(n)
