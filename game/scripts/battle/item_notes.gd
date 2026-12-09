class_name ItemNotes
extends RefCounted
## The notes two battle items put on a road, made from the receiver's own chart (Judge.extras, drawn by
## Highway beside the chart's notes; Evan, 2026-12-09: Hailstorm "nice yes", Mines "good").
##
##   Hailstorm  extra notes on the song's beat (and its eighths, at slower tempos) in the gaps between
##              the chart's notes, on home keys near the tune's last note, so they flow with it. Hit them
##              and the combo is safe (no points, and the combo neither grows nor goes: a hit that counted
##              would hand out item boxes and multiplier); miss one and the combo goes (Judge).
##   Minefield  mines on the beat in the lanes beside where the tune is, never near a note on their own key,
##              so no press meant for a note can set one off: only a press on the mine's own key does.
##
## Both start just past the road's far end, so they roll in from there like any note,
## and leave the song's own notes untouched. Deterministic for a given rng seed.
##
## One key never has two things to press (or not press) within SAME_KEY_CLEAR of each other: a chart note,
## a Hailstorm note, a mine, from this item or one still on the road from an earlier one (`taken`, the
## Judge's pending extras). Closer, their hit windows overlap and a press meant for one takes the other
## (review 2026-12-09: a chart note ate a hail press; two Hailstorms at once stacked notes on one key; a
## hail press could set off a mine beside it). Nor does hail come to a key being held, or to a hand that is.

## Nothing is placed closer than this to a chart note on any key (Hailstorm), or to another of its kind.
const HAIL_CLEAR := 0.2
const HAIL_SPACING := 0.22
## Eighths join the beats when a beat is at least this long (about 150 bpm and slower).
const EIGHTHS_FROM := 0.4
## Nothing to press, or a mine, on one key closer than this to anything else on that key: two good
## windows (Judge.GOOD_WINDOW, 0.18 each side) and a little, so their windows never touch.
const SAME_KEY_CLEAR := 0.42
const MINE_CLEAR_OWN := SAME_KEY_CLEAR
const MINE_CLEAR_ANY := 0.12
const MINE_SPACING := 0.5
## About one mine in this many seconds.
const MINE_EVERY := 1.1


static func hail(chart: Chart, from_t: float, to_t: float, rng: RandomNumberGenerator,
		taken: Array[Chart.Note] = []) -> Array[Chart.Note]:
	var out: Array[Chart.Note] = []
	var last_t: float = -INF
	for t: float in _grid(chart, from_t, to_t, true):
		if t - last_t < HAIL_SPACING or _near_any(chart, t, HAIL_CLEAR) or _near_extra(taken, t, -1, HAIL_SPACING):
			continue
		# Under a held note, hail comes to the other hand only (left: A-G, lanes 0-4; right: H-;); with both
		# hands holding, none.
		var held: int = _held_hand(chart, t)
		if held == BOTH_HANDS:
			continue
		var prev_lane: int = out[-1].lane if not out.is_empty() and t - out[-1].t < 1.0 else _lane_before(chart, t)
		if held >= 0 and (prev_lane < KeyMap.COUNT / 2) == (held == 0):
			prev_lane = KeyMap.COUNT - 1 - prev_lane
		# A step of one or two keys from the last, either way; the first of those that is free.
		var step: int = rng.randi_range(1, 2) * (1 if rng.randf() < 0.5 else -1)
		var other: int = (3 - absi(step)) * signi(step)
		var lane: int = -1
		for candidate: int in [prev_lane + step, prev_lane - step, prev_lane + other, prev_lane - other]:
			if candidate < 0 or candidate >= KeyMap.COUNT:
				continue
			if held >= 0 and (candidate < KeyMap.COUNT / 2) == (held == 0):
				continue
			if _near_lane(chart, t, candidate, SAME_KEY_CLEAR) or _in_hold(chart, t, candidate, 0.15) \
					or _near_extra(taken, t, candidate, SAME_KEY_CLEAR):
				continue
			lane = candidate
			break
		if lane < 0:
			continue
		out.append(_note(t, lane, "hail"))
		last_t = t
	return out


static func mines(chart: Chart, from_t: float, to_t: float, rng: RandomNumberGenerator,
		taken: Array[Chart.Note] = []) -> Array[Chart.Note]:
	var out: Array[Chart.Note] = []
	var last_t: float = -INF
	var grid: Array[float] = _grid(chart, from_t, to_t, true)
	var chance: float = clampf((to_t - from_t) / MINE_EVERY / float(maxi(grid.size(), 1)), 0.0, 1.0)
	for t: float in grid:
		if t - last_t < MINE_SPACING or rng.randf() > chance * 1.6:
			continue
		# Beside where the tune is: a key next to the nearest note's, either side.
		var near: int = _lane_before(chart, t)
		var lanes: Array[int] = []
		for step: int in [-1, 1, -2, 2]:
			var lane: int = near + step
			if lane >= 0 and lane < KeyMap.COUNT and not _near_lane(chart, t, lane, MINE_CLEAR_OWN) and not _in_hold(chart, t, lane, 0.25) \
					and not _near_extra(taken, t, lane, SAME_KEY_CLEAR):
				lanes.append(lane)
		if lanes.is_empty() or _near_any(chart, t, MINE_CLEAR_ANY):
			continue
		out.append(_note(t, lanes[rng.randi_range(0, mini(1, lanes.size() - 1))], "mine"))
		last_t = t
	return out


static func _note(t: float, lane: int, kind: String) -> Chart.Note:
	var n := Chart.Note.new(t, 0.0, 60, lane)
	n.extra = kind
	return n


## The song's beats (and eighths, when `eighths` and the beat is slow enough) from from_t to to_t.
static func _grid(chart: Chart, from_t: float, to_t: float, eighths: bool) -> Array[float]:
	var beat: float = chart.beat_seconds()
	var step: float = beat * 0.5 if eighths and beat >= EIGHTHS_FROM else beat
	var out: Array[float] = []
	var k: int = int(ceil((from_t - chart.beat_offset) / step))
	var t: float = chart.beat_offset + float(k) * step
	while t <= to_t:
		out.append(t)
		k += 1
		t = chart.beat_offset + float(k) * step
	return out


static func _near_any(chart: Chart, t: float, gap: float) -> bool:
	for n: Chart.Note in _around(chart, t, gap):
		if absf(n.t - t) < gap:
			return true
	return false


static func _near_lane(chart: Chart, t: float, lane: int, gap: float) -> bool:
	for n: Chart.Note in _around(chart, t, gap):
		if n.lane == lane and absf(n.t - t) < gap:
			return true
	return false


## Whether an item's note still to come (Hailstorm or mine, on `lane`, or any key for -1) is within `gap` of t.
static func _near_extra(extras: Array[Chart.Note], t: float, lane: int, gap: float) -> bool:
	for n: Chart.Note in extras:
		if n.state == Chart.NoteState.PENDING and (lane < 0 or n.lane == lane) and absf(n.t - t) < gap:
			return true
	return false


## Whether a hold (on `lane`, or on any key for -1) is down within `pad` of t.
static func _in_hold(chart: Chart, t: float, lane: int, pad: float) -> bool:
	for n: Chart.Note in _around(chart, t, 8.0):
		if n.is_hold and (lane < 0 or n.lane == lane) and n.t - pad <= t and t <= n.end_time() + pad:
			return true
	return false


## Which hand holds a note at t: 0 left, 1 right, -1 neither, BOTH_HANDS both.
const BOTH_HANDS := 2
static func _held_hand(chart: Chart, t: float) -> int:
	var hand: int = -1
	for n: Chart.Note in _around(chart, t, 8.0):
		if n.is_hold and n.t - 0.15 <= t and t <= n.end_time() + 0.15:
			var home: int = n.lane if not KeyMap.is_sharp(n.lane) else n.lane - KeyMap.SHARP_BASE
			var this_hand: int = 0 if home < KeyMap.COUNT / 2 else 1
			if hand >= 0 and hand != this_hand:
				return BOTH_HANDS
			hand = this_hand
	return hand


## The home key of the last chart note before t (sharps count as the key below them), or the middle.
static func _lane_before(chart: Chart, t: float) -> int:
	var lane: int = KeyMap.COUNT / 2
	for n: Chart.Note in chart.notes:
		if n.t > t:
			break
		lane = n.lane if not KeyMap.is_sharp(n.lane) else n.lane - KeyMap.SHARP_BASE
	return clampi(lane, 0, KeyMap.COUNT - 1)


## The chart's notes from t - window to t + window (notes are in time order).
static func _around(chart: Chart, t: float, window: float) -> Array[Chart.Note]:
	var out: Array[Chart.Note] = []
	var notes: Array[Chart.Note] = chart.notes
	# The first note at or after t - window, by halving.
	var lo: int = 0
	var hi: int = notes.size()
	while lo < hi:
		var mid: int = (lo + hi) / 2
		if notes[mid].t < t - window:
			lo = mid + 1
		else:
			hi = mid
	for i: int in range(maxi(lo - 1, 0), notes.size()):
		var n: Chart.Note = notes[i]
		if n.t > t + window:
			break
		out.append(n)
	return out
