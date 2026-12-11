class_name MicTestScreen
extends Control
## The microphone test (main.gd --screen=mic; in a browser served from this machine,
## index.html?args=--screen=mic). Sing and see what the game hears: the note, how far off it is,
## the level against the gate, and a scrolling pitch strip like a Rock Band vocal lane.
##
##   S   sing a scale: a reference note, then nine target bars, scored the Rock Band way (the octave
##       doesn't matter; within a semitone counts), each bar's share on pitch shown as it passes
##   T   a test tone through the speakers, timed until the mic hears it (the round trip; with
##       headphones on it is never heard, which is what singing wants)
##   D   the next input device
##   ESC / BACKSPACE   back
##
## --mic-file=ABS.wav feeds a recording through the same bus instead of the microphone (heard, and
## captured exactly as the mic would be): for checking the screen without singing into it.
##
## Times: an estimate is stamped with the wall clock its audio was heard at, worked out from how much
## input has arrived since (PitchTracker.fed_seconds) less the input latency, once the round trip has
## measured it. A drive would map the same way onto song time.

signal closed

const STRIP_SECONDS_PAST := 4.5
const STRIP_SECONDS_AHEAD := 2.0
const STRIP_SEMITONES := 24.0
const TRACE_SECONDS := 7.0
## Within this many semitones (octave ignored) of a target counts as on pitch (Rock Band's Easy-ish).
const ON_PITCH := 1.0
const SCALE_STEPS: Array[int] = [0, 2, 4, 5, 7, 5, 4, 2, 0]
const NOTE_SECONDS := 0.8
const NOTE_GAP := 0.2
const COUNT_IN := 2.0
const GREEN := Color(0.45, 1.0, 0.55)

var mic_file: String = ""

var _mic: MicInput
var _tone: AudioStreamPlayer
## [wall seconds, midi, voiced, level dB] for the last TRACE_SECONDS.
var _trace: Array = []
var _latest: PitchTracker.Estimate
var _held_note: float = -1.0
var _center: float = 60.0
## Targets: {start, end, midi, hits, total}.
var _targets: Array[Dictionary] = []
var _scale_result: String = ""
var _tone_started: float = -1.0
var _round_trip_ms: float = -1.0
var _round_trip_text: String = "T: time the speakers to the mic."
var _input_latency: float = 0.0
var _file_player: AudioStreamPlayer
var _log_at: float = -1.0
var _log_windows: int = 0
var _log_silent: int = 0
var _log_voiced: int = 0


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_mic = MicInput.new()
	add_child(_mic)
	_tone = AudioStreamPlayer.new()
	_tone.volume_db = -8.0
	add_child(_tone)
	if mic_file != "":
		_start_file()
	else:
		_mic.start()


func _start_file() -> void:
	var stream: AudioStream = null
	if mic_file.get_extension().to_lower() == "wav":
		stream = AudioStreamWAV.load_from_file(mic_file)
	elif mic_file.get_extension().to_lower() == "ogg":
		stream = AudioStreamOggVorbis.load_from_file(mic_file)
	if stream == null:
		_mic.status = "Couldn't read %s." % mic_file
		return
	# The file plays into the Mic bus, unmuted so it is heard, and is captured as the mic would be.
	AudioServer.set_bus_mute(MicInput._ensure_bus(), false)
	_mic.listen_to_bus(mic_file.get_file())
	_file_player = AudioStreamPlayer.new()
	_file_player.stream = stream
	_file_player.bus = MicInput.BUS
	_file_player.playback_type = AudioServer.PLAYBACK_TYPE_STREAM
	add_child(_file_player)
	_file_player.play()


func _exit_tree() -> void:
	if _file_player:
		AudioServer.set_bus_mute(AudioServer.get_bus_index(MicInput.BUS), true)
	if _mic:
		_mic.stop()


func _now() -> float:
	return Time.get_ticks_usec() / 1e6


func _process(_delta: float) -> void:
	if _mic.tracker == null:
		queue_redraw()
		return
	var now: float = _now()
	var behind: float = _mic.tracker.fed_seconds()
	_log_second(now)
	for e: PitchTracker.Estimate in _mic.tracker.take_estimates():
		_log_windows += 1
		if e.level_db <= -100.0:
			_log_silent += 1
		if e.voiced:
			_log_voiced += 1
		var heard_at: float = now - (behind - e.t) - _input_latency
		_trace.append([heard_at, e.midi, e.voiced, e.level_db])
		_latest = e
		if e.voiced:
			_score(heard_at, e.midi)
			_check_round_trip(now - (behind - e.t), e.midi)
		else:
			_score(heard_at, -1.0)
	while not _trace.is_empty() and float(_trace[0][0]) < now - TRACE_SECONDS:
		_trace.pop_front()
	_held_note = _steady_note()
	if _tone_started > 0.0 and now - _tone_started > 1.6:
		_tone_started = -1.0
		_round_trip_text = "The mic never heard the tone (headphones on? good for singing)."
	if not _targets.is_empty() and _scale_result == "" and now > float(_targets[-1]["end"]) + 0.3:
		_finish_scale()
	_follow_center()
	queue_redraw()


## Once a second, a line on stdout for checking a run from its log: frames in, windows looked at,
## how many were digital silence (the stream starved: dropouts) and how many sung, and the floor.
func _log_second(now: float) -> void:
	if now - _log_at < 1.0:
		return
	if _log_at > 0.0:
		print("MIC frames/s=%d windows=%d silent=%d voiced=%d floor=%.1f gate=%.1f latest=%.1f dB %s" % [
				_mic.frames_per_second, _log_windows, _log_silent, _log_voiced, _mic.tracker.noise_db,
				_mic.tracker.gate_db(), _latest.level_db if _latest else -999.0, _mic.status])
	_log_at = now
	_log_windows = 0
	_log_silent = 0
	_log_voiced = 0


## The median of the last 0.15 s of voiced estimates, for the big readout (steadier than one window).
func _steady_note() -> float:
	var recent: Array[float] = []
	for i: int in range(_trace.size() - 1, -1, -1):
		if float(_trace[i][0]) < _now() - 0.15 - _input_latency:
			break
		if bool(_trace[i][2]):
			recent.append(float(_trace[i][1]))
	if recent.is_empty():
		return -1.0
	recent.sort()
	return recent[recent.size() / 2]


func _follow_center() -> void:
	var goal: float = _center
	if not _targets.is_empty():
		goal = float(_targets[0]["midi"]) + 3.5
	else:
		var voiced: Array[float] = []
		for p: Array in _trace:
			if bool(p[2]):
				voiced.append(float(p[1]))
		if voiced.size() > 10:
			voiced.sort()
			goal = voiced[voiced.size() / 2]
	_center = lerpf(_center, goal, 0.04)


func _score(at: float, midi: float) -> void:
	for target: Dictionary in _targets:
		if at >= float(target["start"]) and at <= float(target["end"]):
			target["total"] = int(target["total"]) + 1
			if midi > 0.0 and absf(PitchTracker.octave_free_distance(midi, float(target["midi"]))) <= ON_PITCH:
				target["hits"] = int(target["hits"]) + 1


func _check_round_trip(heard_at_raw: float, midi: float) -> void:
	if _tone_started < 0.0 or heard_at_raw < _tone_started:
		return
	if absf(PitchTracker.octave_free_distance(midi, 69.0)) > 0.7:
		return
	_round_trip_ms = (heard_at_raw - _tone_started) * 1000.0
	_tone_started = -1.0
	var output_ms: float = AudioServer.get_output_latency() * 1000.0
	_input_latency = maxf(0.0, (_round_trip_ms - output_ms) / 1000.0)
	_round_trip_text = "Speakers to mic: %d ms (output reports %d ms, so input about %d ms; now allowed for)" % [
			roundi(_round_trip_ms), roundi(output_ms), roundi(_input_latency * 1000.0)]


func _start_scale() -> void:
	var tonic: float = 60.0
	if _held_note > 0.0 or _center != 60.0:
		var around: float = _held_note if _held_note > 0.0 else _center
		tonic = 60.0 + 12.0 * roundf((around - 64.0) / 12.0)
	var start: float = _now() + COUNT_IN
	_targets.clear()
	for i: int in SCALE_STEPS.size():
		var t: float = start + i * (NOTE_SECONDS + NOTE_GAP)
		_targets.append({"start": t, "end": t + NOTE_SECONDS, "midi": tonic + SCALE_STEPS[i], "hits": 0, "total": 0})
	_scale_result = ""
	_center = tonic + 3.5
	# The first note, heard during the count-in only, so it never scores itself.
	_play_tone(tonic, 0.9)


func _finish_scale() -> void:
	var sum: float = 0.0
	for target: Dictionary in _targets:
		sum += _share(target)
	_scale_result = "Scale: %d%% on pitch" % roundi(100.0 * sum / _targets.size())


func _share(target: Dictionary) -> float:
	return float(target["hits"]) / maxf(1.0, float(target["total"]))


func _play_tone(midi: float, seconds: float) -> void:
	_tone.stream = make_tone(midi, seconds)
	_tone.play()


func _start_round_trip() -> void:
	_round_trip_text = "Listening for the tone..."
	_input_latency = 0.0
	_tone_started = _now()
	_play_tone(69.0, 0.7)


## A soft organ-ish note: three partials, a short fade in and out.
static func make_tone(midi: float, seconds: float, rate: int = 44100) -> AudioStreamWAV:
	var hz: float = PitchTracker.hz_of(midi)
	var count: int = int(seconds * rate)
	var data := PackedByteArray()
	data.resize(count * 2)
	for i: int in count:
		var t: float = float(i) / rate
		var envelope: float = minf(1.0, minf(t / 0.02, (seconds - t) / 0.08))
		var s: float = 0.5 * sin(TAU * hz * t) + 0.2 * sin(TAU * 2.0 * hz * t) + 0.1 * sin(TAU * 3.0 * hz * t)
		data.encode_s16(i * 2, int(clampf(s * envelope, -1.0, 1.0) * 32000.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = rate
	wav.stereo = false
	wav.data = data
	return wav


func _unhandled_input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	get_viewport().set_input_as_handled()
	match (event as InputEventKey).physical_keycode:
		KEY_ESCAPE, KEY_BACKSPACE:
			closed.emit()
		KEY_S:
			_start_scale()
		KEY_T:
			_start_round_trip()
		KEY_D:
			_mic.next_device()
			_trace.clear()


# --- Drawing ---------------------------------------------------------------------------------

func _strip_rect() -> Rect2:
	var size: Vector2 = get_viewport_rect().size
	return Rect2(60.0, 190.0, size.x - 120.0, size.y - 190.0 - 250.0)


func _y_of(midi: float, strip: Rect2) -> float:
	return strip.end.y - (midi - (_center - STRIP_SEMITONES * 0.5)) / STRIP_SEMITONES * strip.size.y


func _x_of(at: float, now: float, strip: Rect2) -> float:
	var now_x: float = strip.position.x + strip.size.x * STRIP_SECONDS_PAST / (STRIP_SECONDS_PAST + STRIP_SECONDS_AHEAD)
	return now_x + (at - now) * strip.size.x / (STRIP_SECONDS_PAST + STRIP_SECONDS_AHEAD)


func _draw() -> void:
	var size: Vector2 = get_viewport_rect().size
	var body: Font = Ui.font()
	var display: Font = Ui.display_font()
	var mono: Font = Ui.mono_font()
	var now: float = _now()
	# The world keeps rolling behind, dimmed well down: this screen is all small text and thin lines.
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.02, 0.025, 0.04, 0.86))
	draw_string(display, Vector2(60, 100), "MIC TEST", HORIZONTAL_ALIGNMENT_LEFT, -1, 56, Ui.TEXT)
	var platform: String = "browser" if OS.has_feature("web") else "desktop"
	var device: String = AudioServer.input_device
	var info: String = "%s  ·  input: %s  ·  %d Hz  ·  %s" % [platform, device, roundi(AudioServer.get_mix_rate()),
			_mic.status]
	draw_string(body, Vector2(60, 140), info, HORIZONTAL_ALIGNMENT_LEFT, size.x - 120, 20, Ui.MUTED)
	var tracker: PitchTracker = _mic.tracker
	if tracker:
		var cost: String = "arriving %d frames/s  ·  %d looks, %.2f ms each (max %.2f)  ·  gate %d dB (floor %d)" % [
				_mic.frames_per_second, tracker.analyses,
				tracker.analysis_usec_total / 1000.0 / maxi(1, tracker.analyses), tracker.analysis_usec_max / 1000.0,
				roundi(tracker.gate_db()), roundi(tracker.noise_db)]
		draw_string(mono, Vector2(60, 170), cost, HORIZONTAL_ALIGNMENT_LEFT, size.x - 120, 16, Ui.MUTED)
	_draw_strip(now)
	_draw_readout(size, display, body, mono)
	var hints: String = "S  SING A SCALE      T  SPEAKERS-TO-MIC TIME      D  NEXT INPUT      %s  BACK" % Ui.back_key()
	draw_string(body, Vector2(0, size.y - 30), hints, HORIZONTAL_ALIGNMENT_CENTER, size.x, 20, Ui.MUTED)


func _draw_strip(now: float) -> void:
	var strip: Rect2 = _strip_rect()
	draw_rect(strip, Color(0, 0, 0, 0.45))
	var body: Font = Ui.font()
	var low: int = int(floor(_center - STRIP_SEMITONES * 0.5))
	for n: int in range(low, low + int(STRIP_SEMITONES) + 2):
		var y: float = _y_of(n, strip)
		if y < strip.position.y or y > strip.end.y:
			continue
		var is_c: bool = posmod(n, 12) == 0
		draw_line(Vector2(strip.position.x, y), Vector2(strip.end.x, y),
				Color(1, 1, 1, 0.16 if is_c else 0.05), 1.0)
		if is_c:
			draw_string(body, Vector2(strip.position.x + 6, y - 4), PitchTracker.note_name(n), HORIZONTAL_ALIGNMENT_LEFT,
					-1, 14, Color(Ui.MUTED, 0.8))
	var now_x: float = _x_of(now, now, strip)
	draw_line(Vector2(now_x, strip.position.y), Vector2(now_x, strip.end.y), Color(Ui.ACCENT, 0.6), 2.0)
	var semitone_px: float = strip.size.y / STRIP_SEMITONES
	# Targets: a bar per note, filling with its share on pitch once it has passed.
	for target: Dictionary in _targets:
		var x0: float = _x_of(float(target["start"]), now, strip)
		var x1: float = _x_of(float(target["end"]), now, strip)
		if x1 < strip.position.x or x0 > strip.end.x:
			continue
		x0 = maxf(x0, strip.position.x)
		x1 = minf(x1, strip.end.x)
		var y: float = _y_of(float(target["midi"]), strip)
		var bar := Rect2(x0, y - semitone_px * 0.45, x1 - x0, semitone_px * 0.9)
		draw_rect(bar, Color(Ui.ACCENT, 0.22))
		draw_rect(bar, Color(Ui.ACCENT, 0.9), false, 2.0)
		if now > float(target["end"]):
			var share: float = _share(target)
			draw_rect(Rect2(bar.position, Vector2(bar.size.x * share, bar.size.y)), Color(GREEN, 0.55))
			draw_string(body, Vector2(bar.position.x, bar.position.y - 6), "%d%%" % roundi(100.0 * share),
					HORIZONTAL_ALIGNMENT_LEFT, -1, 16, GREEN if share >= 0.5 else Ui.WARM)
	if not _targets.is_empty() and now < float(_targets[0]["start"]):
		draw_string(Ui.display_font(), Vector2(strip.position.x, strip.position.y + 60),
				"SING ALONG IN %d" % ceili(float(_targets[0]["start"]) - now), HORIZONTAL_ALIGNMENT_CENTER,
				strip.size.x, 40, Ui.TEXT)
	# The voice: drawn at the octave nearest the target it is under, Rock Band style, else as sung.
	var previous: Vector2 = Vector2.INF
	var previous_at: float = -INF
	for p: Array in _trace:
		var at: float = float(p[0])
		if not bool(p[2]):
			previous = Vector2.INF
			continue
		var midi: float = float(p[1])
		var target_midi: float = _target_at(at)
		var on: bool = false
		if target_midi > 0.0:
			var distance: float = PitchTracker.octave_free_distance(midi, target_midi)
			midi = target_midi + distance
			on = absf(distance) <= ON_PITCH
		var point := Vector2(_x_of(at, now, strip), clampf(_y_of(midi, strip), strip.position.y, strip.end.y))
		if point.x < strip.position.x:
			continue
		var color: Color = GREEN if on else Ui.TEXT
		if previous != Vector2.INF and at - previous_at < 0.05 and absf(point.y - previous.y) < semitone_px * 1.5:
			draw_line(previous, point, color, 4.0, true)
		else:
			draw_circle(point, 2.5, color)
		previous = point
		previous_at = at
	if _held_note > 0.0:
		var shown: float = _held_note
		var target_now: float = _target_at(now - _input_latency)
		if target_now > 0.0:
			shown = target_now + PitchTracker.octave_free_distance(shown, target_now)
		var y: float = clampf(_y_of(shown, strip), strip.position.y, strip.end.y)
		draw_colored_polygon(PackedVector2Array([Vector2(now_x + 4, y), Vector2(now_x + 22, y - 10),
				Vector2(now_x + 22, y + 10)]), Ui.ACCENT)


func _target_at(at: float) -> float:
	for target: Dictionary in _targets:
		if at >= float(target["start"]) - 0.1 and at <= float(target["end"]) + 0.1:
			return float(target["midi"])
	return -1.0


func _draw_readout(size: Vector2, display: Font, body: Font, mono: Font) -> void:
	var top: float = size.y - 240.0
	var left: float = 60.0
	if _held_note > 0.0:
		draw_string(display, Vector2(left, top + 110), PitchTracker.note_name(_held_note), HORIZONTAL_ALIGNMENT_LEFT, -1,
				110, Ui.TEXT)
		var cents: float = 100.0 * (_held_note - roundf(_held_note))
		draw_string(body, Vector2(left, top + 150), "%.0f Hz   %+d cents" % [PitchTracker.hz_of(_held_note), roundi(cents)],
				HORIZONTAL_ALIGNMENT_LEFT, -1, 26, Ui.MUTED)
		# The cents bar: centre is in tune.
		var bar := Rect2(left + 260, top + 40, 360, 22)
		draw_rect(bar, Color(1, 1, 1, 0.08))
		draw_line(Vector2(bar.get_center().x, bar.position.y - 4), Vector2(bar.get_center().x, bar.end.y + 4), Ui.MUTED, 2.0)
		var mark_x: float = bar.get_center().x + cents / 50.0 * bar.size.x * 0.5
		draw_rect(Rect2(mark_x - 5, bar.position.y, 10, bar.size.y), GREEN if absf(cents) < 20.0 else Ui.WARM)
	else:
		draw_string(display, Vector2(left, top + 110), "—", HORIZONTAL_ALIGNMENT_LEFT, -1, 110, Color(Ui.MUTED, 0.5))
		draw_string(body, Vector2(left, top + 150), "Sing, hum or whistle.", HORIZONTAL_ALIGNMENT_LEFT, -1, 26, Ui.MUTED)
	# The level meter, with the gate marked: below it nothing counts as singing.
	var meter := Rect2(left + 260, top + 90, 360, 22)
	draw_rect(meter, Color(1, 1, 1, 0.08))
	if _latest and _mic.tracker:
		var fill: float = clampf((_latest.level_db + 60.0) / 60.0, 0.0, 1.0)
		draw_rect(Rect2(meter.position, Vector2(meter.size.x * fill, meter.size.y)),
				GREEN if _latest.voiced else Color(Ui.MUTED, 0.7))
		var gate_x: float = meter.position.x + clampf((_mic.tracker.gate_db() + 60.0) / 60.0, 0.0, 1.0) * meter.size.x
		draw_line(Vector2(gate_x, meter.position.y - 6), Vector2(gate_x, meter.end.y + 6), Ui.WARM, 2.0)
		draw_string(mono, Vector2(meter.end.x + 14, meter.end.y - 3), "%d dB   sure %d%%" % [roundi(_latest.level_db),
				roundi(100.0 * _latest.confidence)], HORIZONTAL_ALIGNMENT_LEFT, -1, 18, Ui.MUTED)
	draw_string(body, Vector2(left + 260, top + 30), "PITCH", HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Ui.MUTED)
	draw_string(body, Vector2(left + 260, top + 84), "LEVEL  (orange line: the gate)", HORIZONTAL_ALIGNMENT_LEFT, -1, 16,
			Ui.MUTED)
	var right: float = size.x - 60.0
	draw_string(body, Vector2(right - 700, top + 50), _round_trip_text, HORIZONTAL_ALIGNMENT_RIGHT, 700, 20, Ui.MUTED)
	if _scale_result != "":
		draw_string(display, Vector2(right - 700, top + 120), _scale_result, HORIZONTAL_ALIGNMENT_RIGHT, 700, 48, GREEN)
