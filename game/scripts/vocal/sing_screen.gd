class_name SingScreen
extends Control
## Sing mode: a song's vocal part on a Rock Band-style lane, sung into the microphone.
##
## Opened from the route with V on a song that has a vocal chart (VocalChart.available), or with
## main.gd --screen=sing --song=ID. The band plays without the voice (the chart's backing stem);
## the original voice is the guide (G: quiet, loud, off). Notes scroll in from the right to the
## line on the left; the arrow on that line is the singer, drawn in the octave nearest the note
## (the octave never counts). Each lyric line is a phrase, rated as it ends (VocalJudge), with the
## world reacting as a drive's does.
##
## --sing-bot=guide routes the guide vocal into the microphone's bus instead of the speakers, so
## the original singer sings it (a check that the timing and judging hold: it should rate high);
## --sing-bot=silent listens to an empty bus (it should rate nothing). --quit-after-sing quits once
## the results are up, and --sing-from=SECONDS starts partway in. A bot run prints its progress every
## ten seconds and one line at the end: "SING result ...".
##
## Times: the tracker stamps an estimate with how much input had arrived (PitchTracker.fed_seconds),
## so the song time it was sung at is the clock's now, less the input still waiting behind it, less
## the input latency (INPUT_LATENCY; for the bot, whose audio never leaves the mixer, the output
## latency the other way).

signal closed

const LEAD_IN := 3.0
const INPUT_LATENCY := 0.04
const SECONDS_AHEAD := 4.0
const NOW_X := 0.2
const TRACE_SECONDS := 2.5
const GREEN := Color(0.45, 1.0, 0.55)
const GUIDE_LEVELS: Array = [["QUIET", -12.0], ["LOUD", -3.0], ["OFF", -80.0]]
const RATING_COLORS := {"AWESOME": Color(0.45, 1.0, 0.55), "STRONG": Color(0.55, 0.9, 1.0),
	"GOOD": Color(0.92, 0.94, 1.0), "OK": Color(0.7, 0.72, 0.8), "MESSY": Color(1.0, 0.55, 0.35)}

## Kept between songs this session.
static var guide_level: int = 0

var song: Dictionary = {}
var difficulty: String = "normal"
var world: ThemeWorld
var bot: String = ""
var quit_when_done: bool = false
## Starts the song this far in (--sing-from, for checks; the lines before it rate MESSY).
var start_at: float = 0.0

var _chart: VocalChart
var _judge: VocalJudge
var _clock: SongClock
var _backing: AudioStreamPlayer
var _vocal: AudioStreamPlayer
var _mic: MicInput
var _latency: float = INPUT_LATENCY
## [song time, midi as sung, on pitch] for the last TRACE_SECONDS of voiced estimates.
var _trace: Array = []
var _level_db: float = -120.0
var _voice: float = -1.0
var _voice_at: float = -INF
var _popups: Array[Dictionary] = []
var _last_beat: int = -1
var _faltering: bool = false
var _result: Dictionary = {}
var _error: String = ""
var _logged_at: float = -1.0
## The song time the run ended at (the lane stays there behind the results).
var _final_t: float = 0.0


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_mic = MicInput.new()
	# Drains the mic before this screen reads it, so an estimate's time and the clock's agree.
	_mic.process_priority = -1
	add_child(_mic)
	if bot != "":
		# The bot's voice is captured as it is mixed, before the output latency the clock allows for.
		_latency = -AudioServer.get_output_latency()
		AudioServer.set_bus_mute(MicInput._ensure_bus(), false)
		_mic.listen_to_bus("the guide vocal" if bot == "guide" else "nothing")
	else:
		_mic.start()
	_begin()


func _exit_tree() -> void:
	_stop_audio()
	if bot != "":
		AudioServer.set_bus_mute(AudioServer.get_bus_index(MicInput.BUS), true)
	if _mic:
		_mic.stop()


func _begin() -> void:
	_stop_audio()
	_result = {}
	_final_t = 0.0
	_trace.clear()
	_popups.clear()
	_last_beat = -1
	_faltering = false
	_chart = VocalChart.load_file(VocalChart.path_for(str(song.get("id", ""))))
	if _chart == null:
		_error = "No vocal chart for this song."
		return
	_judge = VocalJudge.new(_chart, difficulty)
	_backing = _player(_chart.backing_path, 0.0, Settings.BUS_STEMS)
	_vocal = _player(_chart.vocal_path, float(GUIDE_LEVELS[guide_level][1]), Settings.BUS_STEMS)
	if bot == "guide":
		# The guide becomes the singer: into the mic's bus, heard and captured as a voice would be.
		_vocal.bus = MicInput.BUS
		_vocal.volume_db = 0.0
	elif bot == "silent":
		_vocal.volume_db = -80.0
	if _backing.stream == null or _vocal.stream == null:
		_error = "This song's sing stems are missing (tools/vocal/make_vocal_chart.py)."
		return
	_clock = SongClock.new(_backing, _vocal)
	_clock.offset = 0.0
	if start_at > 0.0:
		_clock.start_from(start_at)
	else:
		_clock.start(LEAD_IN)
	if world:
		world.settle()
		world.set_target_speed(1.0)
		world.set_heat(0.0)
	if _mic.tracker:
		_mic.tracker.take_estimates()


func _player(path: String, volume_db: float, bus: String) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	if ResourceLoader.exists(path):
		player.stream = load(path)
	player.volume_db = volume_db
	player.bus = bus
	# Through Godot's mixer, also in a browser, so the bot's guide reaches the mic's capture and the
	# two stems stay together.
	player.playback_type = AudioServer.PLAYBACK_TYPE_STREAM
	add_child(player)
	return player


func _stop_audio() -> void:
	if _clock:
		_clock.stop()
		_clock = null
	for player: AudioStreamPlayer in [_backing, _vocal]:
		if player:
			player.stop()
			player.queue_free()
	_backing = null
	_vocal = null


func _now() -> float:
	return _clock.now() if _clock else _final_t


func _process(_delta: float) -> void:
	queue_redraw()
	if _clock == null or not _result.is_empty():
		return
	_clock.update()
	var t: float = _clock.now()
	_hear(t)
	_judge.update(t)
	for index: int in _judge.take_rated():
		_on_rated(index)
	_beats(t)
	if bot != "" and floori(t / 10.0) != floori(_logged_at / 10.0):
		_logged_at = t
		print("SING t=%.1f rated=%d score=%d share=%.3f mic=%s" % [t, _judge.result()["phrases"], _judge.score,
				_judge.share_so_far(), _mic.status])
	if t > _chart.duration + 0.3 or (t > 1.0 and not _backing.playing and t > _chart.duration - 1.0):
		_finish()


func _hear(t: float) -> void:
	var tracker: PitchTracker = _mic.tracker
	if tracker == null:
		return
	var fed: float = tracker.fed_seconds()
	var hop: float = float(PitchTracker.HOP) / maxf(1.0, tracker.analysis_rate)
	var gate: float = tracker.gate_db()
	for e: PitchTracker.Estimate in tracker.take_estimates():
		var at: float = t - (fed - e.t) - _latency
		_level_db = e.level_db
		var midi: float = e.midi if e.voiced else -1.0
		_judge.hear(at, midi, e.level_db > gate + 6.0, hop)
		if e.voiced:
			var target: int = _chart.guide_pitch(at)
			var on: bool = target > 0 and absf(PitchTracker.octave_free_distance(midi, float(target))) <= _judge.tolerance
			_trace.append([at, midi, on])
			_voice = midi
			_voice_at = at
	while not _trace.is_empty() and float(_trace[0][0]) < t - TRACE_SECONDS:
		_trace.pop_front()
	if t - _voice_at > 0.12:
		_voice = -1.0


func _beats(t: float) -> void:
	if world == null or _chart.bpm <= 0.0 or t < 0.0:
		return
	var beat: int = floori((t - _chart.beat_offset) * _chart.bpm / 60.0)
	if beat != _last_beat:
		_last_beat = beat
		world.beat(0.9 if posmod(beat, 4) == 0 else 0.45)


func _on_rated(index: int) -> void:
	var phrase: VocalChart.Phrase = _chart.phrases[index]
	_popups.append({"text": phrase.rating, "born": Time.get_ticks_msec(), "x": phrase.e})
	if world == null:
		return
	world.set_heat(float(_judge.multiplier - 1) / float(VocalJudge.MULTIPLIER_MAX - 1))
	match phrase.rating:
		"AWESOME":
			world.burst(1.0, "power")
		"STRONG":
			world.burst(0.6, "hold")
		"MESSY":
			world.falter(0.4)
			_faltering = true
	if phrase.rating in VocalJudge.KEEPS_STREAK and _faltering:
		world.recover()
		_faltering = false
	if phrase.rating in VocalJudge.KEEPS_STREAK and _judge.streak > 0 and _judge.streak % VocalJudge.MULTIPLIER_EVERY == 0 \
			and _judge.multiplier <= VocalJudge.MULTIPLIER_MAX:
		world.streak(clampf(0.25 * _judge.multiplier, 0.4, 1.0))


func _finish() -> void:
	_final_t = _now()
	_judge.finish()
	for index: int in _judge.take_rated():
		_on_rated(index)
	_result = _judge.result()
	var counts: Dictionary = _result["counts"]
	print("SING result song=%s level=%s score=%d share=%.3f grade=%s awesome=%d strong=%d good=%d ok=%d messy=%d best_streak=%d" % [
			_chart.id, difficulty, _result["score"], _result["share"], _result["grade"], counts["AWESOME"], counts["STRONG"],
			counts["GOOD"], counts["OK"], counts["MESSY"], _result["best_streak"]])
	if world:
		world.set_target_speed(0.6)
		world.set_heat(0.0)
	_stop_audio()
	if quit_when_done:
		get_tree().create_timer(1.5).timeout.connect(func() -> void: get_tree().quit())


func _unhandled_input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	get_viewport().set_input_as_handled()
	var code: Key = (event as InputEventKey).physical_keycode
	match code:
		KEY_ESCAPE, KEY_BACKSPACE:
			_stop_audio()
			closed.emit()
		KEY_G:
			guide_level = (guide_level + 1) % GUIDE_LEVELS.size()
			if _vocal and bot == "":
				_vocal.volume_db = float(GUIDE_LEVELS[guide_level][1])
		KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
			if not _result.is_empty():
				_begin()
			elif _chart and _clock and _chart.phrases.size() > 0 and _now() > _chart.phrases[-1].e + 1.0:
				_finish()
		KEY_TAB:
			if not _result.is_empty():
				var levels: Array = VocalJudge.TOLERANCE.keys()
				difficulty = levels[(levels.find(difficulty) + 1) % levels.size()]


# --- Drawing ---------------------------------------------------------------------------------

func _lane_rect(size: Vector2) -> Rect2:
	return Rect2(0.0, 120.0, size.x, minf(330.0, size.y * 0.4))


func _x_of(at: float, now: float, lane: Rect2) -> float:
	var now_x: float = lane.position.x + lane.size.x * NOW_X
	return now_x + (at - now) * (lane.size.x - now_x) / SECONDS_AHEAD


func _y_of(midi: float, lane: Rect2) -> float:
	var low: float = float(_chart.low) - 2.0
	var high: float = float(_chart.high) + 2.0
	var pad: float = 18.0
	return lane.end.y - pad - (midi - low) / (high - low) * (lane.size.y - 2.0 * pad)


func _draw() -> void:
	var size: Vector2 = get_viewport_rect().size
	var display: Font = Ui.display_font()
	var body: Font = Ui.font()
	if _error != "" or _chart == null:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.02, 0.025, 0.04, 0.8))
		draw_string(display, Vector2(0, size.y * 0.45), _error, HORIZONTAL_ALIGNMENT_CENTER, size.x, 36, Ui.WARM)
		draw_string(body, Vector2(0, size.y - 30), "%s  BACK" % Ui.back_key(), HORIZONTAL_ALIGNMENT_CENTER, size.x, 20, Ui.MUTED)
		return
	var now: float = _now()
	var lane: Rect2 = _lane_rect(size)
	_draw_header(size, display, body)
	_draw_lane(lane, now, body, display)
	_draw_lyrics(size, lane, now, display, body)
	if _result.is_empty():
		_draw_footer(size, body)
	else:
		_draw_results(size, display, body)


func _draw_header(size: Vector2, display: Font, body: Font) -> void:
	draw_rect(Rect2(0, 0, size.x, 110), Color(0.02, 0.025, 0.04, 0.55))
	draw_string(display, Vector2(40, 62), str(song.get("title", _chart.title)).to_upper(), HORIZONTAL_ALIGNMENT_LEFT,
			size.x * 0.55, 40, Ui.TEXT)
	draw_string(body, Vector2(40, 94), "SING  ·  %s" % difficulty.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 20, Ui.ACCENT)
	var score: String = str(_judge.score)
	draw_string(display, Vector2(size.x - 440, 66), score, HORIZONTAL_ALIGNMENT_RIGHT, 400, 52, Ui.TEXT)
	var multiplier_color: Color = GREEN if _judge.multiplier > 1 else Ui.MUTED
	draw_string(body, Vector2(size.x - 440, 96), "x%d   streak %d" % [_judge.multiplier, _judge.streak],
			HORIZONTAL_ALIGNMENT_RIGHT, 400, 22, multiplier_color)
	# The song's progress, a thin line under the header.
	var progress: float = clampf(_now() / maxf(1.0, _chart.duration), 0.0, 1.0)
	draw_rect(Rect2(0, 108, size.x, 3), Color(1, 1, 1, 0.08))
	draw_rect(Rect2(0, 108, size.x * progress, 3), Color(Ui.ACCENT, 0.8))


func _draw_lane(lane: Rect2, now: float, body: Font, display: Font) -> void:
	draw_rect(lane, Color(0.02, 0.03, 0.06, 0.88))
	draw_line(lane.position, Vector2(lane.end.x, lane.position.y), Color(Ui.ACCENT, 0.5), 2.0)
	draw_line(Vector2(lane.position.x, lane.end.y), lane.end, Color(Ui.ACCENT, 0.5), 2.0)
	# Faint pitch lines: one per C, and the staff's other lines between.
	for n: int in range(_chart.low - 2, _chart.high + 3):
		var y: float = _y_of(n, lane)
		var is_c: bool = posmod(n, 12) == 0
		if is_c or posmod(n, 12) in [4, 7]:
			draw_line(Vector2(lane.position.x, y), Vector2(lane.end.x, y), Color(1, 1, 1, 0.1 if is_c else 0.04), 1.0)
	var semitone: float = absf(_y_of(1.0, lane) - _y_of(0.0, lane))
	var tube_h: float = clampf(semitone * 1.3, 16.0, 26.0)
	var now_x: float = _x_of(now, now, lane)
	var t0: float = now - (now_x - lane.position.x) / ((lane.size.x - now_x) / SECONDS_AHEAD)
	var t1: float = now + SECONDS_AHEAD
	# Phrase ends: a faint bar, as Rock Band marks them.
	for phrase: VocalChart.Phrase in _chart.phrases:
		if phrase.e < t0 or phrase.t > t1:
			continue
		var px: float = _x_of(phrase.e + 0.15, now, lane)
		draw_line(Vector2(px, lane.position.y + 6), Vector2(px, lane.end.y - 6), Color(1, 1, 1, 0.12), 2.0)
	for note: VocalChart.VNote in _chart.notes:
		if note.end_time() < t0:
			continue
		if note.t > t1:
			break
		var x0: float = _x_of(note.t, now, lane)
		var x1: float = maxf(_x_of(note.end_time(), now, lane), x0 + 6.0)
		var y: float = lane.get_center().y if note.talk else _y_of(note.p, lane)
		var share: float = note.share if now > note.end_time() + VocalJudge.GRACE else clampf(
				note.on_time / maxf(0.05, (VocalJudge.NEED_TALK if note.talk else VocalJudge.NEED) * note.d), 0.0, 1.0)
		var passed: bool = now > note.end_time()
		var started: bool = now >= note.t
		var base: Color = Color(1.0, 0.8, 0.45) if note.talk else Ui.ACCENT
		var rect := Rect2(x0, y - tube_h * 0.5, x1 - x0, tube_h)
		if note.talk:
			draw_rect(rect, Color(base, 0.12))
			draw_rect(rect, Color(base, 0.75 if not passed else 0.35), false, 2.0)
		else:
			_draw_tube(rect, Color(base, 0.7 if not passed else 0.25))
			_draw_tube(rect.grow_individual(-3.0, -3.0, -3.0, -rect.size.y * 0.5), Color(1, 1, 1, 0.35 if not passed else 0.1))
		if started and share > 0.0:
			_draw_tube(Rect2(rect.position, Vector2(rect.size.x * minf(1.0, (now - note.t) / note.d) if not passed else rect.size.x,
					rect.size.y)), Color(GREEN, 0.25 + 0.55 * share))
	# The now line.
	draw_line(Vector2(now_x, lane.position.y), Vector2(now_x, lane.end.y), Color(Ui.ACCENT, 0.7), 3.0)
	# The voice, as it was sung, folded to the octave of the note under it.
	var previous: Vector2 = Vector2.INF
	var previous_at: float = -INF
	for p: Array in _trace:
		var at: float = float(p[0])
		var shown: float = _fold(float(p[1]), at)
		var point := Vector2(_x_of(at, now, lane), clampf(_y_of(shown, lane), lane.position.y + 4, lane.end.y - 4))
		var color: Color = GREEN if bool(p[2]) else Color(1, 1, 1, 0.8)
		if previous != Vector2.INF and at - previous_at < 0.05 and absf(point.y - previous.y) < semitone * 2.0:
			draw_line(previous, point, color, 3.0, true)
		previous = point
		previous_at = at
	# The singer's arrow.
	if _voice > 0.0:
		var shown_now: float = _fold(_voice, now - _latency)
		var y: float = clampf(_y_of(shown_now, lane), lane.position.y + 10, lane.end.y - 10)
		var target: int = _chart.guide_pitch(now - _latency, 0.3)
		var on: bool = target > 0 and absf(PitchTracker.octave_free_distance(_voice, float(target))) <= _judge.tolerance
		var color: Color = GREEN if on else Ui.TEXT
		draw_colored_polygon(PackedVector2Array([Vector2(now_x + 2, y), Vector2(now_x - 22, y - 13), Vector2(now_x - 22, y + 13)]),
				color)
	# Phrase ratings, rising from the now line.
	var keep: Array[Dictionary] = []
	for popup: Dictionary in _popups:
		var age: float = (Time.get_ticks_msec() - int(popup["born"])) / 1000.0
		if age > 1.4:
			continue
		keep.append(popup)
		var color: Color = RATING_COLORS.get(popup["text"], Ui.TEXT)
		color.a = clampf(1.6 - age * 1.2, 0.0, 1.0)
		var pop_y: float = lane.position.y + 70.0 - age * 40.0
		draw_string(display, Vector2(now_x - 300, pop_y), str(popup["text"]), HORIZONTAL_ALIGNMENT_CENTER, 600,
				int(44 + 8 * minf(age * 6.0, 1.0)), color)
	_popups = keep
	# The count-in.
	if now < 0.0 and _result.is_empty():
		draw_string(display, Vector2(0, lane.get_center().y + 30), str(ceili(-now)), HORIZONTAL_ALIGNMENT_CENTER, lane.size.x,
				80, Ui.TEXT)


## A rounded bar: a rectangle with half-circle ends.
func _draw_tube(rect: Rect2, color: Color) -> void:
	var r: float = rect.size.y * 0.5
	if rect.size.x <= rect.size.y:
		draw_circle(rect.get_center(), r, color)
		return
	draw_rect(Rect2(rect.position.x + r, rect.position.y, rect.size.x - 2.0 * r, rect.size.y), color)
	draw_circle(Vector2(rect.position.x + r, rect.get_center().y), r, color)
	draw_circle(Vector2(rect.end.x - r, rect.get_center().y), r, color)


## The sung pitch moved to the octave nearest the note at `at` (the octave never counts).
func _fold(midi: float, at: float) -> float:
	var target: int = _chart.guide_pitch(at)
	if target <= 0:
		return midi
	return float(target) + PitchTracker.octave_free_distance(midi, float(target))


func _draw_lyrics(size: Vector2, lane: Rect2, now: float, display: Font, body: Font) -> void:
	if not _chart.has_lyrics:
		return
	var index: int = _chart.phrase_at(now)
	if index < 0:
		return
	var top: float = lane.end.y + 18.0
	draw_rect(Rect2(0, top, size.x, 112), Color(0.02, 0.025, 0.04, 0.6))
	_draw_phrase_words(_chart.phrases[index], now, Vector2(size.x * 0.5, top + 52), display, 40, true)
	if index + 1 < _chart.phrases.size():
		_draw_phrase_words(_chart.phrases[index + 1], now, Vector2(size.x * 0.5, top + 96), body, 24, false)


## One lyric line, centred on `center`: the words already sung lit, the one being sung brightest.
func _draw_phrase_words(phrase: VocalChart.Phrase, now: float, center: Vector2, font: Font, font_size: int, live: bool) -> void:
	var words: Array[Dictionary] = []
	for note: VocalChart.VNote in phrase.notes:
		if note.word == "-" or note.word == "":
			if not words.is_empty():
				words[-1]["end"] = note.end_time()
			continue
		words.append({"text": note.word, "t": note.t, "end": note.end_time(), "talk": note.talk})
	var space: float = font.get_string_size(" ", HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	var total: float = 0.0
	for w: Dictionary in words:
		w["width"] = font.get_string_size(str(w["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
		total += float(w["width"]) + space
	var x: float = center.x - (total - space) * 0.5
	for w: Dictionary in words:
		var color: Color = Color(Ui.MUTED, 0.85)
		if live:
			color = Ui.TEXT
			if now >= float(w["end"]):
				color = Ui.ACCENT
			elif now >= float(w["t"]) - 0.05:
				color = GREEN
		if bool(w["talk"]) and live:
			color = color.lerp(Color(1.0, 0.8, 0.45), 0.5)
		draw_string(font, Vector2(x, center.y), str(w["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)
		x += float(w["width"]) + space


func _draw_footer(size: Vector2, body: Font) -> void:
	var y: float = size.y - 30.0
	draw_rect(Rect2(0, size.y - 64, size.x, 64), Color(0.02, 0.025, 0.04, 0.75))
	var guide: String = "OFF (BOT)" if bot != "" else str(GUIDE_LEVELS[guide_level][0])
	var hints: String = "G  GUIDE VOCAL: %s      %s  BACK" % [guide, Ui.back_key()]
	if _result.is_empty() and _chart.phrases.size() > 0 and _now() > _chart.phrases[-1].e + 1.0:
		hints = "ENTER  RESULTS      " + hints
	draw_string(body, Vector2(0, y), hints, HORIZONTAL_ALIGNMENT_CENTER, size.x, 20, Ui.MUTED)
	# The mic: a level bar, and what is wrong when something is.
	var meter := Rect2(40, y - 16, 160, 10)
	draw_rect(meter, Color(1, 1, 1, 0.1))
	var fill: float = clampf((_level_db + 60.0) / 60.0, 0.0, 1.0)
	draw_rect(Rect2(meter.position, Vector2(meter.size.x * fill, meter.size.y)), GREEN if _voice > 0.0 else Color(Ui.MUTED, 0.7))
	draw_string(body, Vector2(40, y - 24), "MIC", HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Ui.MUTED)
	if not _mic.status.begins_with("Listening"):
		draw_string(body, Vector2(40, y - 48), _mic.status, HORIZONTAL_ALIGNMENT_LEFT, size.x * 0.6, 18, Ui.WARM)


func _draw_results(size: Vector2, display: Font, body: Font) -> void:
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.02, 0.025, 0.04, 0.82))
	var cx: float = size.x * 0.5
	var top: float = size.y * 0.2
	draw_string(body, Vector2(0, top), "SING  ·  %s" % str(_result["level"]).to_upper(), HORIZONTAL_ALIGNMENT_CENTER, size.x,
			22, Ui.ACCENT)
	draw_string(display, Vector2(0, top + 56), str(song.get("title", _chart.title)).to_upper(), HORIZONTAL_ALIGNMENT_CENTER,
			size.x, 44, Ui.TEXT)
	draw_string(display, Vector2(0, top + 200), str(_result["grade"]), HORIZONTAL_ALIGNMENT_CENTER, size.x, 150,
			GREEN if str(_result["grade"]) in ["S", "A"] else Ui.TEXT)
	draw_string(display, Vector2(0, top + 262), "%d" % int(_result["score"]), HORIZONTAL_ALIGNMENT_CENTER, size.x, 48, Ui.TEXT)
	draw_string(body, Vector2(0, top + 300), "%d%% of the notes sung   ·   best streak %d lines" % [
			roundi(100.0 * float(_result["share"])), int(_result["best_streak"])], HORIZONTAL_ALIGNMENT_CENTER, size.x, 22, Ui.MUTED)
	var counts: Dictionary = _result["counts"]
	var x: float = cx - 380.0
	for rating: Array in VocalJudge.RATINGS:
		var name: String = rating[0]
		draw_string(display, Vector2(x, top + 370), str(counts[name]), HORIZONTAL_ALIGNMENT_CENTER, 152, 40,
				RATING_COLORS[name])
		draw_string(body, Vector2(x, top + 398), name, HORIZONTAL_ALIGNMENT_CENTER, 152, 16, Ui.MUTED)
		x += 152.0
	var hints: String = "ENTER  AGAIN      TAB  DIFFICULTY: %s      %s  BACK" % [difficulty.to_upper(), Ui.back_key()]
	draw_string(body, Vector2(0, size.y - 60), hints, HORIZONTAL_ALIGNMENT_CENTER, size.x, 22, Ui.TEXT)
