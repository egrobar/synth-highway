class_name VocalPart
extends Node
## A song's vocal part being sung: the microphone, its pitch tracker and the judge, fed the song
## time every frame (update). Shared by Sing mode (SingScreen) and a drive with singing ticked on
## (PlaySession); VocalLane draws it.
##
## bot "guide": the caller plays the guide vocal into the microphone's bus (MicInput.BUS), so the
## original singer sings it (a check that the timing and judging hold: it should rate high); "silent"
## listens to an empty bus (it should rate nothing). For a bot, the bus is unmuted while this lives.
##
## Times: the tracker stamps an estimate with how much input had arrived (PitchTracker.fed_seconds),
## so the song time it was sung at is the clock's now, less the input still waiting behind it, less
## the input latency (INPUT_LATENCY; for the bot, whose audio never leaves the mixer, the output
## latency the other way). Those are real seconds: a practice drive's song time runs at `speed` of
## them.

signal rated(index: int)

const INPUT_LATENCY := 0.04
const TRACE_SECONDS := 2.5
## Seconds of notes to sing gone by without a voice before the lane says so (trouble): sooner when the
## microphone sends nothing at all, later when it only hears a quiet room.
const DEAD_AFTER := 1.5
const UNHEARD_AFTER := 4.0

var chart: VocalChart
var judge: VocalJudge
var mic: MicInput
var bot: String = ""
var latency: float = INPUT_LATENCY
## Song seconds per real second (a practice drive at 85% plays slower).
var speed: float = 1.0
## [song time, midi as sung, on pitch] for the last TRACE_SECONDS of voiced estimates.
var trace: Array = []
var level_db: float = -120.0
## The latest voiced pitch, and the song time it was sung at; -1 when the voice has stopped.
var voice: float = -1.0
var voice_at: float = -INF
## The song time until which the note under the now line counts as being hit (VocalLane lights it).
var hitting_until: float = -INF
var hitting_note: VocalChart.VNote
## Seconds of notes to sing gone by since a voice was last heard.
var unheard: float = 0.0
## What the microphone sent over the run, for the log (mic_report).
var _windows: int = 0
var _dead_windows: int = 0
var _heard_windows: int = 0
var _voiced_windows: int = 0
var _loudest_db: float = -120.0
var _last_update: float = INF


func setup(vocal_chart: VocalChart, difficulty: String, bot_name: String = "") -> VocalPart:
	bot = bot_name
	reset(vocal_chart, difficulty)
	return self


## A fresh run of `vocal_chart` (loaded anew: the notes keep what was sung on them).
func reset(vocal_chart: VocalChart, difficulty: String) -> void:
	chart = vocal_chart
	judge = VocalJudge.new(chart, difficulty)
	trace.clear()
	voice = -1.0
	voice_at = -INF
	hitting_until = -INF
	hitting_note = null
	unheard = 0.0
	_windows = 0
	_dead_windows = 0
	_heard_windows = 0
	_voiced_windows = 0
	_loudest_db = -120.0
	_last_update = INF
	if mic and mic.tracker:
		mic.tracker.take_estimates()


func _ready() -> void:
	mic = MicInput.new()
	# Drains the mic before anyone reads it, so an estimate's time and the clock's agree.
	mic.process_priority = -1
	add_child(mic)
	if bot != "":
		# The bot's voice is captured as it is mixed, before the output latency the clock allows for.
		latency = -AudioServer.get_output_latency()
		AudioServer.set_bus_mute(MicInput._ensure_bus(), false)
		mic.listen_to_bus("the guide vocal" if bot == "guide" else "nothing")
	else:
		mic.start()


func _exit_tree() -> void:
	if bot != "":
		AudioServer.set_bus_mute(AudioServer.get_bus_index(MicInput.BUS), true)
	if mic:
		mic.stop()


## Hears what the microphone took in since the last call and rates the phrases that ended, at song time `t`.
func update(t: float) -> void:
	if t > _last_update and chart.note_at(t) != null:
		unheard += minf(t - _last_update, 0.25)
	_last_update = t
	_hear(t)
	judge.update(t)
	for index: int in judge.take_rated():
		rated.emit(index)


## The song is over: rates what is left.
func finish() -> void:
	judge.finish()
	for index: int in judge.take_rated():
		rated.emit(index)


## Forgets anything heard (a paused drive resuming: the pause's sound is not the song's).
func drop_heard() -> void:
	if mic and mic.tracker:
		mic.tracker.take_estimates()


func status() -> String:
	return mic.status if mic else ""


func listening() -> bool:
	return mic != null and mic.status.begins_with("Listening")


## What is wrong when no voice arrives, in a few words for the lane; "" when all is well.
func trouble() -> String:
	if mic == null:
		return ""
	if mic.silent() and (not mic.ever_heard() or unheard >= DEAD_AFTER):
		return "MIC IS SILENT"
	return "CAN'T HEAR YOU" if unheard >= UNHEARD_AFTER else ""


## True while a voice is arriving, or was within the last second of notes.
func heard() -> bool:
	return unheard < 1.0 and _heard_windows > 0


## One line for the log at the end of a run: what the microphone sent.
func mic_report() -> String:
	var n: float = maxf(1.0, float(_windows))
	return "SING mic device=%s seconds=%.0f silent=%.0f%% heard=%.0f%% pitched=%.0f%% loudest=%.0f dB" % [AudioServer.input_device,
			_windows * PitchTracker.HOP / maxf(1.0, mic.tracker.analysis_rate if mic and mic.tracker else 1.0),
			100.0 * _dead_windows / n, 100.0 * _heard_windows / n, 100.0 * _voiced_windows / n, _loudest_db]


func _hear(t: float) -> void:
	var tracker: PitchTracker = mic.tracker if mic else null
	if tracker == null:
		return
	var fed: float = tracker.fed_seconds()
	var hop: float = float(PitchTracker.HOP) / maxf(1.0, tracker.analysis_rate) * speed
	var gate: float = tracker.gate_db()
	for e: PitchTracker.Estimate in tracker.take_estimates():
		var at: float = t - ((fed - e.t) + latency) * speed
		level_db = e.level_db
		var midi: float = e.midi if e.voiced else -1.0
		judge.hear(at, midi, e.level_db > gate + 6.0, hop)
		_windows += 1
		_dead_windows += int(e.level_db <= -119.0)
		_voiced_windows += int(e.voiced)
		_loudest_db = maxf(_loudest_db, e.level_db)
		if e.voiced or e.level_db > gate + 6.0:
			_heard_windows += 1
			unheard = 0.0
		if e.voiced:
			var target: int = chart.guide_pitch(at)
			var on: bool = target > 0 and absf(PitchTracker.octave_free_distance(midi, float(target))) <= judge.tolerance
			trace.append([at, midi, on])
			voice = midi
			voice_at = at
			var note: VocalChart.VNote = chart.note_at(at)
			if note != null and not note.talk and absf(PitchTracker.octave_free_distance(midi, float(note.p))) <= judge.tolerance:
				hitting_until = at + 0.08
				hitting_note = note
		elif e.level_db > gate + 6.0:
			var spoken: VocalChart.VNote = chart.note_at(at)
			if spoken != null and spoken.talk:
				hitting_until = at + 0.08
				hitting_note = spoken
	while not trace.is_empty() and float(trace[0][0]) < t - TRACE_SECONDS:
		trace.pop_front()
	if t - voice_at > 0.12:
		voice = -1.0


## The sung pitch moved to the octave nearest the note at `at` (the octave never counts).
func fold(midi: float, at: float) -> float:
	var target: int = chart.guide_pitch(at)
	if target <= 0:
		return midi
	return float(target) + PitchTracker.octave_free_distance(midi, float(target))


## True while the voice is on the note under song time `t` (VocalLane's sparks and lit tube).
func hitting(t: float) -> bool:
	return t <= hitting_until + 0.05 and hitting_note != null and t >= hitting_note.t - 0.1 and t <= hitting_note.end_time() + 0.1
