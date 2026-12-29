class_name MicInput
extends Node
## The microphone, as pitch. An AudioStreamMicrophone plays into the "Mic" bus, which is muted (you
## never hear yourself back, so no feedback through the speakers) but still runs its effects: an
## AudioEffectCapture there holds what the mic heard, and every frame this drains it into a
## PitchTracker. Read `tracker`'s estimates (take_estimates) after this node's _process.
##
## Needs audio/driver/enable_input in project.godot; status says what is wrong when nothing arrives.
## The bus is defined in default_bus_layout.tres, because a bus added at runtime breaks the web
## build's audio (see Settings); _ensure_bus() only fills it in for a layout that lacks it.
##
## The microphone stream plays as a STREAM, never a web SAMPLE: a sample bypasses Godot's mixer in
## the browser, so the bus's capture would hear nothing.

const BUS := "Mic"
## Seconds of mic audio the capture holds between drains: a hitch shorter than this loses nothing.
const CAPTURE_SECONDS := 0.5
## This long of nothing but exact zeros is a dead microphone (silent()): muted, switched off, or refused.
## A live one always hears a little of the room, even through a headset's noise gate.
const SILENT_SECONDS := 3.0

var tracker: PitchTracker
## What the mic is doing, in plain words, for the test screen.
var status: String = "Not started."
## Frames received in the last full second (equals the mix rate while the mic is flowing).
var frames_per_second: int = 0
var listening: bool = false

var _player: AudioStreamPlayer
var _capture: AudioEffectCapture
var _source: String = "the microphone"
## When a frame that was not digital silence last arrived (0: never).
var _last_sound_usec: int = 0
## Frames of digital silence since then.
var _zero_frames: int = 0
## The browser's microphone permission (_ask_browser_permission); "" on desktop.
var _permission: String = ""
var _started_usec: int = 0
var _second_start_usec: int = 0
var _frames_this_second: int = 0
var _total_frames: int = 0


func start() -> bool:
	if not bool(ProjectSettings.get_setting("audio/driver/enable_input", false)):
		status = "Microphone input is off in project.godot (audio/driver/enable_input)."
		return false
	listen_to_bus("the microphone")
	_player = AudioStreamPlayer.new()
	_player.stream = AudioStreamMicrophone.new()
	_player.bus = BUS
	_player.playback_type = AudioServer.PLAYBACK_TYPE_STREAM
	add_child(_player)
	_player.play()
	return true


## Starts draining the Mic bus's capture into a fresh tracker, whatever plays into the bus (the
## microphone from start(), or a recording for a test). `source` names it in status.
func listen_to_bus(source: String) -> void:
	_source = source
	var index: int = _ensure_bus()
	_capture = AudioServer.get_bus_effect(index, 0) as AudioEffectCapture
	_capture.clear_buffer()
	tracker = PitchTracker.new(AudioServer.get_mix_rate())
	listening = true
	_total_frames = 0
	_last_sound_usec = 0
	_zero_frames = 0
	_started_usec = Time.get_ticks_usec()
	_second_start_usec = _started_usec
	status = "Waiting for %s..." % _source


func stop() -> void:
	listening = false
	if _player:
		_player.stop()
		_player.queue_free()
		_player = null
	status = "Stopped."


## Switches to the next input device the system lists, and starts listening again on it.
func next_device() -> String:
	var devices: PackedStringArray = AudioServer.get_input_device_list()
	if devices.is_empty():
		return AudioServer.input_device
	var at: int = devices.find(AudioServer.input_device)
	AudioServer.input_device = devices[(at + 1) % devices.size()]
	if _capture:
		_capture.clear_buffer()
	return AudioServer.input_device


func _process(_delta: float) -> void:
	if not listening or _capture == null:
		return
	var available: int = _capture.get_frames_available()
	if available > 0:
		take(_capture.get_buffer(available))
	var now: int = Time.get_ticks_usec()
	if now - _second_start_usec >= 1000000:
		frames_per_second = _frames_this_second
		_frames_this_second = 0
		_second_start_usec = now
		_ask_browser_permission()
	if _permission == "denied":
		status = "The browser refused the microphone: allow it for this page (the icon in the address bar), then reload."
	elif _permission == "prompt" and _last_sound_usec == 0:
		status = "Waiting for you to allow the microphone (the browser is asking)."
	elif _total_frames == 0 or (_last_sound_usec == 0 and now - _started_usec > 2000000):
		if now - _started_usec > 1500000:
			status = "Only silence is arriving from %s. Allowed? Muted? Plugged in? (D: next device)" % _source
	elif _last_sound_usec > 0 and now - _last_sound_usec > 3000000:
		status = "Only silence from %s for %d s: muted?" % [_source, (now - _last_sound_usec) / 1000000]
	else:
		status = "Listening to %s." % _source


## Hears `frames`, as the capture hands them over.
func take(frames: PackedVector2Array) -> void:
	tracker.push(frames)
	_frames_this_second += frames.size()
	_total_frames += frames.size()
	# A muted, refused or missing microphone still plays: Godot hands over exact zeros.
	for f: Vector2 in frames:
		if f.x != 0.0 or f.y != 0.0:
			_last_sound_usec = Time.get_ticks_usec()
			_zero_frames = 0
			return
	_zero_frames += frames.size()


## True when the microphone is sending nothing at all (SILENT_SECONDS).
func silent() -> bool:
	if not listening:
		return true
	if _total_frames == 0:
		return Time.get_ticks_usec() - _started_usec > int(SILENT_SECONDS * 1e6)
	return _zero_frames >= int(SILENT_SECONDS * tracker.input_rate)


## True once the microphone has sent any sound at all since it started.
func ever_heard() -> bool:
	return _last_sound_usec > 0


## True in a browser page that can never have the microphone, whatever the player allows: the game sits in
## another site's frame, and that page doesn't pass the microphone on (WASD Engine's player, checked
## 2026-12-27: its frame allows autoplay, gamepad and so on, not "microphone"). Chrome and Edge say
## outright; where the browser can't tell, a frame on another site is taken as blocked, the default.
static func blocked() -> bool:
	if not OS.has_feature("web") or not ClassDB.class_exists("JavaScriptBridge"):
		return false
	return bool(JavaScriptBridge.eval("""(function () {
		var policy = document.permissionsPolicy || document.featurePolicy;
		if (policy && policy.allowsFeature) return !policy.allowsFeature('microphone');
		try { return window.top.location.origin !== window.location.origin; } catch (e) { return true; }
	})()""", true))


## In a browser, what it says about the microphone permission: "granted", "denied", "prompt", or ""
## when it can't tell. Asked once a second; the answer lands in a page global a moment later.
func _ask_browser_permission() -> void:
	if not OS.has_feature("web") or not ClassDB.class_exists("JavaScriptBridge"):
		return
	_permission = str(JavaScriptBridge.eval("window.__shMicPermission || ''", true))
	JavaScriptBridge.eval("""(function () {
		if (!navigator.permissions || !navigator.permissions.query) return;
		navigator.permissions.query({name: 'microphone'}).then(
			function (p) { window.__shMicPermission = p.state; }, function () {});
	})()""", true)


static func _ensure_bus() -> int:
	var index: int = AudioServer.get_bus_index(BUS)
	if index < 0:
		AudioServer.add_bus()
		index = AudioServer.bus_count - 1
		AudioServer.set_bus_name(index, BUS)
		AudioServer.set_bus_send(index, "Master")
		AudioServer.set_bus_mute(index, true)
	if AudioServer.get_bus_effect_count(index) == 0 or not AudioServer.get_bus_effect(index, 0) is AudioEffectCapture:
		var capture := AudioEffectCapture.new()
		capture.buffer_length = CAPTURE_SECONDS
		AudioServer.add_bus_effect(index, capture, 0)
	return index
