class_name VocalChart
extends RefCounted
## A song's vocal part for Sing mode: phrases (lyric lines) of notes, Rock Band style.
##
## Files are made by tools/vocal/make_vocal_chart.py: res://data/vocals/<song id>.json, with the
## two stems Sing plays beside it (the band without the voice, and the voice alone as a guide).
## A note has a start, a length and a whole-semitone pitch; "w" is the word it starts ("-" for a
## syllable held on from the word before, "" when the chart has no lyrics); "talk" marks a spoken
## word, scored on being heard rather than on pitch.

const DIR := "res://data/vocals/"


class VNote:
	extends RefCounted
	var t: float
	var d: float
	var p: int
	var word: String
	var talk: bool
	var phrase: int
	## Seconds of this note the singer has been on it (on pitch; heard, for a spoken note).
	var on_time: float = 0.0
	## 0..1 once scored.
	var share: float = 0.0

	func _init(start: float, length: float, pitch: int, text: String, spoken: bool, phrase_index: int) -> void:
		t = start
		d = length
		p = pitch
		word = text
		talk = spoken
		phrase = phrase_index

	func end_time() -> float:
		return t + d


class Phrase:
	extends RefCounted
	var t: float
	var e: float
	var text: String
	var notes: Array[VNote] = []
	## "" until judged, then the rating (VocalJudge.RATINGS).
	var rating: String = ""
	var share: float = 0.0


var id: String
var title: String
var duration: float
var backing_path: String
var vocal_path: String
var has_lyrics: bool
## The song's beat grid (its drive chart's), for the world's pulse.
var bpm: float = 0.0
var beat_offset: float = 0.0
var phrases: Array[Phrase] = []
var notes: Array[VNote] = []
## The lane's pitch range: the sung notes' 3rd to 97th percentile, so a stray outlier doesn't
## squash the rest (an outlier draws at the lane's edge).
var low: int = 57
var high: int = 72


static func path_for(song_id: String) -> String:
	return DIR + song_id + ".json"


## True when the song has a vocal chart. Singing over a drive needs nothing else, as the drive plays its
## own stems; the chart's own two (backing_path, vocal_path) are for Sing mode alone and the guide bot,
## and stay out of releases (tools/web/make_web_project.py), where they would not fit.
static func available(song_id: String) -> bool:
	return FileAccess.file_exists(path_for(song_id))


## True when Sing mode's own two stems are here to play too.
func has_stems() -> bool:
	return ResourceLoader.exists(backing_path) and ResourceLoader.exists(vocal_path)


static func load_file(path: String) -> VocalChart:
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not data is Dictionary:
		return null
	return from_dict(data)


static func from_dict(data: Dictionary) -> VocalChart:
	var chart := VocalChart.new()
	chart.id = str(data.get("id", ""))
	chart.title = str(data.get("title", chart.id))
	chart.duration = float(data.get("duration", 0.0))
	chart.backing_path = str(data.get("backing", ""))
	chart.vocal_path = str(data.get("vocal", ""))
	chart.has_lyrics = bool(data.get("lyrics", false))
	chart.bpm = float(data.get("bpm", 0.0))
	chart.beat_offset = float(data.get("beat_offset", 0.0))
	for raw: Dictionary in data.get("phrases", []):
		var phrase := Phrase.new()
		phrase.text = str(raw.get("text", ""))
		var index: int = chart.phrases.size()
		for n: Dictionary in raw.get("notes", []):
			var note := VNote.new(float(n["t"]), float(n["d"]), int(n.get("p", 0)), str(n.get("w", "")),
					int(n.get("talk", 0)) == 1, index)
			phrase.notes.append(note)
			chart.notes.append(note)
		if phrase.notes.is_empty():
			continue
		phrase.t = phrase.notes[0].t
		phrase.e = 0.0
		for note: VNote in phrase.notes:
			phrase.e = maxf(phrase.e, note.end_time())
		chart.phrases.append(phrase)
	chart.notes.sort_custom(func(a: VNote, b: VNote) -> bool: return a.t < b.t)
	var pitches: Array[int] = []
	for note: VNote in chart.notes:
		if not note.talk:
			pitches.append(note.p)
	if not pitches.is_empty():
		pitches.sort()
		chart.low = pitches[int(0.03 * (pitches.size() - 1))]
		chart.high = pitches[int(0.97 * (pitches.size() - 1))]
		if chart.high - chart.low < 12:
			var middle: int = (chart.low + chart.high) / 2
			chart.low = middle - 6
			chart.high = middle + 6
	return chart


## The phrase being sung at `t`, else the next one (-1 after the last).
func phrase_at(t: float) -> int:
	for i: int in phrases.size():
		if t < phrases[i].e:
			return i
	return -1


## The note sounding at `t`, or null.
func note_at(t: float) -> VNote:
	for note: VNote in notes:
		if note.t > t:
			return null
		if t <= note.end_time():
			return note
	return null


## The pitched note sounding at `t`, else the next one within `ahead` seconds, else the last before.
## The singer's arrow is drawn in its octave (Rock Band's: the octave never counts).
func guide_pitch(t: float, ahead: float = 1.5) -> int:
	var last: int = -1
	for note: VNote in notes:
		if note.talk:
			continue
		if note.t > t:
			return note.p if note.t - t <= ahead or last < 0 else last
		last = note.p
		if t <= note.end_time():
			return note.p
	return last
