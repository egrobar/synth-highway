extends SceneTree
## Headless tests for VocalChart and VocalJudge: Rock Band-style phrase scoring.
## Run: godot --headless --path game -s res://tests/test_vocal_judge.gd

const STEP := 128.0 / 11025.0

var _failures: int = 0
var _checks: int = 0


func _init() -> void:
	test_chart_shape()
	test_perfect_singing()
	test_octave_does_not_count()
	test_off_by_two_semitones()
	test_silence()
	test_spoken_note_needs_only_a_voice()
	test_a_little_late_still_counts()
	test_phrase_waits_for_its_end()
	test_multiplier_climbs_and_drops()
	test_forgiveness_slides_with_level()
	test_points_per_second()
	test_real_chart()
	print("%d checks, %d failures" % [_checks, _failures])
	if _failures == 0:
		print("ALL PASS")
	quit(1 if _failures > 0 else 0)


func check(condition: bool, label: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("FAIL: ", label)


## Three phrases: a rising line, a spoken word then a note, one long note.
func chart() -> VocalChart:
	return VocalChart.from_dict({"id": "test", "duration": 10.0, "lyrics": true, "phrases": [
		{"text": "do re mi", "notes": [{"t": 0.0, "d": 0.5, "p": 60, "w": "do"}, {"t": 0.5, "d": 0.5, "p": 62, "w": "re"},
			{"t": 1.0, "d": 0.6, "p": 64, "w": "mi"}]},
		{"text": "hey sol", "notes": [{"t": 3.0, "d": 0.4, "p": 0, "w": "hey", "talk": 1},
			{"t": 3.4, "d": 0.6, "p": 67, "w": "sol"}]},
		{"text": "fa", "notes": [{"t": 6.0, "d": 1.0, "p": 65, "w": "fa"}]},
	]})


## Feeds the judge a voice: `pitch_of(t)` returns the sung MIDI pitch at t, or -1 for silence.
func sing(judge: VocalJudge, pitch_of: Callable, until: float = 10.0, heard_when_silent: bool = false) -> void:
	var t: float = -0.5
	while t < until:
		var midi: float = pitch_of.call(t)
		judge.hear(t, midi, midi > 0.0 or heard_when_silent, STEP)
		judge.update(t)
		t += STEP
	judge.finish()


func perfect(c: VocalChart, shift: float = 0.0, late: float = 0.0) -> Callable:
	return func(t: float) -> float:
		var note: VocalChart.VNote = c.note_at(t - late)
		if note == null or note.talk:
			return -1.0
		return float(note.p) + shift


func test_chart_shape() -> void:
	var c: VocalChart = chart()
	check(c.phrases.size() == 3, "three phrases")
	check(c.notes.size() == 6, "six notes")
	check(is_equal_approx(c.phrases[0].e, 1.6), "a phrase ends with its last note")
	check(c.high - c.low >= 12, "a narrow range is widened to an octave (%d-%d)" % [c.low, c.high])
	check(c.guide_pitch(0.7) == 62, "the guide pitch is the note sounding")
	check(c.guide_pitch(1.7) == 64, "between phrases far from the next, the guide stays on the last note")
	check(c.guide_pitch(2.5) == 67, "near the next phrase, the guide moves to its first sung note")
	check(c.guide_pitch(3.2) == 67, "a spoken note is skipped for the guide: the next sung note")
	check(c.note_at(3.1).talk, "note_at finds the spoken note")
	check(not VocalChart.available("no_such_song"), "a song without a vocal chart is not available")


func test_perfect_singing() -> void:
	var c: VocalChart = chart()
	var judge := VocalJudge.new(c, "expert")
	# The spoken word: a voice heard, no pitch.
	sing(judge, func(t: float) -> float:
		var note: VocalChart.VNote = c.note_at(t)
		if note == null:
			return -1.0
		return 70.0 if note.talk else float(note.p))
	for phrase: VocalChart.Phrase in c.phrases:
		check(phrase.rating == "AWESOME", "perfect singing rates AWESOME (%s, %.2f)" % [phrase.rating, phrase.share])
	check(judge.result()["grade"] == "S", "perfect singing grades S")
	check(judge.score > 0, "perfect singing scores")


func test_octave_does_not_count() -> void:
	var c: VocalChart = chart()
	var judge := VocalJudge.new(c, "hard")
	sing(judge, perfect(c, -12.0), 10.0, true)
	check(c.phrases[0].rating == "AWESOME", "an octave down is still AWESOME (%s)" % c.phrases[0].rating)
	check(c.phrases[2].rating == "AWESOME", "an octave down on a long note too")


func test_off_by_two_semitones() -> void:
	var c: VocalChart = chart()
	var judge := VocalJudge.new(c, "normal")
	sing(judge, perfect(c, 2.0))
	check(c.phrases[0].rating == "MESSY", "two semitones off is MESSY on Normal (%s)" % c.phrases[0].rating)
	var c2: VocalChart = chart()
	var easy := VocalJudge.new(c2, "easy")
	sing(easy, perfect(c2, 2.0))
	check(c2.phrases[0].rating == "AWESOME", "two semitones off counts on Easy (%s)" % c2.phrases[0].rating)


func test_silence() -> void:
	var c: VocalChart = chart()
	var judge := VocalJudge.new(c, "easy")
	sing(judge, func(_t: float) -> float: return -1.0)
	check(judge.score == 0, "silence scores nothing")
	check(int(judge.counts["MESSY"]) == 3, "silence rates every phrase MESSY")
	check(judge.result()["grade"] == "D", "silence grades D")


func test_spoken_note_needs_only_a_voice() -> void:
	var c: VocalChart = chart()
	var judge := VocalJudge.new(c, "normal")
	# Only the spoken word, heard but unpitched (a whisper, a shout).
	sing(judge, func(_t: float) -> float: return -1.0, 10.0, true)
	check(is_equal_approx(c.phrases[1].notes[0].share, 1.0), "a spoken word heard is fully sung")
	check(c.phrases[1].notes[1].share == 0.0, "but the pitched note after it isn't")


func test_a_little_late_still_counts() -> void:
	var c: VocalChart = chart()
	var judge := VocalJudge.new(c, "normal")
	sing(judge, perfect(c, 0.0, 0.1), 10.0, true)
	check(c.phrases[0].share > 0.85, "singing 0.1 s late still scores (%.2f)" % c.phrases[0].share)


func test_phrase_waits_for_its_end() -> void:
	var c: VocalChart = chart()
	var judge := VocalJudge.new(c, "normal")
	judge.update(1.6)
	check(c.phrases[0].rating == "", "a phrase is not rated the moment it ends")
	judge.update(1.6 + VocalJudge.GRACE + 0.01)
	check(c.phrases[0].rating != "", "it is rated GRACE later")
	check(judge.take_rated() == [0], "and queued for the screen once")
	check(judge.take_rated().is_empty(), "only once")


func test_multiplier_climbs_and_drops() -> void:
	var phrases: Array = []
	for i: int in 8:
		phrases.append({"text": "", "notes": [{"t": i * 2.0, "d": 1.0, "p": 60, "w": ""}]})
	var c: VocalChart = VocalChart.from_dict({"id": "m", "duration": 20.0, "phrases": phrases})
	var judge := VocalJudge.new(c, "normal")
	var multipliers: Array[int] = []
	var t: float = 0.0
	while t < 17.0:
		# Sing the first six phrases, then go quiet.
		judge.hear(t, 60.0 if t < 12.0 else -1.0, t < 12.0, STEP)
		judge.update(t)
		for _i: int in judge.take_rated():
			multipliers.append(judge.multiplier)
		t += STEP
	check(multipliers.slice(0, 6) == [1, 2, 2, 3, 3, 4], "the multiplier climbs every two good phrases (%s)" % str(multipliers))
	check(multipliers.size() >= 7 and multipliers[6] == 1, "and drops to 1 on a MESSY phrase")


func test_forgiveness_slides_with_level() -> void:
	var c: VocalChart = chart()
	var factors: Array[float] = []
	for level: String in ["easy", "normal", "hard", "expert"]:
		var judge := VocalJudge.new(c, level)
		factors.append(judge.forgive)
		check(is_equal_approx(judge.tolerance, float(VocalJudge.TOLERANCE[level]) * judge.forgive),
				"%s's tolerance is widened by its factor (%.3f)" % [level, judge.tolerance])
		check(judge.need < VocalJudge.NEED and judge.early > VocalJudge.EARLY, "%s needs less time on pitch, allows more slack" % level)
	check(is_equal_approx(factors[1], 1.15), "Normal is 15% more forgiving")
	check(factors[0] > factors[1] and factors[1] > factors[2] and factors[2] > factors[3], "and it slides with the level (%s)" % str(factors))
	# 1.4 semitones off: outside Normal's old 1.3, inside its forgiving 1.495.
	var judge := VocalJudge.new(c, "normal")
	sing(judge, perfect(c, 1.4))
	check(c.phrases[0].rating == "AWESOME", "1.4 semitones off now counts on Normal (%s)" % c.phrases[0].rating)
	# Singing just over half of each note, on pitch: enough on Normal (NEED 0.6 / 1.15 = 0.52).
	var c2: VocalChart = chart()
	var half := VocalJudge.new(c2, "normal")
	sing(half, func(t: float) -> float:
		var note: VocalChart.VNote = c2.note_at(t)
		if note == null or note.talk or t > note.t + note.d * 0.56:
			return -1.0
		return float(note.p))
	check(c2.phrases[2].notes[0].share > 0.99, "56%% of a long note on pitch fills it on Normal (%.2f)" % c2.phrases[2].notes[0].share)


func test_points_per_second() -> void:
	var c: VocalChart = chart()
	var full := VocalJudge.new(c, "normal")
	sing(full, perfect(c), 10.0, true)
	var c2: VocalChart = chart()
	var drive := VocalJudge.new(c2, "normal")
	drive.points_per_second = VocalJudge.SCORE_PER_NOTE_SECOND / 5.0
	sing(drive, perfect(c2), 10.0, true)
	check(full.score > 0 and absi(drive.score * 5 - full.score) <= 5, "points_per_second scales the score (%d vs %d)" % [drive.score, full.score])


func test_real_chart() -> void:
	var path: String = VocalChart.path_for("system_exe_i_miss_you")
	if not FileAccess.file_exists(path):
		print("(no vocal chart for SYSTEM.EXE here: make it with tools/vocal/make_vocal_chart.py)")
		return
	var c: VocalChart = VocalChart.load_file(path)
	check(c != null and c.phrases.size() > 50, "SYSTEM.EXE's vocal chart loads (%d phrases)" % (c.phrases.size() if c else 0))
	var ordered: bool = true
	for i: int in range(1, c.notes.size()):
		if c.notes[i].t < c.notes[i - 1].t:
			ordered = false
	check(ordered, "its notes are in time order")
	check(c.low >= 45 and c.high <= 84 and c.high > c.low, "its lane range is a voice's (%d-%d)" % [c.low, c.high])
