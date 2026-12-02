class_name RivalHighway
extends TextureRect
## One rival's highway in miniature, in their battle panel (RivalBar): a real Highway (notes in the
## fingers' colours, glow, keycaps, hit bursts) in a small 3D view of its own with nothing else in it,
## playing the race's chart at the race's moment, with that rival's hits and misses on it (Evan,
## 2026-11-23: "make the multiplayer a bit more visual ... glow and caps but highway alone is fine").
##
## The replay itself (which notes their reports hit, misses, wrong keys) is RivalReplay, shared with the
## full-screen view you watch after running out of gas (BattleSpectate). This runs it DELAY behind the
## race, so a rival's report has arrived before its notes land here.
##
## Cost, measured on the web renderer (2026-11-23): three rival roads drawn every frame took a native
## run from 224 to 161 fps (about 1.7 ms a frame, ~80 draw calls each). So each draws every other
## frame (30 a second at 60), spread so the rivals' roads split between the two frames, and a road that has stopped
## (out of gas, finished, gone) draws no more. No scenery, shadows or fog; as big as the panel.

## Seconds the view runs behind the race, so a rival's report has arrived before its notes land here.
const DELAY := 0.35
## The camera: near the line your own looks down, aimed about 26 degrees down so the keycaps sit along the
## bottom edge, but pulled back 1.6 times with a narrower lens (KEEP_WIDTH, 42 degrees across: the
## keyboard and its glowing edges span the panel). The longer lens flattens the road, so notes far up it are not
## specks (graphics review, 2026-11-23); about 1.3 s of notes show above the keys.
## (A little higher than that line, so the keycaps' tops catch the light: graphics review 2.)
const CAMERA_POSITION := Vector3(0.0, 15.6, 23.6)
const CAMERA_TARGET := Vector3(0.0, 0.7, -3.2)
const FOV := 42.0
## Night behind the road. Linear light: through the filmic tone map a "dark" 0.02/0.05 came out a
## bright navy across the whole panel.
const BACKGROUND := Color(0.003, 0.003, 0.008)

var _viewport: SubViewport
var _highway: Highway
var _chart: Chart
var _camera: Camera3D
var _replay: RivalReplay
var _frozen: bool = false
## Which frames this road draws on (every other frame, staggered across rivals: stagger()).
var _phase: int = 0


func setup(chart_path: String, level: String) -> void:
	expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	stretch_mode = TextureRect.STRETCH_SCALE
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_chart = Chart.load_file(chart_path, level)
	_viewport = SubViewport.new()
	_viewport.own_world_3d = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	_viewport.size = Vector2i(288, 100)
	add_child(_viewport)
	# The regions' look without their scenery: their glow (ThemeWorld.make_environment), on night.
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = BACKGROUND
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.3, 0.38, 0.62)
	env.ambient_light_energy = 0.6
	env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	# A touch brighter than the roads, so a few notes read in a panel a couple of hundred pixels wide.
	env.tonemap_exposure = 1.2
	env.glow_enabled = true
	# Less than the roads' glow (0.85): in a strip along the top of your screen it outshone your own
	# notes at full strength, and at half the notes went dim (graphics reviews 1 and 2).
	env.glow_intensity = 0.6
	env.glow_bloom = 0.04
	env.glow_hdr_threshold = 1.0
	var world := WorldEnvironment.new()
	world.environment = env
	_viewport.add_child(world)
	var light := DirectionalLight3D.new()
	light.light_color = Color(0.78, 0.84, 1.0)
	light.light_energy = 0.8
	light.rotation_degrees = Vector3(-50, 18, 0)
	_viewport.add_child(light)
	_highway = Highway.new()
	_highway.letters = false
	_viewport.add_child(_highway)
	_highway.setup(_chart)
	_replay = RivalReplay.new(_chart, _highway)
	# The road's edges glow in the region's colour, as the regions' own roads do: without them a
	# miniature read as a grid on black rather than a road (graphics review 2).
	var edge := StandardMaterial3D.new()
	edge.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	edge.albedo_color = Ui.ACCENT
	edge.emission_enabled = true
	edge.emission = Ui.ACCENT
	edge.emission_energy_multiplier = 1.4
	for side: float in [-1.0, 1.0]:
		var strip := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(0.18, 0.05, Highway.LENGTH + 4.0)
		strip.mesh = box
		strip.material_override = edge
		strip.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		strip.position = Vector3(side * (Highway.half_width() + 0.35), 0.03, -(Highway.LENGTH + 4.0) * 0.5 + 2.5)
		_viewport.add_child(strip)
	_camera = Camera3D.new()
	_camera.fov = FOV
	# The road's width is what has to fit: a wide, short panel crops top and bottom, not the sides.
	_camera.keep_aspect = Camera3D.KEEP_WIDTH
	_viewport.add_child(_camera)
	_camera.look_at_from_position(CAMERA_POSITION, CAMERA_TARGET)
	_camera.current = true
	texture = _viewport.get_texture()
	resized.connect(_fit)
	_fit()


## The 3D view at the panel's size in real screen pixels, so it is sharp at any window size.
func _fit() -> void:
	if _viewport == null or not is_inside_tree():
		return
	var shown: Vector2 = get_viewport_rect().size
	var scale_to_screen: float = float(get_window().size.x) / maxf(shown.x, 1.0)
	var pixels := Vector2i(maxi(int(size.x * scale_to_screen), 16), maxi(int(size.y * scale_to_screen), 16))
	if _viewport.size != pixels:
		_viewport.size = pixels


func _notification(what: int) -> void:
	if what == NOTIFICATION_ENTER_TREE:
		_fit.call_deferred()


## A report from this rival arrived at race time `race_now`: the lanes hit and missed since their
## last one, and their running count of hits.
func report(hit_lanes: int, miss_lanes: int, hits_total: int, race_now: float) -> void:
	if _replay == null or _frozen:
		return
	_replay.report(hit_lanes, miss_lanes, hits_total, race_now)


## Draws on frames of this parity, so rival roads take turns (0 or 1).
func stagger(phase: int) -> void:
	_phase = phase % 2


## The rival is out of gas, finished or gone: the road stops where it is and draws no more.
func freeze() -> void:
	if _frozen:
		return
	_frozen = true
	if _viewport:
		_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE


## Every frame, with the race's song time.
func advance(race_now: float, delta: float) -> void:
	if _replay == null or _frozen:
		return
	_replay.advance(race_now - DELAY, delta)
	# Every other frame: the notes still move smoothly at 30 a second in a thumbnail.
	var draw_now: bool = Engine.get_frames_drawn() % 2 == _phase
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE if draw_now else SubViewport.UPDATE_DISABLED
