class_name SongClock
extends RefCounted
## The one place song time comes from.
##
## The web version summed frame times, which drifts away from real audio. Here,
## during playback, time is read from what the audio hardware has actually
## played. There is also a manual mode, advanced by hand, so a bot can run a
## whole song deterministically in a headless test.
##
## Stems with silence before song time 0 (`pad`, the web build's: Chart.audio_pad) start during the
## lead-in instead of at its end, as soon as the silence left covers what is left of it. In a browser
## Godot copies a stem's whole decoded buffer every time it starts one (its JS getAudioBuffer ->
## _duplicateAudioBuffer: 44-185 ms for both stems, longer songs longer), and at song time 0 that froze
## the road just as the first notes came (2026-12-07, after v16). A drive's lead-in starts from
## PlaySession's hold, so the copy now lands in the first frame after it, with the road still at rest.

enum Mode { STOPPED, LEAD_IN, PLAYING, PAUSED }

## How the heard time steers the drawn one (2026-12-01, the Windows lag). The audio position arrives in
## mix-sized chunks, and get_time_since_last_mix() only partly fills the gaps in a browser: in Chromium on
## the Mac, at a steady 60 fps, some frames did not advance at all and some jumped 64 ms, and a Windows
## browser mixes in bigger chunks still. Notes drawn at that time stall and jump. So while playing, time
## runs on the wall clock and is eased toward what the audio says, closing 1 - exp(-dt / CLOCK_EASE_S) of
## the gap each update (a constant gap is gone in ~0.5 s; frame-to-frame jitter is cut ~10-fold), and
## snaps to the audio when the two are over CLOCK_SNAP_S apart (the start, a seek, a hitch). Judging
## reads the same clock: the easing moves it a few ms at most, inside every timing window.
const CLOCK_EASE_S := 0.15
const CLOCK_SNAP_S := 0.1

## The eased clock is the Web build's: the desktop game's audio thread fills the gaps between mixes smoothly,
## so it keeps reading the audio time directly, as it was tuned and calibrated.
var eased: bool = OS.has_feature("web")

var mode: Mode = Mode.STOPPED
var manual: bool = false
## Player-calibrated seconds, added on top of the driver's reported latency.
var offset: float = 0.0
## Seconds of silence at the start of both stems, before song time 0 (Chart.audio_pad). 0: none.
var pad: float = 0.0
## Practice runs play slower: the stems' pitch scale. Song time then passes at this
## fraction of real time, so everything measured in real seconds is scaled by it.
var speed: float = 1.0
## More players that start, pause and stop with the stems, from the same position, in the same mix: a
## drive with singing on, when a bot sings (PlaySession: the guide vocal into the microphone's bus).
var followers: Array[AudioStreamPlayer] = []

var _manual_now: float = 0.0
var _backing: AudioStreamPlayer
var _lead: AudioStreamPlayer
var _lead_in_end_usec: int = 0
var _lead_in_remaining: float = 0.0
var _paused_during_lead_in: bool = false
var _frozen: float = 0.0
var _last: float = -INF
## When now() last ran while playing, so time can run on after the audio ends.
var _wall_usec: int = 0


func _init(backing: AudioStreamPlayer = null, lead: AudioStreamPlayer = null) -> void:
	_backing = backing
	_lead = lead
	manual = backing == null


func start(lead_in: float) -> void:
	_last = -INF
	if manual:
		_manual_now = -lead_in
		mode = Mode.PLAYING
		return
	_lead_in_end_usec = Time.get_ticks_usec() + int(lead_in * 1000000.0)
	mode = Mode.LEAD_IN


## Starts the stems at song time `position`, now: the battle spectator joins a run already under way
## (BattleSpectate). A position before 0 waits out the rest of the lead-in, as start() does.
func start_from(position: float) -> void:
	if manual:
		_last = -INF
		_manual_now = position
		mode = Mode.PLAYING
		return
	if position < -pad:
		start(-position / speed)
		return
	# Seeded, so now() has a time even if the stems end at once (joined in the run's last seconds,
	# after the audio but before the run ends): it then runs on with the wall clock.
	_last = position - _total_latency()
	_wall_usec = Time.get_ticks_usec()
	_start_audio(position)


## Call once per frame. Hands over from the silent lead-in to the audio: at its end, or with padded
## stems (`pad`) as soon as their silence covers what is left of it.
func update() -> void:
	if manual or mode != Mode.LEAD_IN:
		return
	var left: float = float(_lead_in_end_usec - Time.get_ticks_usec()) / 1000000.0 * speed
	if left <= 0.0:
		_start_audio(0.0)
	elif pad > 0.0 and left <= pad:
		_start_audio(-left)


func advance(dt: float) -> void:
	assert(manual, "advance() is only for the manual test clock")
	if mode == Mode.PLAYING:
		_manual_now += dt


func now() -> float:
	if manual:
		return _manual_now
	var t: float = _last
	match mode:
		Mode.LEAD_IN:
			# Ends on exactly the value playback starts from, so nothing jumps at the handover.
			t = -float(_lead_in_end_usec - Time.get_ticks_usec()) / 1000000.0 * speed - _total_latency()
			_wall_usec = Time.get_ticks_usec()  # the eased clock below carries on from here
		Mode.PLAYING:
			var wall: int = Time.get_ticks_usec()
			var dt: float = float(wall - _wall_usec) / 1000000.0
			if _backing.playing:
				var heard: float = _backing.get_playback_position() - pad + AudioServer.get_time_since_last_mix() * speed - _total_latency()
				# Eased toward the audio, not set to it (CLOCK_EASE_S): see the constants.
				var predicted: float = _last + dt * speed
				if not eased or _last == -INF or _wall_usec == 0 or absf(heard - predicted) > CLOCK_SNAP_S:
					t = heard
				else:
					t = predicted + (heard - predicted) * (1.0 - exp(-dt / CLOCK_EASE_S))
			elif _last > -INF:
				# The audio has run out, but the run ends PlaySession.END_TAIL after the last note,
				# which can be later: with time stuck at the audio's end the run never finished
				# (Vox Ex Profundis, last note ending 1.4 s before its audio did; 2026-11-11).
				# Time runs on with the wall clock.
				t = _last + dt * speed
			_wall_usec = wall
		Mode.PAUSED:
			return _frozen
	# Position updates arrive in mix-sized chunks. Time must never run backwards.
	_last = maxf(_last, t)
	return _last


func pause() -> void:
	if mode == Mode.PAUSED or mode == Mode.STOPPED:
		return
	_frozen = now()
	if not manual:
		_paused_during_lead_in = mode == Mode.LEAD_IN
		if _paused_during_lead_in:
			_lead_in_remaining = float(_lead_in_end_usec - Time.get_ticks_usec()) / 1000000.0
		else:
			_set_stream_paused(true)
	mode = Mode.PAUSED


func resume() -> void:
	if mode != Mode.PAUSED:
		return
	if manual:
		mode = Mode.PLAYING
	elif _paused_during_lead_in:
		_lead_in_end_usec = Time.get_ticks_usec() + int(_lead_in_remaining * 1000000.0)
		mode = Mode.LEAD_IN
	else:
		_set_stream_paused(false)
		_wall_usec = Time.get_ticks_usec()  # a pause after the audio ended must not jump time on
		mode = Mode.PLAYING


func stop() -> void:
	if not manual:
		_backing.stop()
		_lead.stop()
		for player: AudioStreamPlayer in followers:
			player.stop()
	mode = Mode.STOPPED


## How far apart the two stems are, in seconds. Used by the timing check.
func stem_gap() -> float:
	if manual or mode != Mode.PLAYING:
		return 0.0
	return absf(_backing.get_playback_position() - _lead.get_playback_position())


func _total_latency() -> float:
	return (AudioServer.get_output_latency() + offset) * speed


## Both stems from song time `position` (which may be before 0, down to -pad, inside the silence).
func _start_audio(position: float) -> void:
	var from: float = maxf(position + pad, 0.0)
	# Locking the mixer guarantees both stems begin in the same mix, sample-aligned.
	AudioServer.lock()
	_backing.play(from)
	_lead.play(from)
	for player: AudioStreamPlayer in followers:
		player.play(from)
	AudioServer.unlock()
	mode = Mode.PLAYING


func _set_stream_paused(paused: bool) -> void:
	AudioServer.lock()
	_backing.stream_paused = paused
	_lead.stream_paused = paused
	for player: AudioStreamPlayer in followers:
		player.stream_paused = paused
	AudioServer.unlock()
