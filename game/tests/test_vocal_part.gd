extends SceneTree
## What the singing lane is told when the microphone is dead, quiet or sung into (VocalPart.trouble, heard,
## hitting), fed as the capture feeds it. Every vocal chart is git-ignored, so this makes its own.
##   tools/godot.sh --headless -s res://tests/test_vocal_part.gd

const RATE := 48000
const FRAME := 1.0 / 60.0

var _checks: int = 0
var _failures: int = 0


func _init() -> void:
	# Ten seconds of A3, a note a second.
	var phrases: Array = []
	for i: int in 5:
		var notes: Array = []
		for k: int in 2:
			notes.append({"t": 1.0 + i * 2.0 + k, "d": 0.9, "p": 57, "w": "la"})
		phrases.append({"t": 1.0 + i * 2.0, "e": 2.95 + i * 2.0, "notes": notes})
	var data := {"id": "test", "bpm": 120.0, "beat_offset": 0.0, "phrases": phrases}

	var dead: VocalPart = _run(data, func(_t: float) -> float: return 0.0, 3.5)
	_check(dead.trouble() == "MIC IS SILENT", "a dead mic is called silent")
	_check(not dead.heard() and dead.hitting_until == -INF, "and nothing lights up for it")
	_check(dead.mic_report().contains("silent=100%"), "the log says it sent nothing: " + dead.mic_report())

	var room := func(_t: float) -> float: return randf_range(-0.0004, 0.0004)
	var quiet: VocalPart = _run(data, room, 3.0)
	_check(quiet.trouble() == "", "two notes unsung is no trouble yet")
	quiet = _run(data, room, 7.0)
	_check(quiet.trouble() == "CAN'T HEAR YOU", "a live mic nobody sings into says it can't hear you")

	var sing := func(t: float) -> float: return 0.2 * sin(TAU * 220.0 * t)
	var sung: VocalPart = _run(data, sing, 7.0)
	_check(sung.trouble() == "" and sung.heard(), "a voice clears it")
	_check(sung.hitting_until > 6.0, "and lands on the notes")
	_check(sung.mic_report().contains("silent=0%"), "the log says it was heard: " + sung.mic_report())

	# Muted halfway, then back.
	var muted: VocalPart = _run(data, func(t: float) -> float: return sing.call(t) if t < 3.0 else 0.0, 7.0)
	_check(muted.trouble() == "MIC IS SILENT", "a mic muted mid-song is called silent")
	_feed(muted, sing, 7.0, 7.6)
	_check(muted.trouble() == "" and muted.heard(), "and it clears once the voice is back")

	print("Vocal part: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures else 0)


func _run(data: Dictionary, sound: Callable, until: float) -> VocalPart:
	var part := VocalPart.new()
	part.mic = MicInput.new()
	part.mic.tracker = PitchTracker.new(RATE)
	part.mic.listening = true
	part.reset(VocalChart.from_dict(data.duplicate(true)), "normal")
	_feed(part, sound, 0.0, until)
	return part


func _feed(part: VocalPart, sound: Callable, from: float, until: float) -> void:
	var t: float = from
	while t < until:
		var frames := PackedVector2Array()
		for i: int in int(RATE * FRAME):
			var x: float = sound.call(t + float(i) / RATE)
			frames.append(Vector2(x, x))
		part.mic.take(frames)
		t += FRAME
		part.update(t)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
	print(("ok    " if ok else "FAIL  ") + what)
