extends SceneTree
## Runs a recording through PitchTracker exactly as the microphone would feed it (1024-sample
## chunks at the recording's rate) and writes every estimate to a CSV, for
## tools/vocal/check_tracker.py to compare against pyin.
## Input is raw mono float32 (little-endian), which the checker writes from any audio file.
## Run: godot --headless --path game -s res://tests/pitch_file.gd -- --raw=ABS.f32 --rate=44100 --out=ABS.csv


func _init() -> void:
	var options: Dictionary = {}
	for arg: String in OS.get_cmdline_user_args():
		var parts: PackedStringArray = arg.trim_prefix("--").split("=", true, 1)
		options[parts[0]] = parts[1] if parts.size() > 1 else ""
	if not options.has("raw") or not options.has("out"):
		print("usage: -- --raw=ABS.f32 --rate=44100 --out=ABS.csv")
		quit(2)
		return
	var bytes: PackedByteArray = FileAccess.get_file_as_bytes(str(options["raw"]))
	var samples: PackedFloat32Array = bytes.to_float32_array()
	var rate: float = float(options.get("rate", "44100"))
	var tracker := PitchTracker.new(rate)
	var out := FileAccess.open(str(options["out"]), FileAccess.WRITE)
	out.store_line("t,hz,midi,confidence,level_db,voiced")
	var started: int = Time.get_ticks_usec()
	var i: int = 0
	while i < samples.size():
		tracker.push_mono(samples.slice(i, mini(i + 1024, samples.size())))
		i += 1024
		for e: PitchTracker.Estimate in tracker.take_estimates():
			out.store_line("%.4f,%.3f,%.3f,%.3f,%.1f,%d" % [e.t, e.hz, e.midi, e.confidence, e.level_db, int(e.voiced)])
	out.close()
	var spent: float = (Time.get_ticks_usec() - started) / 1e6
	print("PITCH_FILE %.1f s of audio in %.2f s (%.1f%% of real time); %d analyses, %.2f ms each, max %.2f ms; floor %.1f dB"
			% [samples.size() / rate, spent, 100.0 * spent / (samples.size() / rate), tracker.analyses,
			tracker.analysis_usec_total / 1000.0 / maxi(1, tracker.analyses), tracker.analysis_usec_max / 1000.0,
			tracker.noise_db])
	quit(0)
