class_name Settings
extends RefCounted
## The player's options: what they are, their defaults, and how each is applied.
##
## Values live in SaveData.settings (save.json). apply() pushes them into the
## places that read them: the audio buses, Highway's note speed and letters,
## the window mode, and the `motion` flag the world and camera check.
##
## "volume" is the overall level, on the Master bus (2026-12-08, Evan: "volume adjustor"): a row in
## Settings, and − / + on any screen, a run or a battle included (main.gd, VolumeHud), since a race has
## no pause to reach Settings from. "unlock_all" opens every region and song for single player; main.gd
## reads it (_unlock_all) and a battle never looks at it.
##
## Audio buses, defined in res://default_bus_layout.tres (Godot loads it at startup):
##   Music    the song stems and the region's ambience
##   Stems    the two song stems only, feeding Music; it carries the pitch
##            correction a slowed-down practice run needs (see set_practice_speed)
##   Effects  clicks, hits and other sound effects
## They used to be made here at runtime with AudioServer.add_bus(), which silenced the web build
## (WASD Engine release, 2026-11-12): the browser side of Godot's web audio files a bus added at
## runtime at the wrong index, so the sends below wired Master into a loop with no way out to the
## speakers. ensure_buses() now only fills in a bus the layout lacks, for tests that run without it.

const DEFAULTS := {"volume": 1.0, "music": 0.8, "effects": 0.8, "note_speed": 1, "letters": true, "motion": true,
	"fullscreen": false, "graphics": true, "unlock_all": false, "sing": false}
## The keys that turn the overall volume down and up, everywhere (is_volume_key, volume_step).
const VOLUME_DOWN_KEYS: Array[Key] = [KEY_MINUS, KEY_KP_SUBTRACT]
const VOLUME_UP_KEYS: Array[Key] = [KEY_EQUAL, KEY_KP_ADD]
## Name, and the seconds a note is in view before it lands.
const NOTE_SPEEDS: Array = [["Relaxed", 3.8], ["Normal", 3.0], ["Fast", 2.4], ["Faster", 1.9]]
const BUS_MUSIC := "Music"
const BUS_STEMS := "Stems"
const BUS_EFFECTS := "Effects"

## Beat flashes, the combo's rush of speed and the camera's movement. Off for anyone
## who finds a moving, pulsing screen hard to read notes on.
static var motion: bool = true
## Shadows, ambient occlusion, bounce light, reflections, volumetric haze and weathered props
## (ThemeWorld._heavy_rendering and _weather_props). Off for a machine that can't hold the frame
## rate: a dropped frame costs timing, which matters more here than looks.
static var high_graphics: bool = true
## --muted (test runs): Master stays silent whatever "volume" says.
static var force_mute: bool = false


static func ensure_buses() -> void:
	for bus: String in [BUS_MUSIC, BUS_STEMS, BUS_EFFECTS]:
		if AudioServer.get_bus_index(bus) < 0:
			AudioServer.add_bus()
			var index: int = AudioServer.bus_count - 1
			AudioServer.set_bus_name(index, bus)
			AudioServer.set_bus_send(index, BUS_MUSIC if bus == BUS_STEMS else "Master")
	if AudioServer.get_bus_effect_count(AudioServer.get_bus_index(BUS_STEMS)) == 0:
		var shift := AudioEffectPitchShift.new()
		AudioServer.add_bus_effect(AudioServer.get_bus_index(BUS_STEMS), shift)
		AudioServer.set_bus_effect_enabled(AudioServer.get_bus_index(BUS_STEMS), 0, false)


static func value(settings: Dictionary, key: String) -> Variant:
	return settings.get(key, DEFAULTS[key])


static func apply(settings: Dictionary) -> void:
	ensure_buses()
	apply_volume(settings)
	_set_volume(BUS_MUSIC, float(value(settings, "music")))
	_set_volume(BUS_EFFECTS, float(value(settings, "effects")))
	var speed: int = clampi(int(value(settings, "note_speed")), 0, NOTE_SPEEDS.size() - 1)
	Highway.lookahead = float(NOTE_SPEEDS[speed][1])
	Highway.show_letters = bool(value(settings, "letters"))
	motion = bool(value(settings, "motion"))
	high_graphics = bool(value(settings, "graphics"))
	# Headless runs and embedded windows have no window mode to change.
	if DisplayServer.get_name() != "headless":
		var want: int = DisplayServer.WINDOW_MODE_FULLSCREEN if bool(value(settings, "fullscreen")) else DisplayServer.WINDOW_MODE_WINDOWED
		if DisplayServer.window_get_mode() != want and (want == DisplayServer.WINDOW_MODE_FULLSCREEN
				or DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_FULLSCREEN):
			DisplayServer.window_set_mode(want)


## Just the overall level, for − / + in the middle of a run (apply() also touches the window).
static func apply_volume(settings: Dictionary) -> void:
	_set_volume("Master", float(value(settings, "volume")))
	if force_mute:
		AudioServer.set_bus_mute(0, true)


## -1 for a volume-down key, 1 for volume up, 0 for any other key.
static func volume_step(code: Key) -> int:
	if VOLUME_DOWN_KEYS.has(code):
		return -1
	return 1 if VOLUME_UP_KEYS.has(code) else 0


## A practice run plays the stems slower by lowering their pitch scale, which also
## drops the pitch; this shifts it back up by the same ratio so the song stays in key.
static func set_practice_speed(speed: float) -> void:
	ensure_buses()
	var bus: int = AudioServer.get_bus_index(BUS_STEMS)
	var slowed: bool = speed < 0.999
	AudioServer.set_bus_effect_enabled(bus, 0, slowed)
	if slowed:
		(AudioServer.get_bus_effect(bus, 0) as AudioEffectPitchShift).pitch_scale = 1.0 / speed


static func _set_volume(bus: String, level: float) -> void:
	var index: int = AudioServer.get_bus_index(bus)
	AudioServer.set_bus_mute(index, level <= 0.001)
	AudioServer.set_bus_volume_db(index, linear_to_db(clampf(level, 0.001, 1.0)))
