class_name PitchTracker
extends RefCounted
## The sung pitch, from raw audio: YIN (de Cheveigné & Kawahara, 2002) in plain GDScript, so the
## same code runs on desktop and in the browser build (no native add-on).
##
## Feed it audio as it arrives (push: stereo frames, as AudioEffectCapture hands them over; or
## push_mono) at the input's own rate. It mixes to mono, removes DC and rumble, low-passes and
## keeps every Nth sample (about 11 kHz, plenty for a voice's fundamental), and every HOP
## of those samples looks at the newest WINDOW of them against the same stretch up to one longest
## period earlier. Each look is one Estimate: when (seconds of input fed so far, at the window's
## middle), the pitch in Hz and as a fractional MIDI note, how sure YIN is, and how loud the window
## was. take_estimates() drains them.
##
## Voiced means loud enough and periodic enough: at least the gate (gate_db) and YIN's confidence
## at least MIN_CONFIDENCE. An unvoiced estimate still carries its level, for meters.
##
## Range: MIN_HZ (C2, below any sung bass note) to MAX_HZ (C6, above any lead line in the
## songs). Octaves are left as heard: scoring a singer the Rock Band way ignores the octave
## (octave_free_distance), so a voice an octave off the record is still right.
##
## Cost (2026-12-10, Windows desktop, Godot 4.7): see tests/test_pitch_tracker.gd's COST line.
## The difference sum takes every other sample of the window (SUM_STRIDE): the signal is
## low-passed well under the analysis rate's Nyquist, so neighbours carry nearly the same
## information, and it halves the work.

const MIN_HZ := 65.4
const MAX_HZ := 1046.5
## Analysis rate the input is brought down to (the nearest whole step down from the input rate).
const TARGET_RATE := 11025.0
## Samples (at the analysis rate) in each window, and between windows: 23 ms and 11.6 ms at 11 kHz.
const WINDOW := 256
const HOP := 128
const SUM_STRIDE := 2
## YIN's absolute threshold on the cumulative-mean-normalised difference.
const THRESHOLD := 0.15
const MIN_CONFIDENCE := 0.7
## The gate: never below GATE_FLOOR_DB, and GATE_ABOVE_NOISE_DB over the noise floor. The floor is
## the NOISE_PERCENTILE level of the last NOISE_WINDOWS windows that were NOT singing (quiet,
## or aperiodic: breaths, consonants, the room, drums leaking from the speakers). A held note never
## enters it, so however long it is held it can't become the floor and gate itself.
const GATE_FLOOR_DB := -50.0
const GATE_ABOVE_NOISE_DB := 6.0
const NOISE_WINDOWS := 200
const NOISE_PERCENTILE := 0.3
const LOW_CUT_HZ := 60.0
const HIGH_CUT_HZ := 2500.0


class Estimate:
	extends RefCounted
	## Seconds of input fed before the middle of this window.
	var t: float
	## 0 when unvoiced.
	var hz: float
	## Fractional MIDI note (69 = A4), or -1 when unvoiced.
	var midi: float
	## 0..1: 1 - YIN's normalised dip at the chosen period (0 when the window was too quiet to look).
	var confidence: float
	## Window level, dBFS.
	var level_db: float
	var voiced: bool

	func _init(at: float, freq: float, note: float, conf: float, db: float, is_voiced: bool) -> void:
		t = at
		hz = freq
		midi = note
		confidence = conf
		level_db = db
		voiced = is_voiced


var input_rate: float
var analysis_rate: float
var step: int
## The noise floor, dBFS (see NOISE_WINDOWS); -120 until a few unvoiced windows have been heard.
var noise_db: float = -120.0
## Every analysis's cost, for the test screen.
var analyses: int = 0
var analysis_usec_total: int = 0
var analysis_usec_max: int = 0

var _min_lag: int
var _max_lag: int
var _span: int
var _buf := PackedFloat32Array()
var _since_hop: int = 0
var _decimate_phase: int = 0
var _fed: int = 0
var _estimates: Array[Estimate] = []
# Levels of recent unvoiced windows, a ring, for the noise floor.
var _quiet_levels := PackedFloat32Array()
var _quiet_next: int = 0
var _quiet_count: int = 0
# DC / rumble: one-pole high-pass. Then a two-pole (RBJ biquad) low-pass at the input rate.
var _hp_a: float
var _hp_prev_in: float = 0.0
var _hp_prev_out: float = 0.0
var _b0: float
var _b1: float
var _b2: float
var _a1: float
var _a2: float
var _x1: float = 0.0
var _x2: float = 0.0
var _y1: float = 0.0
var _y2: float = 0.0
# Scratch, kept between calls so analysis allocates nothing.
var _diff := PackedFloat32Array()


func _init(rate: float = 44100.0) -> void:
	input_rate = rate
	step = maxi(1, int(floor(rate / TARGET_RATE + 0.01)))
	analysis_rate = rate / step
	_min_lag = maxi(2, int(floor(analysis_rate / MAX_HZ)))
	_max_lag = int(ceil(analysis_rate / MIN_HZ))
	_span = WINDOW + _max_lag + 2
	_diff.resize(_max_lag + 2)
	_quiet_levels.resize(NOISE_WINDOWS)
	_hp_a = exp(-TAU * LOW_CUT_HZ / rate)
	var w0: float = TAU * HIGH_CUT_HZ / rate
	var alpha: float = sin(w0) / (2.0 * 0.7071)
	var a0: float = 1.0 + alpha
	_b0 = (1.0 - cos(w0)) * 0.5 / a0
	_b1 = (1.0 - cos(w0)) / a0
	_b2 = _b0
	_a1 = -2.0 * cos(w0) / a0
	_a2 = (1.0 - alpha) / a0


## Stereo frames at input_rate (AudioEffectCapture.get_buffer).
func push(frames: PackedVector2Array) -> void:
	for f: Vector2 in frames:
		_take(0.5 * (f.x + f.y))


## Mono samples at input_rate.
func push_mono(samples: PackedFloat32Array) -> void:
	for s: float in samples:
		_take(s)


## Everything analysed since the last call, oldest first.
func take_estimates() -> Array[Estimate]:
	var out: Array[Estimate] = _estimates
	_estimates = []
	return out


## Seconds of input fed so far.
func fed_seconds() -> float:
	return _fed / input_rate


## The level a window must reach to count as singing, dBFS.
func gate_db() -> float:
	return maxf(GATE_FLOOR_DB, noise_db + GATE_ABOVE_NOISE_DB)


func _take(x: float) -> void:
	_fed += 1
	var hp: float = _hp_a * (_hp_prev_out + x - _hp_prev_in)
	_hp_prev_in = x
	_hp_prev_out = hp
	var y: float = _b0 * hp + _b1 * _x1 + _b2 * _x2 - _a1 * _y1 - _a2 * _y2
	_x2 = _x1
	_x1 = hp
	_y2 = _y1
	_y1 = y
	_decimate_phase += 1
	if _decimate_phase < step:
		return
	_decimate_phase = 0
	_buf.append(y)
	_since_hop += 1
	if _since_hop >= HOP and _buf.size() >= _span:
		_since_hop = 0
		if _buf.size() > _span:
			_buf = _buf.slice(_buf.size() - _span)
		_analyse()


func _analyse() -> void:
	var started: int = Time.get_ticks_usec()
	var x: PackedFloat32Array = _buf
	# The window is the newest WINDOW samples, compared with the same stretch `tau` earlier, so an
	# estimate is about half a window (12 ms) behind the newest audio rather than a whole span.
	var base: int = _span - WINDOW
	var energy: float = 0.0
	for j: int in range(base, _span):
		energy += x[j] * x[j]
	var rms: float = sqrt(energy / WINDOW)
	var db: float = linear_to_db(rms) if rms > 1e-9 else -120.0
	# The window's middle, in seconds of input.
	var t: float = (_fed - WINDOW * 0.5 * step) / input_rate
	if db < GATE_FLOOR_DB:
		_note_unvoiced(db)
		_estimates.append(Estimate.new(t, 0.0, -1.0, 0.0, db, false))
		_count(started)
		return
	# Difference function d(tau) and its cumulative-mean normalisation, in place.
	_diff[0] = 1.0
	var running: float = 0.0
	for tau: int in range(1, _max_lag + 1):
		var acc: float = 0.0
		for j: int in range(base, _span, SUM_STRIDE):
			var delta: float = x[j] - x[j - tau]
			acc += delta * delta
		running += acc
		_diff[tau] = acc * tau / running if running > 0.0 else 1.0
	# The first dip under the threshold, followed down to its bottom; else the deepest dip.
	var best_tau: int = -1
	var lag: int = _min_lag
	while lag <= _max_lag:
		if _diff[lag] < THRESHOLD:
			while lag + 1 <= _max_lag and _diff[lag + 1] < _diff[lag]:
				lag += 1
			best_tau = lag
			break
		lag += 1
	if best_tau < 0:
		var lowest: float = INF
		for k: int in range(_min_lag, _max_lag + 1):
			if _diff[k] < lowest:
				lowest = _diff[k]
				best_tau = k
	var confidence: float = clampf(1.0 - _diff[best_tau], 0.0, 1.0)
	# Parabolic interpolation around the dip for a fractional period.
	var period: float = float(best_tau)
	if best_tau > 1 and best_tau < _max_lag:
		var s0: float = _diff[best_tau - 1]
		var s1: float = _diff[best_tau]
		var s2: float = _diff[best_tau + 1]
		var denom: float = s0 - 2.0 * s1 + s2
		if absf(denom) > 1e-9:
			period += clampf(0.5 * (s0 - s2) / denom, -0.5, 0.5)
	var hz: float = analysis_rate / period
	var periodic: bool = confidence >= MIN_CONFIDENCE and hz >= MIN_HZ * 0.97 and hz <= MAX_HZ * 1.03
	var voiced: bool = periodic and db >= gate_db()
	if not voiced:
		_note_unvoiced(db)
	_estimates.append(Estimate.new(t, hz if voiced else 0.0, midi_of(hz) if voiced else -1.0, confidence, db, voiced))
	_count(started)


func _note_unvoiced(db: float) -> void:
	_quiet_levels[_quiet_next] = db
	_quiet_next = (_quiet_next + 1) % NOISE_WINDOWS
	_quiet_count += 1
	# Worked out again every tenth of the ring: a sort of 200 floats.
	if _quiet_count < 20 or _quiet_count % (NOISE_WINDOWS / 10) != 0:
		return
	var sorted: PackedFloat32Array = _quiet_levels.slice(0, mini(_quiet_count, NOISE_WINDOWS))
	sorted.sort()
	noise_db = sorted[int(NOISE_PERCENTILE * (sorted.size() - 1))]


func _count(started: int) -> void:
	var spent: int = Time.get_ticks_usec() - started
	analyses += 1
	analysis_usec_total += spent
	analysis_usec_max = maxi(analysis_usec_max, spent)


static func midi_of(hz: float) -> float:
	return 69.0 + 12.0 * log(hz / 440.0) / log(2.0)


static func hz_of(midi: float) -> float:
	return 440.0 * pow(2.0, (midi - 69.0) / 12.0)


const NAMES: Array[String] = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]


## "A4", "C#3": the nearest note's name.
static func note_name(midi: float) -> String:
	var n: int = roundi(midi)
	return "%s%d" % [NAMES[posmod(n, 12)], floori(n / 12.0) - 1]


## Semitones from `target` to `sung`, octave ignored: in -6..+6 (Rock Band scores a voice an
## octave off the record as right).
static func octave_free_distance(sung: float, target: float) -> float:
	return fposmod(sung - target + 6.0, 12.0) - 6.0
