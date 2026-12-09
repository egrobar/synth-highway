class_name ItemEffects
extends Node
## What battle items do to your own run (BattleItems), and the feed of who sent what.
##
## Attacks a rival sends you, each for its seconds (BattleItems.ITEMS):
##   Paint Bomb  your notes wear the wrong fingers' colours (Highway.paint); the keys keep theirs.
##   Earthquake  the camera bumps and shakes (Stage.quake).
##   Disco Ball  a mirror ball hangs over the road, coloured spots sweeping across it.
##   Fog Bank    a fog wall comes down the road: notes appear out of it late (Highway.fog_depth).
##   Turbo       notes travel twice as fast: the same timing, half the warning (Highway.speed_scale).
##   Blackout    the lights go out: everything dims to a faint glow (an overlay under the HUD).
##   Wobble      the road sways and rolls like a ship (Stage.wobble).
##   Gas Leak    a third of your gas, at once; never below 10%, so it can't end your run by itself.
##   Rollercoaster  the note track rises into hills riding toward you: notes dip out of sight behind a
##               crest and pop over it; flat near the keys (Highway.hills).
##   Pinball     notes bounce off the road's sides and are back in their lane over a second before the
##               line (Highway.pinball).
##   Yo-Yo       the road surges and stalls, the gaps between notes stretching and squashing; every note
##               still lands on its beat (Highway.start_warp).
##   Hailstorm   extra notes on the beat between yours: hit them or lose the combo (ItemNotes, Judge.extras).
##   Minefield   mines roll down the lanes beside the tune: press a mine's key as it crosses and it costs
##               gas and the combo (ItemNotes).
##   Laser Show, Fireworks, Confetti  shows, like the Disco Ball: lasers sweep across the road from the
##               far end, fireworks burst over it, confetti drifts down in front of it.
## There are no boosts since 2026-12-09 (Evan: Shield "lame", "buffs just arent that fun").
## An attack that lands also announces itself (announce): its icon and name punch in across the
## middle of the screen with who sent it, and the screen's edges flash, so a hit is felt the moment it
## arrives rather than noticed a second later (Evan, 2026-12-02: "items can be more impactful").
## A spectator's view (BattleSpectate) uses this with no judge: only what shows on the road.
## Speed and fog ease in and out, so notes never jump. Every material is warmed at setup, so the first
## disco ball or fog wall of a web race doesn't stall a frame (ShaderWarmup).
##
## The feed, top right under your place: "JO → EARTHQUAKE" for what you're hit with, what you send
## and what goes between the others, each for a few seconds.

## Notes show this far up the road in a Fog Bank (Highway.LENGTH is 46: about a second's warning).
## (15 until 2026-12-02; 11 is about two thirds of a second's warning, a real squint.)
const FOG_DEPTH := 11.0
const EASE := 0.6
## How long the road-moving items take to come in and go: hills that rose in 0.6 s jerked the notes up.
const COASTER_EASE := 1.2
const PINBALL_EASE := 0.8
const FEED_SECONDS := 3.2
const FEED_MAX := 3

var _stage: Stage
var _highway: Highway
var _judge: Judge
var _hud: CanvasLayer
## id -> seconds left, for what is running on this road.
var _left: Dictionary = {}
## id -> seconds it has run so far (_strength() eases in from it; landing again does not reset it).
var _ran: Dictionary = {}
var _effects_root: Node3D
var _disco: Node3D
var _disco_ball: MeshInstance3D
## Coloured pools of light the mirror ball throws, sweeping the road: additive discs lying on it
## (cheaper than spot lights, and they read on the web renderer, where spots barely showed).
var _disco_pools: Array[MeshInstance3D] = []
## The fog: three soft layers a few metres apart, so it has depth rather than reading as one wall.
var _fog_layers: Array[MeshInstance3D] = []
var _fog_wall: MeshInstance3D
var _blackout: ColorRect
## The shows: laser beams (pivots at the far end), firework bursts (and the seconds to the next), confetti.
var _lasers: Node3D
var _laser_beams: Array[Node3D] = []
var _fireworks: Array[CPUParticles3D] = []
var _next_firework: float = 0.0
var _confetti: CPUParticles3D
var _overlay_layer: CanvasLayer
var _env: Environment
var _fog_density: float = 0.0
var _time: float = 0.0
var _rng := RandomNumberGenerator.new()
var _feed: Array[Control] = []
## The hit announcement on screen (announce), if any.
var _announce: Control


func setup(stage: Stage, highway: Highway, judge: Judge, hud: CanvasLayer) -> void:
	_stage = stage
	_highway = highway
	_judge = judge
	_hud = hud
	_rng.randomize()
	if stage.world:
		_env = stage.world.get("_world_env") as Environment
		if _env:
			_fog_density = _env.fog_density
	_effects_root = Node3D.new()
	stage.add_child(_effects_root)
	_build_disco()
	_build_fog_wall()
	_build_lasers()
	_build_fireworks()
	_build_confetti()
	# A Yo-Yo's slow swing squashes the road ahead: notes are made ready further out, hidden until they show.
	highway.spawn_margin = 1.0 / (1.0 - Highway.WARP_DEPTH)
	_overlay_layer = CanvasLayer.new()
	# Over the 3D world, under the HUD (layer 1): the Blackout dims the road, not your score.
	_overlay_layer.layer = 0
	add_child(_overlay_layer)
	_blackout = ColorRect.new()
	_blackout.color = Color(0.0, 0.0, 0.02, 0.0)
	_blackout.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_blackout.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay_layer.add_child(_blackout)
	if ThemeWorld.compatibility_renderer():
		var warm := ShaderWarmup.new()
		stage.add_child(warm)
		warm.prewarm(_effects_root)


func _exit_tree() -> void:
	if _effects_root and is_instance_valid(_effects_root):
		_effects_root.queue_free()
	# The feed and the announcement live on the HUD, which can outlive this (the spectator's view swaps
	# its ItemEffects when you switch rival): they go with it rather than stay on screen for good.
	for row: Control in _feed:
		if is_instance_valid(row):
			row.queue_free()
	_feed.clear()
	if _announce and is_instance_valid(_announce):
		_announce.queue_free()
	if _stage and is_instance_valid(_stage):
		_stage.calm()
	if _env:
		_env.fog_density = _fog_density


## An attack arrived. Always true since the Shield went (2026-12-09); main still reads it.
func receive(id: String) -> bool:
	apply(id)
	return true


## Starts an item's effect on this road.
func apply(id: String) -> void:
	var seconds: float = BattleItems.seconds(id)
	match id:
		"paint":
			_highway.paint = _scrambled()
		"quake":
			_stage.quake(seconds)
		"wobble":
			_stage.wobble(seconds)
		"disco":
			_disco.visible = true
		"leak":
			# A third of the tank (a quarter until 2026-12-02); still never below 10%.
			if _judge and _judge.fuel > 0.1:
				_judge.fuel = maxf(0.1, _judge.fuel - 0.34)
		"yoyo":
			_highway.start_warp(_highway.song_now(), seconds)
		"hail", "mines":
			# Only a racer's own road has a judge; a spectator's view shows the rest of the items.
			if _judge:
				# From just past the far end of the road as it is now (a Yo-Yo can have it slow): they roll in
				# like any note, starting now. Clear of the notes earlier items left on the road (ItemNotes).
				var from_t: float = _highway.first_unseen(_highway.song_now()) + 0.1
				var taken: Array[Chart.Note] = _judge.extras
				var added: Array[Chart.Note] = ItemNotes.hail(_highway.chart(), from_t, from_t + seconds, _rng, taken) \
					if id == "hail" else ItemNotes.mines(_highway.chart(), from_t, from_t + seconds, _rng, taken)
				_judge.add_extras(added)
				_highway.add_extras(added)
		"lasers":
			_lasers.visible = true
		"fireworks":
			_next_firework = 0.0
		"confetti":
			_confetti.emitting = true
	if seconds > 0.0:
		# The same item again while it runs only runs longer: it keeps how long it has run, so it does not
		# ease in again from nothing (hills flat for a frame, Pinball notes snapping home: review 2026-12-09).
		if not _left.has(id):
			_ran[id] = 0.0
		_left[id] = maxf(float(_left.get(id, 0.0)), seconds)


func is_running(id: String) -> bool:
	return _left.has(id)


## The line under the item slot for a boost you have running: none since the boosts went (2026-12-09).
func status() -> Array:
	return ["", Ui.WARM]


## Every lane's notes in a finger colour that isn't their own (5 is a pink no note has of its own:
## Highway.COLOR_PAINT_ODD). A painted sharp is one colour, not its two keys' (Highway._place).
func _scrambled() -> Dictionary:
	var map: Dictionary = {}
	for lane: int in KeyMap.COUNT + KeyMap.SHARPS.size():
		var own: int = KeyMap.finger_for(lane)
		var pick: int = _rng.randi_range(0, KeyMap.FINGER_COLORS.size() - 1)
		if pick == own:
			pick = (pick + 1 + _rng.randi_range(0, KeyMap.FINGER_COLORS.size() - 1)) % (KeyMap.FINGER_COLORS.size() + 1)
		map[lane] = pick
	return map


func _process(delta: float) -> void:
	if not is_instance_valid(_highway) or not is_instance_valid(_stage):
		return
	_time += delta
	for id: String in _left.keys():
		_left[id] = float(_left[id]) - delta
		_ran[id] = float(_ran.get(id, 0.0)) + delta
		if float(_left[id]) <= 0.0:
			_left.erase(id)
			_ran.erase(id)
			_end(id)
	# Turbo and Fog ease in and out: the notes speed up and the fog rolls in, never jump.
	var turbo: float = _strength("turbo")
	_highway.speed_scale = 1.0 + turbo
	var fog: float = _strength("fog")
	_highway.fog_depth = lerpf(Highway.LENGTH + 2.0, FOG_DEPTH, fog) if fog > 0.0 else 0.0
	for k: int in _fog_layers.size():
		var layer: MeshInstance3D = _fog_layers[k]
		layer.visible = fog > 0.0
		if fog > 0.0:
			layer.position.z = -_highway.fog_depth - 1.0 - k * 7.0
			(layer.material_override as ShaderMaterial).set_shader_parameter("strength", fog * (1.0 - k * 0.15))
	if _env:
		# A little haze over the whole road too; not much, or the notes you can see would grey out.
		_env.fog_density = lerpf(_fog_density, maxf(_fog_density, 0.02), fog)
	_blackout.color.a = 0.9 * _strength("blackout")
	_highway.hills = _strength("coaster", COASTER_EASE)
	_highway.pinball = _strength("pinball", PINBALL_EASE)
	_update_shows(delta)
	if _disco.visible:
		_disco_ball.rotation.y += delta * 1.1
		for i: int in _disco_pools.size():
			var pool: MeshInstance3D = _disco_pools[i]
			var phase: float = _time * (0.55 + i * 0.13) + i * 1.7
			# Across the road and up and down it, in loops that never line up.
			pool.position = Vector3(sin(phase) * 7.5, 0.06, -5.0 - 11.0 * (0.5 + 0.5 * sin(phase * 0.71 + i)))
			pool.scale = Vector3.ONE * (1.0 + 0.25 * sin(_time * 3.0 + i))
	_age_feed(delta)


## 0 to 1: how strongly an easing effect is on, rising over EASE at its start and falling over its end.
func _strength(id: String, ease: float = EASE) -> float:
	if not _left.has(id):
		return 0.0
	var left: float = float(_left[id])
	var ran: float = float(_ran.get(id, 0.0))
	var k: float = clampf(minf(ran, left) / ease, 0.0, 1.0)
	return k * k * (3.0 - 2.0 * k)


func _end(id: String) -> void:
	match id:
		"paint":
			_highway.paint = {}
		"disco":
			_disco.visible = false
		"lasers":
			_lasers.visible = false
		"confetti":
			_confetti.emitting = false


# ---------------------------------------------------------------- the announcement

## An attack hit this road: its icon and name punch in over the far end of the road, with who sent
## it, and the screen's edges flash in its warning colour; gone in about 1.6 s. A new hit replaces it.
func announce(id: String, from_name: String) -> void:
	if _announce and is_instance_valid(_announce):
		_announce.queue_free()
	var box := Control.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud.add_child(box)
	# Under the rest of the HUD (score, rivals, the leave menu), over the road.
	_hud.move_child(box, 0)
	_announce = box
	# The edges flash: four bands, so the middle of the road (the notes) stays clear.
	var flash_color := Color(1.0, 0.3, 0.36)
	for edge: Array in [[0.0, 0.0, 1.0, 0.0, 0, 0, 0, 70], [0.0, 1.0, 1.0, 1.0, 0, -70, 0, 0],
			[0.0, 0.0, 0.0, 1.0, 0, 0, 90, 0], [1.0, 0.0, 1.0, 1.0, -90, 0, 0, 0]]:
		var band := ColorRect.new()
		band.color = Color(flash_color, 0.55)
		band.mouse_filter = Control.MOUSE_FILTER_IGNORE
		Ui.anchor(band, edge[0], edge[1], edge[2], edge[3], edge[4], edge[5], edge[6], edge[7])
		box.add_child(band)
		var fade := band.create_tween()
		fade.tween_property(band, "color:a", 0.0, 0.7).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_QUAD)
	# The card: icon, name, sender. Over the far end of the road, below the rivals' panels.
	var card := Control.new()
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	Ui.anchor(card, 0.5, 0.0, 0.5, 0.0, -360, 196, 360, 356)
	card.pivot_offset = Vector2(360, 80)
	box.add_child(card)
	var icon := TextureRect.new()
	icon.texture = BattleItems.icon(id)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	Ui.anchor(icon, 0.0, 0.0, 0.0, 1.0, 0, 6, 148, -6)
	card.add_child(icon)
	var name := Ui.heading(BattleItems.item_name(id) + "!", 66, Ui.WARM)
	name.add_theme_constant_override("outline_size", 12)
	name.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	Ui.shrink_to_fit(name, 560.0, 36)
	Ui.anchor(name, 0.0, 0.0, 1.0, 0.0, 160, 10, 0, 92)
	card.add_child(name)
	var who := Ui.label("from %s" % from_name, 30, Ui.TEXT)
	who.add_theme_constant_override("outline_size", 8)
	who.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	Ui.shrink_to_fit(who, 560.0, 18)
	Ui.anchor(who, 0.0, 0.0, 1.0, 0.0, 164, 94, 0, 136)
	card.add_child(who)
	# Punches in big, settles, holds, fades.
	card.scale = Vector2.ONE * 1.6
	card.modulate.a = 0.0
	var tween := card.create_tween()
	tween.tween_property(card, "scale", Vector2.ONE, 0.18).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_BACK)
	tween.parallel().tween_property(card, "modulate:a", 1.0, 0.08)
	tween.tween_interval(1.0)
	tween.tween_property(card, "modulate:a", 0.0, 0.4)
	tween.tween_callback(func() -> void:
		if is_instance_valid(box):
			box.queue_free())


# ---------------------------------------------------------------- the feed

## A line in the feed: `who` and the item's icon and name, warm when it's aimed at you.
func feed(text: String, id: String, at_you: bool) -> void:
	# The same line again (1 pressed at a rival who's out, again and again): renew it, don't stack it.
	if not _feed.is_empty() and _feed[0].get_meta("text", "") == text and _feed[0].get_meta("item", "") == id:
		_feed[0].set_meta("left", FEED_SECONDS)
		return
	var row := Panel.new()
	row.set_meta("text", text)
	row.set_meta("item", id)
	var box: StyleBoxFlat = Ui.card_style(at_you, Ui.WARM)
	box.bg_color = Color(box.bg_color, 0.9)
	row.add_theme_stylebox_override("panel", box)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var icon := TextureRect.new()
	icon.texture = BattleItems.icon(id)
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	Ui.anchor(icon, 0.0, 0.0, 0.0, 1.0, 6, 5, 46, -5)
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(icon)
	var label := Ui.label(text, 20, Ui.WARM if at_you else Ui.TEXT)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(label, 0.0, 0.0, 1.0, 1.0, 54, 0, -10, 0)
	Ui.shrink_to_fit(label, 214.0, 14)
	row.add_child(label)
	row.set_meta("left", FEED_SECONDS)
	_hud.add_child(row)
	_feed.push_front(row)
	while _feed.size() > FEED_MAX:
		(_feed.pop_back() as Control).queue_free()
	_layout_feed()


func _layout_feed() -> void:
	for i: int in _feed.size():
		var y: float = 178.0 + i * 54.0
		Ui.anchor(_feed[i], 1.0, 0.0, 1.0, 0.0, -300, y, -22, y + 48)


func _age_feed(delta: float) -> void:
	var gone := false
	for row: Control in _feed.duplicate():
		var left: float = float(row.get_meta("left")) - delta
		row.set_meta("left", left)
		row.modulate.a = clampf(left / 0.4, 0.0, 1.0)
		if left <= 0.0:
			_feed.erase(row)
			row.queue_free()
			gone = true
	if gone:
		_layout_feed()


# ---------------------------------------------------------------- the 3D pieces

## A mirror ball over the left of the road (clear of the notes and the rivals' panels): mirror tiles
## glinting in shifting colours, a soft halo behind it, and coloured pools of light sweeping the road.
func _build_disco() -> void:
	_disco = Node3D.new()
	_disco.position = Vector3(-8.0, 8.0, -9.5)
	_disco.visible = false
	_effects_root.add_child(_disco)
	var cord := MeshInstance3D.new()
	var cord_mesh := CylinderMesh.new()
	cord_mesh.top_radius = 0.035
	cord_mesh.bottom_radius = 0.035
	cord_mesh.height = 6.0
	cord.mesh = cord_mesh
	cord.position = Vector3(0, 4.9, 0)
	var cord_mat := StandardMaterial3D.new()
	cord_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	cord_mat.albedo_color = Color(0.5, 0.5, 0.56)
	cord.material_override = cord_mat
	_disco.add_child(cord)
	var halo := MeshInstance3D.new()
	var halo_quad := QuadMesh.new()
	halo_quad.size = Vector2(7.5, 7.5)
	halo.mesh = halo_quad
	var halo_shader := Shader.new()
	halo_shader.code = """
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;
void vertex() { MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], MODEL_MATRIX[3]); }
void fragment() {
	float d = length(UV - 0.5) * 2.0;
	vec3 tint = 0.6 + 0.4 * cos(6.2831 * (TIME * 0.15 + vec3(0.0, 0.33, 0.67)));
	ALBEDO = tint * pow(max(1.0 - d, 0.0), 2.2) * 0.9;
}
"""
	var halo_mat := ShaderMaterial.new()
	halo_mat.shader = halo_shader
	halo.material_override = halo_mat
	halo.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_disco.add_child(halo)
	_disco_ball = MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = 1.9
	sphere.height = 3.8
	_disco_ball.mesh = sphere
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode unshaded;
float hash(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }
void fragment() {
	vec2 grid = UV * vec2(40.0, 20.0);
	vec2 cell = floor(grid);
	vec2 f = fract(grid);
	float r = hash(cell);
	float seam = step(0.12, f.x) * step(0.12, f.y);
	// Each tile catches the light in turn: most are cool silver, a few flash white or a colour.
	float glint = smoothstep(0.86, 1.0, fract(r * 7.0 + TIME * (0.5 + r)));
	float facing = clamp(dot(NORMAL, normalize(vec3(-0.3, 0.6, 1.0))), 0.0, 1.0);
	vec3 tile = mix(vec3(0.55, 0.6, 0.72), vec3(0.95, 0.97, 1.0), r * 0.6 + facing * 0.4);
	vec3 tint = 0.55 + 0.45 * cos(6.2831 * (r + TIME * 0.25 + vec3(0.0, 0.33, 0.67)));
	ALBEDO = (tile * (0.55 + 0.45 * facing) + tint * glint * 2.6) * seam + vec3(0.05) * (1.0 - seam);
}
"""
	var mat := ShaderMaterial.new()
	mat.shader = shader
	_disco_ball.material_override = mat
	_disco_ball.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_disco.add_child(_disco_ball)
	# The pools hang off the effects root, not the ball: they lie on the road.
	var pool_shader := Shader.new()
	pool_shader.code = """
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, shadows_disabled;
uniform vec3 tint = vec3(1.0);
void fragment() {
	float d = length(UV - 0.5) * 2.0;
	ALBEDO = tint * smoothstep(1.0, 0.35, d) * 0.55;
}
"""
	var colors: Array[Color] = [Color(1.0, 0.25, 0.7), Color(0.25, 0.9, 1.0), Color(1.0, 0.85, 0.2), Color(0.4, 1.0, 0.45),
		Color(0.7, 0.4, 1.0)]
	var pools := Node3D.new()
	pools.visible = false
	_disco.visibility_changed.connect(func() -> void: pools.visible = _disco.visible)
	_effects_root.add_child(pools)
	for color: Color in colors:
		var pool := MeshInstance3D.new()
		var quad := QuadMesh.new()
		quad.size = Vector2(4.2, 4.2)
		quad.orientation = PlaneMesh.FACE_Y
		pool.mesh = quad
		var pool_mat := ShaderMaterial.new()
		pool_mat.shader = pool_shader
		pool_mat.set_shader_parameter("tint", Vector3(color.r, color.g, color.b))
		pool.material_override = pool_mat
		pool.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		pools.add_child(pool)
		_disco_pools.append(pool)


## Fog across the road where the notes come out of it: three soft layers a few metres apart, each
## drifting, with a ragged top and soft sides, so it reads as fog and not as a wall.
func _build_fog_wall() -> void:
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled;
uniform float strength = 1.0;
uniform float seed = 0.0;
uniform vec3 tint = vec3(0.55, 0.6, 0.7);
float hash(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }
float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), u.x), mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), u.x), u.y);
}
void fragment() {
	vec2 p = UV * vec2(6.0, 2.0) + vec2(TIME * 0.1 + seed, seed * 0.7);
	float n = noise(p) * 0.6 + noise(p * 2.3 - vec2(TIME * 0.07, 0.0)) * 0.4;
	// A ragged top: billows of fog rather than a ruled line.
	float top = 0.12 + 0.32 * noise(vec2(UV.x * 9.0 + seed * 3.0 + TIME * 0.05, seed));
	float body = smoothstep(top, top + 0.42, UV.y);
	float sides = smoothstep(0.0, 0.3, UV.x) * smoothstep(1.0, 0.7, UV.x);
	ALBEDO = tint * (0.75 + 0.45 * n) * mix(1.15, 0.8, UV.y);
	ALPHA = clamp(body * sides * (0.62 + 0.4 * n), 0.0, 0.94) * strength;
}
"""
	var tint := Color(0.55, 0.6, 0.7)
	if _env:
		# Lifted toward the region's own fog colour, so a Fog Bank belongs to the road it rolls over.
		tint = tint.lerp(_env.fog_light_color * 4.0, 0.35).clamp(Color(0.25, 0.25, 0.3), Color(0.85, 0.85, 0.9))
	for k: int in 3:
		var layer := MeshInstance3D.new()
		var quad := QuadMesh.new()
		quad.size = Vector2(140.0, 20.0)
		layer.mesh = quad
		var mat := ShaderMaterial.new()
		mat.shader = shader
		mat.set_shader_parameter("seed", float(k) * 3.7)
		mat.set_shader_parameter("tint", Vector3(tint.r, tint.g, tint.b))
		layer.material_override = mat
		layer.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		layer.position = Vector3(0.0, 6.5 + k * 0.6, -FOG_DEPTH - k * 7.0)
		layer.visible = false
		_effects_root.add_child(layer)
		_fog_layers.append(layer)
	_fog_wall = _fog_layers[0]


# ---------------------------------------------------------------- the shows

## Laser Show: six beams fanned from high over the far end of the road, sweeping across it and down toward
## the keys in slow loops that never line up, each its own colour. Thin, so the notes show between them.
func _build_lasers() -> void:
	_lasers = Node3D.new()
	_lasers.visible = false
	_effects_root.add_child(_lasers)
	var colours: Array[Color] = [Color(1.0, 0.2, 0.75), Color(0.2, 0.95, 1.0), Color(0.4, 1.0, 0.3),
		Color(1.0, 0.85, 0.2), Color(0.65, 0.35, 1.0), Color(1.0, 0.35, 0.2)]
	var beam_mesh := BoxMesh.new()
	beam_mesh.size = Vector3(0.12, 0.12, 1.0)
	for i: int in colours.size():
		var pivot := Node3D.new()
		pivot.position = Vector3(lerpf(-9.0, 9.0, float(i) / float(colours.size() - 1)), 9.5 + 1.5 * float(i % 2), -52.0)
		_lasers.add_child(pivot)
		var beam := MeshInstance3D.new()
		beam.mesh = beam_mesh
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.albedo_color = Color(colours[i], 0.9)
		mat.emission_enabled = true
		mat.emission = colours[i]
		mat.emission_energy_multiplier = 4.0
		beam.material_override = mat
		beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		# Pointing from the far end toward the keys, 62 units long.
		beam.scale = Vector3(1.0, 1.0, 62.0)
		beam.position = Vector3(0.0, 0.0, 31.0)
		pivot.add_child(beam)
		_laser_beams.append(pivot)


## Fireworks: bursts of coloured sparks high over the road ahead, one every half second or so.
func _build_fireworks() -> void:
	var spark := SphereMesh.new()
	spark.radius = 0.16
	spark.height = 0.32
	spark.radial_segments = 6
	spark.rings = 3
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	spark.material = mat
	var fade := Gradient.new()
	fade.set_color(0, Color(1, 1, 1, 1))
	fade.set_color(1, Color(1, 1, 1, 0))
	for i: int in 6:
		var burst := CPUParticles3D.new()
		burst.mesh = spark
		burst.emitting = false
		burst.one_shot = true
		burst.amount = 90
		burst.lifetime = 1.3
		burst.explosiveness = 0.95
		burst.direction = Vector3.UP
		burst.spread = 180.0
		burst.initial_velocity_min = 8.0
		burst.initial_velocity_max = 12.0
		burst.damping_min = 3.0
		burst.damping_max = 4.0
		burst.gravity = Vector3(0, -3.0, 0)
		burst.color_ramp = fade
		burst.scale_amount_min = 0.8
		burst.scale_amount_max = 1.4
		_effects_root.add_child(burst)
		_fireworks.append(burst)


## Confetti: paper squares drifting down between the camera and the road, tumbling as they fall.
func _build_confetti() -> void:
	var quad := QuadMesh.new()
	quad.size = Vector2(0.2, 0.13)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	quad.material = mat
	var colours := Gradient.new()
	colours.offsets = PackedFloat32Array([0.0, 0.2, 0.4, 0.6, 0.8, 1.0])
	colours.colors = PackedColorArray([Color(1.0, 0.3, 0.45), Color(1.0, 0.8, 0.2), Color(0.35, 1.0, 0.5),
		Color(0.3, 0.75, 1.0), Color(0.8, 0.4, 1.0), Color(1.0, 0.55, 0.2)])
	_confetti = CPUParticles3D.new()
	_confetti.mesh = quad
	_confetti.emitting = false
	_confetti.amount = 260
	_confetti.lifetime = 3.2
	_confetti.preprocess = 0.0
	_confetti.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	_confetti.emission_box_extents = Vector3(11.0, 0.5, 9.0)
	_confetti.position = Vector3(0.0, 10.5, -4.0)
	_confetti.direction = Vector3(0, -1, 0)
	_confetti.spread = 25.0
	_confetti.initial_velocity_min = 1.0
	_confetti.initial_velocity_max = 2.5
	_confetti.gravity = Vector3(0.6, -2.2, 0.0)
	_confetti.damping_min = 0.6
	_confetti.damping_max = 1.2
	_confetti.angular_velocity_min = -360.0
	_confetti.angular_velocity_max = 360.0
	_confetti.angle_min = 0.0
	_confetti.angle_max = 360.0
	_confetti.scale_amount_min = 0.8
	_confetti.scale_amount_max = 1.5
	_confetti.color_initial_ramp = colours
	_effects_root.add_child(_confetti)


func _update_shows(delta: float) -> void:
	if _lasers.visible:
		var strength: float = _strength("lasers")
		for i: int in _laser_beams.size():
			var pivot: Node3D = _laser_beams[i]
			var phase: float = _time * (0.9 + 0.17 * float(i)) + float(i) * 1.3
			# Tipped down from the far end, so each beam comes across the road toward the keys as it sweeps.
			pivot.rotation = Vector3(deg_to_rad(8.0 + 5.0 * (0.5 + 0.5 * sin(phase * 0.6))), sin(phase) * deg_to_rad(26.0), 0.0)
			pivot.scale = Vector3.ONE * maxf(strength, 0.01)
	if _left.has("fireworks"):
		_next_firework -= delta
		if _next_firework <= 0.0:
			_next_firework = _rng.randf_range(0.3, 0.6)
			var burst: CPUParticles3D = _fireworks[_rng.randi() % _fireworks.size()]
			# Over the far half of the road, between the horizon and the rivals' panels at the top.
			burst.position = Vector3(_rng.randf_range(-15.0, 15.0), _rng.randf_range(7.0, 12.0), _rng.randf_range(-56.0, -30.0))
			burst.color = Color.from_hsv(_rng.randf(), 0.75, 1.0)
			burst.restart()
			burst.emitting = true
