extends SceneTree
## Headless tests for PitchTracker on synthetic voices: pure tones, harmonic-rich tones, a missing
## fundamental, vibrato, noise and silence, at both common input rates; plus the note helpers.
## Run: godot --headless --path game -s res://tests/test_pitch_tracker.gd

var _failures: int = 0
var _checks: int = 0


func _init() -> void:
	test_helpers()
	for rate: float in [44100.0, 48000.0]:
		test_pure_tones(rate)
		test_harmonic_tones(rate)
	test_missing_fundamental()
	test_vibrato()
	test_silence_and_noise()
	test_tone_in_noise()
	test_onset_time()
	test_long_note_is_not_gated()
	test_cost()
	print("%d checks, %d failures" % [_checks, _failures])
	if _failures == 0:
		print("ALL PASS")
	quit(1 if _failures > 0 else 0)


func check(condition: bool, label: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("FAIL: ", label)


## A samples from `partials` ([harmonic number, amplitude] pairs) at `hz`, `seconds` long.
func tone(hz: float, seconds: float, rate: float, partials: Array = [[1, 0.5]], vibrato_cents: float = 0.0,
		vibrato_hz: float = 5.5) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(int(seconds * rate))
	var phase: float = 0.0
	for i: int in out.size():
		var t: float = i / rate
		var f: float = hz * pow(2.0, vibrato_cents * sin(TAU * vibrato_hz * t) / 1200.0)
		phase += TAU * f / rate
		var s: float = 0.0
		for p: Array in partials:
			if f * float(p[0]) < rate * 0.45:
				s += float(p[1]) * sin(phase * float(p[0]))
		out[i] = s
	return out


func noise(seconds: float, rate: float, amplitude: float, seed: int = 7) -> PackedFloat32Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var out := PackedFloat32Array()
	out.resize(int(seconds * rate))
	for i: int in out.size():
		out[i] = rng.randfn(0.0, amplitude)
	return out


## Feeds `samples` in capture-sized chunks and returns the estimates after `skip` seconds.
func run(samples: PackedFloat32Array, rate: float, skip: float = 0.1) -> Array:
	var tracker := PitchTracker.new(rate)
	var out: Array = []
	var i: int = 0
	while i < samples.size():
		tracker.push_mono(samples.slice(i, mini(i + 1024, samples.size())))
		i += 1024
		for e: PitchTracker.Estimate in tracker.take_estimates():
			if e.t >= skip:
				out.append(e)
	return out


## [voiced fraction, median |cents error| of voiced, fraction of voiced within 50 cents].
func score(estimates: Array, hz: float) -> Array:
	var errors: Array[float] = []
	for e: PitchTracker.Estimate in estimates:
		if e.voiced:
			errors.append(absf(1200.0 * log(e.hz / hz) / log(2.0)))
	if errors.is_empty():
		return [0.0, INF, 0.0]
	errors.sort()
	var close: int = errors.filter(func(c: float) -> bool: return c < 50.0).size()
	return [float(errors.size()) / estimates.size(), errors[errors.size() / 2], float(close) / errors.size()]


func test_helpers() -> void:
	check(is_equal_approx(PitchTracker.midi_of(440.0), 69.0), "A4 is MIDI 69")
	check(is_equal_approx(PitchTracker.hz_of(60.0), 261.6255653), "C4 is 261.63 Hz")
	check(PitchTracker.note_name(60.2) == "C4", "60.2 names C4")
	check(PitchTracker.note_name(61.0) == "C#4", "61 names C#4")
	check(PitchTracker.note_name(47.6) == "C3", "47.6 rounds up to C3")
	check(is_equal_approx(PitchTracker.octave_free_distance(57.0, 69.0), 0.0), "an octave down is no distance")
	check(is_equal_approx(PitchTracker.octave_free_distance(82.0, 69.0), 1.0), "an octave and a semitone up is +1")
	check(is_equal_approx(PitchTracker.octave_free_distance(56.0, 69.0), -1.0), "an octave and a semitone down is -1")
	check(is_equal_approx(PitchTracker.octave_free_distance(63.5, 69.0), -5.5), "five and a half down is -5.5")


func test_pure_tones(rate: float) -> void:
	for hz: float in [82.41, 110.0, 196.0, 261.63, 440.0, 659.26, 987.77]:
		var s: Array = score(run(tone(hz, 1.0, rate), rate), hz)
		check(s[0] > 0.95, "%.0f Hz sine at %d: voiced %.2f" % [hz, rate, s[0]])
		check(s[1] < 10.0, "%.0f Hz sine at %d: median error %.1f cents" % [hz, rate, s[1]])
		check(s[2] > 0.99, "%.0f Hz sine at %d: %.2f within 50 cents" % [hz, rate, s[2]])


func test_harmonic_tones(rate: float) -> void:
	# A sawtooth-like voice: ten harmonics falling as 1/n.
	var partials: Array = []
	for n: int in range(1, 11):
		partials.append([n, 0.3 / n])
	for hz: float in [98.0, 146.83, 220.0, 329.63, 523.25]:
		var s: Array = score(run(tone(hz, 1.0, rate, partials), rate), hz)
		check(s[0] > 0.95, "%.0f Hz harmonic tone at %d: voiced %.2f" % [hz, rate, s[0]])
		check(s[1] < 10.0, "%.0f Hz harmonic tone at %d: median error %.1f cents" % [hz, rate, s[1]])
		check(s[2] > 0.97, "%.0f Hz harmonic tone at %d: %.2f within 50 cents" % [hz, rate, s[2]])


func test_missing_fundamental() -> void:
	# Harmonics 2-6 only: the ear (and YIN) still hears 130.81 Hz.
	var partials: Array = [[2, 0.2], [3, 0.2], [4, 0.15], [5, 0.1], [6, 0.08]]
	var s: Array = score(run(tone(130.81, 1.0, 44100.0, partials), 44100.0), 130.81)
	check(s[0] > 0.9, "missing fundamental: voiced %.2f" % s[0])
	check(s[2] > 0.9, "missing fundamental: %.2f within 50 cents of C3" % s[2])


func test_vibrato() -> void:
	var estimates: Array = run(tone(220.0, 2.0, 44100.0, [[1, 0.4], [2, 0.15], [3, 0.08]], 40.0), 44100.0)
	var s: Array = score(estimates, 220.0)
	check(s[0] > 0.95, "vibrato: voiced %.2f" % s[0])
	check(s[2] > 0.99, "vibrato of ±40 cents stays within 50 cents (%.2f)" % s[2])
	var total: float = 0.0
	var count: int = 0
	for e: PitchTracker.Estimate in estimates:
		if e.voiced:
			total += e.midi
			count += 1
	var mean: float = total / maxi(1, count)
	check(absf(mean - 57.0) < 0.1, "vibrato centres on A3 (%.2f)" % mean)


func test_silence_and_noise() -> void:
	var silent := PackedFloat32Array()
	silent.resize(44100)
	var quiet: Array = run(silent, 44100.0)
	check(quiet.filter(func(e: PitchTracker.Estimate) -> bool: return e.voiced).is_empty(), "silence is never voiced")
	var hiss: Array = run(noise(2.0, 44100.0, 0.1), 44100.0)
	var voiced: float = hiss.filter(func(e: PitchTracker.Estimate) -> bool: return e.voiced).size() / float(hiss.size())
	check(voiced < 0.05, "white noise is rarely voiced (%.3f)" % voiced)


func test_tone_in_noise() -> void:
	# A tone about 10 dB over the hiss.
	var samples: PackedFloat32Array = tone(440.0, 1.5, 44100.0, [[1, 0.3], [2, 0.1]])
	var hiss: PackedFloat32Array = noise(1.5, 44100.0, 0.07)
	for i: int in samples.size():
		samples[i] += hiss[i]
	var s: Array = score(run(samples, 44100.0), 440.0)
	check(s[0] > 0.85, "tone in noise: voiced %.2f" % s[0])
	check(s[1] < 15.0, "tone in noise: median error %.1f cents" % s[1])
	check(s[2] > 0.97, "tone in noise: %.2f within 50 cents" % s[2])


func test_onset_time() -> void:
	# One second of silence, then a note: the first voiced estimate is stamped close to 1.0 s.
	var samples := PackedFloat32Array()
	samples.resize(44100)
	samples.append_array(tone(261.63, 1.0, 44100.0, [[1, 0.4], [2, 0.1]]))
	var first: float = -1.0
	for e: PitchTracker.Estimate in run(samples, 44100.0, 0.0):
		if e.voiced:
			first = e.t
			break
	check(first > 0.99 and first < 1.03, "a note starting at 1.000 s is first heard at %.3f s" % first)


func test_long_note_is_not_gated() -> void:
	# Eight seconds of a room at -46 dBFS, then a breath of it, then a note held for eight seconds:
	# the floor settles on the room, so the gate sits just above it, and the held note never
	# becomes the floor.
	var room: PackedFloat32Array = noise(8.0, 44100.0, 0.005)
	var samples: PackedFloat32Array = room.duplicate()
	samples.append_array(tone(196.0, 8.0, 44100.0, [[1, 0.3], [2, 0.1]]))
	var estimates: Array = run(samples, 44100.0, 8.1)
	var s: Array = score(estimates, 196.0)
	check(s[0] > 0.97, "a note held for 8 s stays voiced (%.2f)" % s[0])
	# White noise at -46 dBFS keeps about a ninth of its power through the 60-2500 Hz band: -56 dB.
	var tracker := PitchTracker.new(44100.0)
	tracker.push_mono(room)
	check(tracker.noise_db > -60.0 and tracker.noise_db < -52.0, "the floor is the room's level (%.1f dB)" % tracker.noise_db)
	# A loud room (a band leaking from speakers, -26 dB after the band-pass): the gate rises over it,
	# and a note well over it still sings through for all eight seconds.
	var loud: PackedFloat32Array = noise(8.0, 44100.0, 0.5)
	var sung: PackedFloat32Array = tone(196.0, 8.0, 44100.0, [[1, 0.6], [2, 0.2]])
	var hiss: PackedFloat32Array = noise(8.0, 44100.0, 0.5, 11)
	for i: int in sung.size():
		sung[i] += hiss[i]
	loud.append_array(sung)
	var through: Array = run(loud, 44100.0, 8.1)
	var s2: Array = score(through, 196.0)
	check(s2[0] > 0.9, "a note over a loud room stays voiced (%.2f)" % s2[0])
	var gate_check := PitchTracker.new(44100.0)
	gate_check.push_mono(noise(8.0, 44100.0, 0.5))
	check(gate_check.gate_db() > -30.0, "a loud room lifts the gate (%.1f dB)" % gate_check.gate_db())


func test_cost() -> void:
	var partials: Array = [[1, 0.3], [2, 0.15], [3, 0.1]]
	var tracker := PitchTracker.new(48000.0)
	var samples: PackedFloat32Array = tone(196.0, 3.0, 48000.0, partials)
	var started: int = Time.get_ticks_usec()
	tracker.push_mono(samples)
	var spent: float = (Time.get_ticks_usec() - started) / 1000.0
	var per: float = tracker.analysis_usec_total / 1000.0 / maxi(1, tracker.analyses)
	print("COST 3 s of 48 kHz input: %.1f ms total (%.1f%% of real time), %d analyses, %.2f ms each, max %.2f ms"
			% [spent, spent / 30.0, tracker.analyses, per, tracker.analysis_usec_max / 1000.0])
	check(spent < 600.0, "three seconds of input analyse in under 0.6 s (%.0f ms)" % spent)
