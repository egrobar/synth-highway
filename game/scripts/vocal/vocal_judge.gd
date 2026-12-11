class_name VocalJudge
extends RefCounted
## Scores singing the Rock Band way: phrase by phrase, the octave never counts.
##
## hear() takes each pitch estimate at the song time it was sung, with the seconds it stands for.
## An estimate counts for the note whose span holds it, give or take EARLY / LATE (singers come in
## a touch early or late, and the mic's latency is only roughly known). On pitch means within the
## level's TOLERANCE semitones of the note, octave ignored; a spoken note only needs the voice heard.
## A note's share is the time on it over NEED of its length (nobody holds every consonant), up to 1.
##
## update(t) rates every phrase that ended GRACE seconds before t: its notes' shares weighted by
## length give the phrase's share, and the share its rating (RATINGS). Rated phrases are queued for
## the screen (take_rated). Points: `points_per_second` (SCORE_PER_NOTE_SECOND unless the caller sets
## it: a drive with singing on worth less, PlaySession.SING_POINTS) for each second of the phrase's
## notes, times its share, times the multiplier, which climbs one step for every MULTIPLIER_EVERY
## phrases in a row rated GOOD or better (to MULTIPLIER_MAX) and drops back to 1 on anything worse.
##
## FORGIVE (2026-12-11, Evan after the first sing: "lean 15% more forgiving for now. (or maybe that
## slides with difficulty)"): each level's pitch tolerance and the EARLY / LATE slack are widened by
## its factor and the time on pitch a note needs (NEED, NEED_TALK) shrunk by it: 15% on Normal,
## sliding from 20% on Easy to 5% on Expert.

const TOLERANCE := {"easy": 2.0, "normal": 1.3, "hard": 0.9, "expert": 0.6}
const FORGIVE := {"easy": 1.2, "normal": 1.15, "hard": 1.1, "expert": 1.05}
const EARLY := 0.1
const LATE := 0.15
const NEED := 0.6
const NEED_TALK := 0.35
const GRACE := 0.35
## Phrase ratings, best first, with the share each needs.
const RATINGS: Array = [["AWESOME", 0.85], ["STRONG", 0.7], ["GOOD", 0.5], ["OK", 0.3], ["MESSY", 0.0]]
const KEEPS_STREAK := ["AWESOME", "STRONG", "GOOD"]
const SCORE_PER_NOTE_SECOND := 400.0
const MULTIPLIER_EVERY := 2
const MULTIPLIER_MAX := 4

var chart: VocalChart
var level: String
var tolerance: float
## The level's FORGIVE factor, and what it makes of EARLY, LATE, NEED and NEED_TALK.
var forgive: float = 1.0
var early: float = EARLY
var late: float = LATE
var need: float = NEED
var need_talk: float = NEED_TALK
var points_per_second: float = SCORE_PER_NOTE_SECOND
var score: int = 0
var multiplier: int = 1
var streak: int = 0
var best_streak: int = 0
var counts: Dictionary = {}
var _next_phrase: int = 0
var _rated: Array[int] = []


func _init(vocal_chart: VocalChart, difficulty: String = "normal") -> void:
	chart = vocal_chart
	level = difficulty if TOLERANCE.has(difficulty) else "normal"
	forgive = float(FORGIVE[level])
	tolerance = float(TOLERANCE[level]) * forgive
	early = EARLY * forgive
	late = LATE * forgive
	need = NEED / forgive
	need_talk = NEED_TALK / forgive
	for rating: Array in RATINGS:
		counts[rating[0]] = 0


## One estimate: sung at song time `t`, standing for `seconds` of sound. `midi` < 0 when unvoiced;
## `heard` when the voice was loud enough to count as someone making a sound (spoken notes).
func hear(t: float, midi: float, heard: bool, seconds: float) -> void:
	var note: VocalChart.VNote = _note_for(t)
	if note == null:
		return
	var counts_now: bool = false
	if note.talk:
		counts_now = heard or midi > 0.0
	elif midi > 0.0:
		counts_now = absf(PitchTracker.octave_free_distance(midi, float(note.p))) <= tolerance
	if counts_now:
		note.on_time += seconds


## Rates the phrases that have finished by song time `t`.
func update(t: float) -> void:
	while _next_phrase < chart.phrases.size() and chart.phrases[_next_phrase].e + GRACE < t:
		_rate(_next_phrase)
		_next_phrase += 1


## Rates everything left (the song is over).
func finish() -> void:
	update(INF)


## Phrase indices rated since the last call.
func take_rated() -> Array[int]:
	var out: Array[int] = _rated
	_rated = []
	return out


## 0..1 over every note rated so far, weighted by length.
func share_so_far() -> float:
	var total: float = 0.0
	var got: float = 0.0
	for i: int in _next_phrase:
		for note: VocalChart.VNote in chart.phrases[i].notes:
			total += _weight(note)
			got += _weight(note) * note.share
	return got / total if total > 0.0 else 0.0


## The run's result for the results screen.
func result() -> Dictionary:
	var share: float = share_so_far()
	return {"score": score, "share": share, "grade": grade_for(share), "counts": counts.duplicate(),
		"best_streak": best_streak, "phrases": _next_phrase, "level": level}


static func grade_for(share: float) -> String:
	if share >= 0.9:
		return "S"
	if share >= 0.8:
		return "A"
	if share >= 0.65:
		return "B"
	if share >= 0.5:
		return "C"
	return "D"


static func rating_for(share: float) -> String:
	for rating: Array in RATINGS:
		if share >= float(rating[1]):
			return rating[0]
	return "MESSY"


func _note_for(t: float) -> VocalChart.VNote:
	# The note whose span holds t; else the nearest whose widened span (EARLY / LATE) does.
	var best: VocalChart.VNote = null
	var best_gap: float = INF
	for i: int in range(maxi(0, _next_phrase - 1), chart.phrases.size()):
		var phrase: VocalChart.Phrase = chart.phrases[i]
		if phrase.t - early > t:
			break
		if phrase.e + late < t:
			continue
		for note: VocalChart.VNote in phrase.notes:
			if t >= note.t and t <= note.end_time():
				return note
			var gap: float = note.t - t if t < note.t else t - note.end_time()
			var allowed: float = early if t < note.t else late
			if gap <= allowed and gap < best_gap:
				best = note
				best_gap = gap
	return best


## How much of `note` is sung so far, 0..1: its time on pitch over what it needs.
func note_share(note: VocalChart.VNote) -> float:
	return clampf(note.on_time / maxf((need_talk if note.talk else need) * note.d, 0.05), 0.0, 1.0)


func _weight(note: VocalChart.VNote) -> float:
	return maxf(note.d, 0.15)


func _rate(index: int) -> void:
	var phrase: VocalChart.Phrase = chart.phrases[index]
	var total: float = 0.0
	var got: float = 0.0
	var seconds: float = 0.0
	for note: VocalChart.VNote in phrase.notes:
		note.share = note_share(note)
		total += _weight(note)
		got += _weight(note) * note.share
		seconds += note.d
	phrase.share = got / total if total > 0.0 else 0.0
	phrase.rating = rating_for(phrase.share)
	counts[phrase.rating] = int(counts[phrase.rating]) + 1
	score += roundi(points_per_second * seconds * phrase.share * multiplier)
	if phrase.rating in KEEPS_STREAK:
		streak += 1
		best_streak = maxi(best_streak, streak)
		multiplier = mini(MULTIPLIER_MAX, 1 + streak / MULTIPLIER_EVERY)
	else:
		streak = 0
		multiplier = 1
	_rated.append(index)
