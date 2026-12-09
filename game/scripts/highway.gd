class_name Highway
extends Node3D
## Draws what the player reads: the home-row keyboard at the hit line, the notes
## riding toward it, lane guides and beat lines. It only displays Judge's state
## and decides nothing.
##
## Ten equal lanes, A S D F G H J K L ;, the same for every song, so hands never
## move. F and J carry homing bumps like a real keyboard; G and H, the index-finger
## reaches, are tinted; a brighter line down the middle splits the two hands.
## Sharps (Expert, and a few on Hard) ride between two lanes, played on the dark top-row keys set
## between the home keys like a piano's black keys. Each head is cut on a slant into the colours of the
## two home keys it sits between (KeyMap.sharp_sides(): W is A's purple and S's yellow; 2026-12-09, Evan),
## its letter pale above it, and stands a little taller. The cut shows best with the top bare, so only a
## sharp in one colour keeps the dark cap of the top-row keys (Y, between G and H, who share orange, and
## any sharp under Paint Bomb): it still reads as a sharp, not a home note. The line it
## rides down lights in its finger's colour (KeyMap.SHARP_FINGERS) while it is on the road, a rail to its
## key. (They were all one orange, and which key each was "unreadable": Evan, 2026-12-07.)
##
## Home-row notes, their lanes and their keys are coloured by the finger that plays
## them (KeyMap.FINGER_COLORS), mirrored across the hands.
##
## Power chords (Hard: Chart.power_chords) must read at a glance as ONE event, two or three keys
## struck together: a raised white bar joins the chord's notes across the lanes, each head stands
## taller (in its own finger colour) on a white halo plate, and the halos and the bar shimmer
## together (steady with Settings.motion off). White is the one colour no other cue uses: fingers
## are purple, yellow, green, blue and orange (sharps too), a miss dark red, and the faint beat and
## bar lines that also cross the road are flat, full-width and cream. Missing any note of a chord
## greys its bar; hitting every note sets off a wide white flash, a ring and a fountain of sparks
## across the chord, on top of each note's own burst.

## Seconds a note is visible before it reaches the hit line. A setting: see Settings.NOTE_SPEEDS.
static var lookahead: float = 3.0
## Whether notes carry their key's letter. A setting.
static var show_letters: bool = true
## Whether this highway shows letters at all (notes and keys): off on a rival's miniature road
## (RivalHighway), where letters a few pixels high read as noise.
var letters: bool = true
## One material of each kind the road draws with, held for the whole session (2026-12-07, Evan: "huge
## freeze at the start of any song", gone on a replay). A StandardMaterial3D's shader is shared by every
## material with the same features and freed with the last of them. Every drive builds a new road: from
## a menu there was no road left at all, and on a restart the old one was freed in the same frame, so the
## new materials found their shaders gone and compiled them again the first frame they drew, ~190 ms in
## WASD Engine's web renderer (longer in a browser) while the song's lead-in was already running.
## Held here, the shaders outlive every road: that frame took 9 ms. Keyed by _shader_key().
static var _shader_keepers: Dictionary = {}
## How many kinds of material this road was the first to draw (_keep_shaders()). 0 means every shader
## it needs was compiled by an earlier road, so it needs no warm-up (Stage.show_chart()).
var new_shader_kinds: int = 0
## Battle items (ItemEffects) acting on this road. paint: lane -> the finger colour (0-4, or 5 for an
## orange no note has of its own) its notes wear instead of their own (Paint Bomb). speed_scale: how much faster the
## notes travel (Turbo: same timing, half the warning). fog_depth: notes farther up the road than this
## stay hidden (Fog Bank; 0 for none).
var paint: Dictionary = {}
var speed_scale: float = 1.0
var fog_depth: float = 0.0
## Battle items that move the road itself (ItemEffects sets them, 0 to 1, eased; 2026-12-09):
## hills, Rollercoaster: the note track rises into hills that ride toward you with the notes, so notes in a
## dip hide behind the crest before it and pop over it; flat near the keys (HILL_FLAT, HILL_FULL).
## pinball, Pinball: notes bounce off the road's sides on their way and are back in their own lane
## PINBALL_SETTLE seconds before the hit line ("need it to snap back early enough to be reasonable").
## Yo-Yo warps the road's time instead (start_warp()): the whole road surges and stalls, the gaps between
## notes stretching and squashing, while every note still reaches the line on its beat.
var hills: float = 0.0
var pinball: float = 0.0
## How far ahead, as a multiple of lookahead, notes are made ready (hidden past the far end until they
## show). 1 outside battles; a battle's ItemEffects raises it so a Yo-Yo's slow swing never brings a note
## that wasn't made yet onto the middle of the road.
var spawn_margin: float = 1.0

const LENGTH := 46.0
## Rollercoaster: hill height and length in road units; flat this close to the keys, full hills from HILL_FULL.
const HILL_HEIGHT := 4.2
const HILL_WAVELENGTH := 20.0
const HILL_FLAT := 4.0
const HILL_FULL := 13.0
## Pinball: back in lane this many seconds before the line, easing out of the bounce over PINBALL_EASE.
const PINBALL_SETTLE := 1.15
const PINBALL_EASE := 0.45
const PINBALL_SPEED := 9.0
## Yo-Yo: the road's speed swings between 1 - WARP_DEPTH and 1 + WARP_DEPTH every WARP_PERIOD seconds,
## easing in and out over WARP_EASE; WARP_STEP is the table's resolution.
const WARP_DEPTH := 0.45
const WARP_PERIOD := 2.8
const WARP_EASE := 1.0
const WARP_STEP := 1.0 / 120.0
const KEY_WIDTH := 1.6
const HEAD_LENGTH := 1.0
const NOTE_HEIGHT := 0.3
## How strongly each lane's floor carries its finger's colour. Godot blends transparency in linear
## light, so on the dark sci-fi roads even 4.5% of a bright colour read as a heavy stripe: the notes
## got lost in a rainbow and G and H came out maroon, close to a missed note's red (2026-11-10).
## 2% keeps every lane readable on all five roads without competing with the notes.
const LANE_TINT := 0.02
## Paint Bomb's sixth colour (paint 5), one no note wears of its own: the pink G and H wore until
## 2026-12-09 (orange, the colour it was before, is theirs now).
const COLOR_PAINT_ODD := Color(1.0, 0.45, 0.8)
## A sharp's cap, as dark as the top-row keys it is played on, and how much taller than a home note it stands.
const COLOR_SHARP_CAP := Color(0.06, 0.05, 0.09)
const SHARP_HEIGHT := 1.25
## The note letters' outline, in font pixels at their size (110).
const NOTE_LETTER_OUTLINE := 14
const COLOR_MISS := Color(0.62, 0.14, 0.18)  # dark red: never mistaken for the orange of G and H
const COLOR_HOT := Color(0.85, 0.98, 1.0)
const COLOR_DEAD := Color(0.26, 0.28, 0.36)
const COLOR_WRONG := Color(1.0, 0.25, 0.4)
const COLOR_POWER := Color(0.96, 0.98, 1.0)
## A power head's height over an ordinary head's, so the chord stands up off the road.
const POWER_HEIGHT := 1.35
## Emission of power heads (the same as ordinary heads, so the finger colour holds under the bloom),
## their halo plates and the chord bar.
const POWER_HEAD_GLOW := 1.5
const POWER_AURA_GLOW := 0.9
const POWER_BAR_GLOW := 2.0
const KEY_REST := Color(0.945, 0.95, 0.98)
const KEY_REACH := Color(0.66, 0.72, 0.86)


class NoteView:
	var root: Node3D
	var head: MeshInstance3D
	var body: MeshInstance3D
	var label: Label3D
	## The white halo plate under a power note's head; hidden on ordinary notes.
	var aura: MeshInstance3D
	## A sharp's dark cap, on top of its head; hidden on home notes.
	var cap: MeshInstance3D
	## A sharp's head is two pieces cut on a slant: head is its left key's colour, half its right's.
	## Hidden on home notes, and on a sharp missed or under Paint Bomb (head is the whole box then).
	var half: MeshInstance3D
	var note: Chart.Note


var _chart: Chart
var _keys: Dictionary = {}
var _pool: Array[NoteView] = []
var _active: Array[NoteView] = []
var _spawn_index: int = 0
var _beat_pool: Array[MeshInstance3D] = []
var _bursts: Array[Dictionary] = []
var _sparks: Array[CPUParticles3D] = []
var _next_spark: int = 0
var _hold_light: OmniLight3D

var _box := BoxMesh.new()
## The two pieces of a sharp's head (_wedge()), the same unit box as _box cut on a slant; made once.
static var _wedges: Array[ArrayMesh] = []
var _mat_heads: Array[StandardMaterial3D] = []
var _mat_bodies: Array[StandardMaterial3D] = []
var _line_mat: StandardMaterial3D
var _pulse: float = 0.0
var _mat_sharp: StandardMaterial3D
var _mat_sharp_cap: StandardMaterial3D
## Sharps' rails: the line between two lanes, by edge (1-9: sharp lane SHARP_BASE + edge - 1 rides it),
## with the material it wears at rest, and one rail material per finger.
var _guides: Dictionary = {}
var _rail_mats: Array[StandardMaterial3D] = []
var _rails_on: Dictionary = {}
## The sharps' letters drawn once below the road (_build_sharp_keys()), freed after the first frames.
var _letters_warm: Label3D
var _letters_warm_frames: int = 0
var _mat_miss: StandardMaterial3D
var _mat_hot: StandardMaterial3D
var _mat_dead: StandardMaterial3D
var _mat_beat: StandardMaterial3D
var _mat_bar: StandardMaterial3D
## Power chords: [{"t", "notes", "left", "right", "bar"}] in time order, the next one to show,
## the ones on the road, and the pools and materials that draw them.
var _chords: Array = []
var _chord_spawn: int = 0
var _chords_live: Array = []
var _chord_bars: Array[MeshInstance3D] = []
var _power_flashes: Array[Dictionary] = []
var _power_sparks: Array[CPUParticles3D] = []
var _next_power_spark: int = 0
var _power_phase: float = 0.0
var _mat_heads_power: Array[StandardMaterial3D] = []
var _mat_sharp_power: StandardMaterial3D
var _mat_aura: StandardMaterial3D
var _mat_chord_bar: StandardMaterial3D
var _mat_chord_dead: StandardMaterial3D
## Road motion (hills, pinball, start_warp): the song time of the last frame drawn, how far the road has
## rolled (the hills ride with it), and Yo-Yo's time warp: song time -> the road's time (_warped()).
var _now: float = 0.0
var _last_now: float = NAN
var _scroll: float = 0.0
var _warp_from: float = 0.0
var _warp_until: float = -INF
var _warp_base: float = 0.0
var _warp_table: PackedFloat32Array = PackedFloat32Array()
## Pieces of hold bodies while the track bends (hills or Pinball): a straight bar can't follow a hill.
var _segments: Array[MeshInstance3D] = []
var _seg_used: int = 0
## The lane floors and lines as boxes, and the strips that stand in for them while the track has hills.
var _floor_boxes: Array[MeshInstance3D] = []
var _floor_strips: Array[MeshInstance3D] = []
var _floor_bent: bool = false
## While the track has hills it is a solid deck with glowing edges, like a coaster's: solid, so a crest hides
## the notes in the dip behind it until they come over (the lane floors alone are nearly clear).
var _deck: MeshInstance3D
var _deck_edges: Array[MeshInstance3D] = []
## Battle items' notes (Chart.Note.extra, ItemNotes), not yet on the road, in time order. Hailstorm notes
## then ride as ordinary notes (_active); mines have their own look (_mines: {"note", "root"}).
var _extras_pending: Array[Chart.Note] = []
var _mines: Array[Dictionary] = []
var _mine_pool: Array[Node3D] = []
var _mine_ball: SphereMesh
var _mine_spike: CylinderMesh
var _mine_band: TorusMesh
var _mat_mine: StandardMaterial3D
var _mat_mine_band: StandardMaterial3D


func setup(chart: Chart) -> void:
	_chart = chart
	for notes: Array in chart.power_chords():
		var left: float = INF
		var right: float = -INF
		for n: Chart.Note in notes:
			left = minf(left, lane_x(n.lane))
			right = maxf(right, lane_x(n.lane))
		_chords.append({"t": (notes[0] as Chart.Note).t, "notes": notes, "left": left, "right": right, "bar": null})
	_build_materials()
	_build_keyboard()
	if letters:
		_warm_letters()
	_build_lane_guides()
	_build_effects()
	_build_mines()
	_build_deck()
	for i: int in 24:
		var line := MeshInstance3D.new()
		line.mesh = _box
		line.visible = false
		add_child(line)
		_beat_pool.append(line)
	_shadowless(self)
	# After _shadowless(), which changes the materials' features.
	new_shader_kinds = _keep_shaders()


## The keys and notes neither cast nor receive shadows. Under the high-detail shadows the key tops
## showed acne (diagonal stripes) and the soft shadows of power cables wandering across them: noise
## exactly where the player reads. A note's shadow on the road would only be a darker note to misread.
func _shadowless(root: Node) -> void:
	for node: Node in root.find_children("*", "GeometryInstance3D", true, false):
		var geometry := node as GeometryInstance3D
		geometry.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if geometry.material_override is StandardMaterial3D:
			(geometry.material_override as StandardMaterial3D).disable_receive_shadows = true


## Holds a copy of each kind of material this road draws with that no earlier road held (see
## _shader_keepers). A copy, not the material itself: the road changes its own materials as it plays.
## Returns how many kinds were new.
func _keep_shaders() -> int:
	var found: Array[Material] = []
	for node: Node in find_children("*", "GeometryInstance3D", true, false):
		var geometry := node as GeometryInstance3D
		found.append(geometry.material_override)
		found.append(geometry.material_overlay)
		if geometry is MeshInstance3D and (geometry as MeshInstance3D).mesh:
			for s: int in (geometry as MeshInstance3D).mesh.get_surface_count():
				found.append((geometry as MeshInstance3D).get_active_material(s))
		elif geometry is CPUParticles3D and (geometry as CPUParticles3D).mesh:
			var mesh: Mesh = (geometry as CPUParticles3D).mesh
			for s: int in mesh.get_surface_count():
				found.append(mesh.surface_get_material(s))
	# Materials no node wears yet (miss, power, sharps): the notes take them when they come.
	for property: Dictionary in get_property_list():
		if not (int(property["usage"]) & PROPERTY_USAGE_SCRIPT_VARIABLE):
			continue
		var value: Variant = get(property["name"])
		if value is Material:
			found.append(value)
		elif value is Array:
			for item: Variant in value:
				if item is Material:
					found.append(item)
	var added: int = 0
	for first: Material in found:
		var mat: Material = first
		while mat:
			var key: String = _shader_key(mat)
			if not key.is_empty() and not _shader_keepers.has(key):
				var copy: Material = mat.duplicate()
				# A material takes up its shader only once something asks for its RID: a copy never
				# asked held nothing, and the freeze stayed (checked in WASD Engine, 2026-12-07).
				copy.get_rid()
				_shader_keepers[key] = copy
				added += 1
			mat = mat.next_pass
	return added


## What picks a built-in material's shader: its class, switches and modes (bools and enums), and which
## textures it has. Colours and amounts are uniforms that every material of a kind shares one shader
## for. A few ints that are not shader features (render priority) only make a kind or two more. ""
## for other materials: a ShaderMaterial holds its own Shader.
static func _shader_key(mat: Material) -> String:
	if not mat is BaseMaterial3D:
		return ""
	var parts: PackedStringArray = [mat.get_class()]
	for property: Dictionary in mat.get_property_list():
		if not (int(property["usage"]) & PROPERTY_USAGE_STORAGE) or property["name"] == "next_pass":
			continue
		match int(property["type"]):
			TYPE_BOOL, TYPE_INT:
				parts.append("%s=%s" % [property["name"], mat.get(property["name"])])
			TYPE_OBJECT:
				parts.append("%s=%s" % [property["name"], mat.get(property["name"]) != null])
	return "|".join(parts)


## Half the keyboard's width. The same for every song, so a region's road never changes width.
static func half_width() -> float:
	return float(KeyMap.COUNT) * KEY_WIDTH * 0.5


## Home lanes sit side by side; a sharp sits on the line between its two home lanes.
static func lane_x(lane: int) -> float:
	if KeyMap.is_sharp(lane):
		return lane_x(lane - KeyMap.SHARP_BASE) + KEY_WIDTH * 0.5
	return (float(lane) - (KeyMap.COUNT - 1) * 0.5) * KEY_WIDTH


func units_per_second() -> float:
	return LENGTH / lookahead * speed_scale


## A beat landed: the hit line flares and settles. Display only.
func pulse(strength: float) -> void:
	_pulse = maxf(_pulse, strength)


func reset_run() -> void:
	for view: NoteView in _active:
		_release(view)
	_active.clear()
	_spawn_index = 0
	for chord: Dictionary in _chords_live:
		_drop_bar(chord)
	_chords_live.clear()
	_chord_spawn = 0
	_extras_pending.clear()
	for mine: Dictionary in _mines:
		_drop_mine(mine)
	_mines.clear()
	_warp_table.clear()
	_warp_until = -INF
	_warp_base = 0.0
	_last_now = NAN
	_scroll = 0.0
	# A run can be restarted from pause with keys still down; start every run with them up.
	for key: Dictionary in _keys.values():
		key["pressed"] = 0
		key["wrong"] = 0.0


func set_key_pressed(lane: int, down: bool) -> void:
	if _keys.has(lane):
		_keys[lane]["pressed"] = int(_keys[lane]["pressed"]) + (1 if down else -1)


func flash_wrong(lane: int) -> void:
	if _keys.has(lane):
		_keys[lane]["wrong"] = 0.18


func celebrate(lane: int, perfect: bool) -> void:
	var color: Color = Color(1.0, 0.95, 0.75) if perfect else _lane_color(lane)
	var x: float = lane_x(lane)
	for burst: Dictionary in _bursts:
		if float(burst["t"]) >= 1.0:
			burst["t"] = 0.0
			var ring: MeshInstance3D = burst["mesh"]
			ring.visible = true
			ring.position = Vector3(x, 0.45, -0.1)
			var mat: StandardMaterial3D = ring.material_override
			mat.albedo_color = color
			mat.emission = color
			break
	var sparks: CPUParticles3D = _sparks[_next_spark]
	_next_spark = (_next_spark + 1) % _sparks.size()
	sparks.position = Vector3(x, 0.4, -0.1)
	sparks.color = color
	sparks.restart()
	sparks.emitting = true


func update_view(now: float, delta: float, holding: bool) -> void:
	var speed: float = units_per_second()
	if not is_nan(_last_now):
		_scroll += speed * (_warped(now) - _warped(_last_now))
	_last_now = now
	_now = now
	_seg_used = 0
	var notes: Array[Chart.Note] = _chart.notes
	var ahead: float = now + horizon()
	while _spawn_index < notes.size() and notes[_spawn_index].t < ahead:
		_acquire(notes[_spawn_index])
		_spawn_index += 1
	while not _extras_pending.is_empty() and _extras_pending[0].t < ahead:
		var extra: Chart.Note = _extras_pending.pop_front()
		if extra.extra == "mine":
			_acquire_mine(extra)
		else:
			_acquire(extra)
	var hold_x: float = 0.0
	var any_hold := false
	var i: int = _active.size() - 1
	while i >= 0:
		var view: NoteView = _active[i]
		var n: Chart.Note = view.note
		var done: bool = n.end_time() < now - 0.7
		var tap_hit: bool = n.state == Chart.NoteState.HIT and not n.is_hold
		var hold_finished: bool = n.hold_state == Chart.HoldState.COMPLETE
		if done or tap_hit or hold_finished:
			_release(view)
			_active.remove_at(i)
		else:
			if n.hold_state == Chart.HoldState.HOLDING:
				any_hold = true
				hold_x = lane_x(n.lane)
			_place(view, now, speed)
		i -= 1
	if _hold_light:
		_hold_light.visible = holding and any_hold
		_hold_light.position.x = hold_x
	if not _guides.is_empty():
		_update_rails()
	if _letters_warm:
		_letters_warm_frames += 1
		if _letters_warm_frames > 3:
			_letters_warm.queue_free()
			_letters_warm = null
	_pulse = maxf(_pulse - delta * 4.0, 0.0)
	if _line_mat:
		_line_mat.emission_energy_multiplier = 2.6 + 4.0 * _pulse
	_update_mines(now, speed, delta)
	for j: int in range(_seg_used, _segments.size()):
		_segments[j].visible = false
	_update_floor()
	_update_beat_lines(now, speed)
	_update_chords(now, speed, delta)
	_update_keys(now, delta)
	_update_bursts(delta)


func _place(view: NoteView, now: float, speed: float) -> void:
	var n: Chart.Note = view.note
	var z_head: float = road_z(n.t, now, speed)
	var z_tail: float = road_z(n.end_time(), now, speed)
	var hit: bool = n.state == Chart.NoteState.HIT
	var missed: bool = n.state == Chart.NoteState.MISSED
	# Anchored at its head: on Rollercoaster hills the note stands on the hill and leans with it, and in
	# a Pinball it bounces across the road until it settles in its lane (both nothing otherwise).
	var anchor: float = z_head - HEAD_LENGTH * 0.5
	view.root.position = Vector3(bounce_x(lane_x(n.lane), n.t - now, n.t), hill_y(anchor), z_head)
	view.root.rotation.x = hill_pitch(anchor)
	# Past the road's far end (Turbo sends notes from twice as far) or inside a Fog Bank: not yet shown.
	var hidden: bool = z_head < -(LENGTH + 1.0) or (fog_depth > 0.0 and z_head < -fog_depth)
	view.root.visible = not hidden
	view.head.visible = not hit
	# In two colours while it waits to be played; one, like any note, once missed or painted.
	var split: bool = _two_tone(n.lane) and not missed
	view.half.visible = split and not hit
	view.label.visible = letters and show_letters and not hit and not missed
	# A missed power note loses its halo, so the dark red of a miss reads the same as anywhere else.
	view.aura.visible = n.power and not hit and not missed
	view.cap.visible = KeyMap.is_sharp(n.lane) and not split and not hit and not missed
	if not hit:
		view.head.position.z = -HEAD_LENGTH * 0.5
		view.aura.position.z = -HEAD_LENGTH * 0.5
		view.cap.position.z = -HEAD_LENGTH * 0.5
		view.half.position.z = -HEAD_LENGTH * 0.5
		var shape: Mesh = _wedges[0] if split else _box
		if view.head.mesh != shape:
			view.head.mesh = shape
		if split:
			var sides: Vector2i = KeyMap.sharp_sides(n.lane)
			view.head.material_override = _finger_material(KeyMap.finger_for(sides.x), n.power)
			view.half.material_override = _finger_material(KeyMap.finger_for(sides.y), n.power)
		else:
			view.head.material_override = _mat_miss if missed else _head_material(n)
		view.label.position.z = -HEAD_LENGTH * 0.3
	if not n.is_hold:
		view.body.visible = false
		return
	var holding: bool = n.hold_state == Chart.HoldState.HOLDING
	var near: float = 0.0 if holding else z_head - HEAD_LENGTH * 0.5
	var length: float = near - z_tail
	var mat: Material = _mat_bodies[mini(_paint_of(n.lane), _mat_bodies.size() - 1)]
	if holding:
		mat = _mat_hot
	elif missed or n.hold_state == Chart.HoldState.DROPPED:
		mat = _mat_dead
	if bent():
		# The track bends (hills, Pinball): the body follows it in pieces.
		view.body.visible = false
		if length > 0.02 and not hidden:
			_bend_body(n, now, speed, near, z_tail, mat)
		return
	view.body.visible = length > 0.02
	if view.body.visible:
		view.body.position.z = (near + z_tail) * 0.5 - z_head
		view.body.scale.z = length
		view.body.material_override = mat


func _acquire(n: Chart.Note) -> void:
	var view: NoteView
	if _pool.is_empty():
		view = NoteView.new()
		view.root = Node3D.new()
		view.head = MeshInstance3D.new()
		view.head.mesh = _box
		view.body = MeshInstance3D.new()
		view.body.mesh = _box
		view.aura = MeshInstance3D.new()
		view.aura.mesh = _box
		view.aura.material_override = _mat_aura
		view.cap = MeshInstance3D.new()
		view.cap.mesh = _box
		view.cap.material_override = _mat_sharp_cap
		view.half = MeshInstance3D.new()
		view.half.mesh = _wedges[1]
		view.label = Label3D.new()
		view.label.font_size = 110
		view.label.pixel_size = 0.0095
		# A thin dark outline: the letter stands against the dark road and its own head's glow both.
		view.label.outline_size = NOTE_LETTER_OUTLINE
		view.label.outline_modulate = Color(0.02, 0.03, 0.07, 0.9)
		# Tilted up toward the camera: lying flat, far-off letters foreshortened into slivers.
		view.label.rotation_degrees = Vector3(-50, 0, 0)
		view.label.shaded = false
		# Standing on the head from its bottom edge: centred on it, the tilted letter's lower half sank
		# into the head and only its top showed, a D a dome and an R a D (2026-12-07, "unreadable").
		view.label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
		view.root.add_child(view.aura)
		view.root.add_child(view.head)
		view.root.add_child(view.half)
		view.root.add_child(view.cap)
		view.root.add_child(view.body)
		view.root.add_child(view.label)
		add_child(view.root)
		_shadowless(view.root)
	else:
		view = _pool.pop_back()
	# Sharps are narrower, so a note on the line between two lanes never reads as either one, and
	# taller, standing up like the black keys they are played on.
	var sharp: bool = KeyMap.is_sharp(n.lane)
	var width: float = KEY_WIDTH * (0.5 if sharp else 0.84)
	var height: float = NOTE_HEIGHT * maxf(POWER_HEIGHT if n.power else 1.0, SHARP_HEIGHT if sharp else 1.0)
	view.head.scale = Vector3(width, height, HEAD_LENGTH)
	view.head.position.y = height * 0.5
	var two_tone: bool = _two_tone(n.lane)
	view.head.mesh = _wedges[0] if two_tone else _box
	view.half.scale = view.head.scale
	view.half.position.y = height * 0.5
	view.half.visible = two_tone
	# The cap leaves a rim of the head's colour showing all round it.
	view.cap.scale = Vector3(width * 0.8, 0.03, HEAD_LENGTH * 0.82)
	view.cap.position.y = height + 0.015
	view.cap.visible = sharp and not two_tone
	# The halo: a flat white plate a little larger than the head, showing as a bright rim round it.
	view.aura.scale = Vector3(width + 0.3, 0.05, HEAD_LENGTH + 0.3)
	view.aura.position.y = 0.03
	view.aura.visible = n.power
	view.body.scale = Vector3(width * 0.46, 0.14, 1.0)
	view.body.position.y = 0.09
	view.label.text = KeyMap.label_for(n.lane)
	view.label.position.y = height + (0.05 if sharp else 0.01)
	view.label.pixel_size = 0.0085 if sharp else 0.0105
	view.label.modulate = _letter_color(n.lane, sharp)
	view.note = n
	view.root.visible = true
	_active.append(view)


func _release(view: NoteView) -> void:
	view.root.visible = false
	view.note = null
	_pool.append(view)


func _head_material(n: Chart.Note) -> StandardMaterial3D:
	return _finger_material(_paint_of(n.lane), n.power)


## Whether a note's head is cut into its two keys' colours: a sharp not under Paint Bomb, and not Y,
## between G and H, whose colour is one.
func _two_tone(lane: int) -> bool:
	if not KeyMap.is_sharp(lane) or paint.has(lane):
		return false
	var sides: Vector2i = KeyMap.sharp_sides(lane)
	return KeyMap.finger_for(sides.x) != KeyMap.finger_for(sides.y)


## A head's material in a finger colour (0-4), or Paint Bomb's odd one (5).
func _finger_material(colour: int, power: bool) -> StandardMaterial3D:
	if colour >= KeyMap.FINGER_COLORS.size():
		return _mat_sharp_power if power else _mat_sharp
	return (_mat_heads_power if power else _mat_heads)[colour]


## One piece of a sharp's head: the unit box (as _box, -0.5 to 0.5) on one side of a slanted cut,
## side 1.0 the left key's piece, -1.0 the right's. Seen from the road's camera the cut is one diagonal:
## up across the front face from its bottom-left corner to the middle of its top edge, then on over the
## top to the back-right corner, so the left key's colour is the upper left and the right key's the lower
## right, and each side face is all one colour. The cut face itself is inside the two pieces: not drawn.
static func _wedge(side: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for axis: int in 3:
		for sign: float in [-1.0, 1.0]:
			var normal := Vector3.ZERO
			normal[axis] = sign
			var a := Vector3.ZERO
			a[(axis + 1) % 3] = 0.5
			var b := Vector3.ZERO
			b[(axis + 2) % 3] = 0.5
			var centre: Vector3 = normal * 0.5
			var face: Array[Vector3] = [centre - a - b, centre + a - b, centre + a + b, centre - a + b]
			var kept: Array[Vector3] = _clip_face(face, side)
			for i: int in range(1, kept.size() - 1):
				var p0: Vector3 = kept[0]
				var p1: Vector3 = kept[i]
				var p2: Vector3 = kept[i + 1]
				# Godot draws a triangle's clockwise side: wound the other way it would be culled.
				if (p1 - p0).cross(p2 - p0).dot(normal) > 0.0:
					var swap: Vector3 = p1
					p1 = p2
					p2 = swap
				for p: Vector3 in [p0, p1, p2]:
					st.set_normal(normal)
					st.add_vertex(p)
	return st.commit()


## Where a point of the unit box lies against a sharp head's cut: below zero on the left key's side.
static func _cut(p: Vector3) -> float:
	return p.x - 0.5 * p.y + 0.5 * p.z


## The part of one face of the box on a side of the cut (Sutherland-Hodgman, one plane).
static func _clip_face(face: Array[Vector3], side: float) -> Array[Vector3]:
	var kept: Array[Vector3] = []
	for i: int in face.size():
		var p: Vector3 = face[i]
		var q: Vector3 = face[(i + 1) % face.size()]
		var dp: float = side * _cut(p)
		var dq: float = side * _cut(q)
		if dp <= 0.0:
			kept.append(p)
		if (dp < 0.0 and dq > 0.0) or (dp > 0.0 and dq < 0.0):
			kept.append(p.lerp(q, dp / (dp - dq)))
	return kept


## A note's letter: its colour lifted most of the way to white, so it stays crisp under the bloom and
## still says which finger. (Dark letters vanished on the index fingers' deep blue and, once the letters
## stood clear of the heads, against the dark road: 2026-12-07, "unreadable ... true for other keys too".)
func _letter_color(lane: int, _sharp: bool) -> Color:
	if _two_tone(lane):
		# On a two-coloured sharp the letter takes neither side: near white, on the dark cap.
		var sides: Vector2i = KeyMap.sharp_sides(lane)
		return KeyMap.color_for(sides.x).lerp(KeyMap.color_for(sides.y), 0.5).lerp(Color.WHITE, 0.75)
	var colour: int = _paint_of(lane)
	var head: Color = KeyMap.FINGER_COLORS[colour] if colour < KeyMap.FINGER_COLORS.size() else COLOR_PAINT_ODD
	return head.lerp(Color.WHITE, 0.6)


## The colour a lane's notes wear: its finger's (0-4), or Paint Bomb's (0-5, 5 the orange).
func _paint_of(lane: int) -> int:
	return int(paint[lane]) if paint.has(lane) else KeyMap.finger_for(lane)


## Lights the line under each sharp on the road in that sharp's colour (the rail to its key), and puts
## the others back as they were.
func _update_rails() -> void:
	var lit: Dictionary = {}
	for view: NoteView in _active:
		var n: Chart.Note = view.note
		if KeyMap.is_sharp(n.lane) and n.state == Chart.NoteState.PENDING and view.root.visible:
			lit[n.lane - KeyMap.SHARP_BASE + 1] = _paint_of(n.lane)
	for edge: int in _rails_on.keys():
		if not lit.has(edge):
			var guide: MeshInstance3D = _guides[edge]
			guide.material_override = guide.get_meta("rest_material")
			guide.scale.x = float(guide.get_meta("rest_width"))
			_rails_on.erase(edge)
	for edge: int in lit:
		if not _guides.has(edge) or _rails_on.get(edge, -1) == lit[edge]:
			continue
		var rail: MeshInstance3D = _guides[edge]
		rail.material_override = _rail_mats[mini(int(lit[edge]), _rail_mats.size() - 1)]
		rail.scale.x = 0.07
		_rails_on[edge] = lit[edge]


## Power chords on the road: each one's bar rides with its notes, greys if any note is missed and
## goes when the chord has passed; hitting every note of a chord sets off the big burst.
func _update_chords(now: float, speed: float, delta: float) -> void:
	_power_phase += delta
	# Halos and bars shimmer together, so a chord's parts read as one thing; steady with motion off.
	var shimmer: float = 0.82 + 0.18 * sin(_power_phase * TAU * 2.2) if Settings.motion else 1.0
	if _mat_aura:
		_mat_aura.emission_energy_multiplier = POWER_AURA_GLOW * shimmer
		_mat_chord_bar.emission_energy_multiplier = POWER_BAR_GLOW * shimmer
		for i: int in _mat_heads_power.size():
			_mat_heads_power[i].emission_energy_multiplier = POWER_HEAD_GLOW * shimmer
		_mat_sharp_power.emission_energy_multiplier = POWER_HEAD_GLOW * shimmer
	while _chord_spawn < _chords.size() and float(_chords[_chord_spawn]["t"]) < now + horizon():
		var chord: Dictionary = _chords[_chord_spawn]
		chord["bar"] = _take_bar()
		_chords_live.append(chord)
		_chord_spawn += 1
	var i: int = _chords_live.size() - 1
	while i >= 0:
		var chord: Dictionary = _chords_live[i]
		var all_hit := true
		var any_missed := false
		for n: Chart.Note in chord["notes"]:
			all_hit = all_hit and n.state == Chart.NoteState.HIT
			any_missed = any_missed or n.state == Chart.NoteState.MISSED
		if all_hit:
			_power_burst(chord)
			_drop_bar(chord)
			_chords_live.remove_at(i)
		elif float(chord["t"]) < now - 0.7:
			_drop_bar(chord)
			_chords_live.remove_at(i)
		else:
			var bar: MeshInstance3D = chord["bar"]
			var t: float = float(chord["t"])
			var left: float = bounce_x(float(chord["left"]), t - now, t)
			var right: float = bounce_x(float(chord["right"]), t - now, t)
			var z: float = road_z(t, now, speed) - HEAD_LENGTH * 0.5
			bar.scale = Vector3(absf(right - left), 0.13, 0.26)
			bar.position = Vector3((left + right) * 0.5, hill_y(z) + NOTE_HEIGHT * POWER_HEIGHT * 0.5, z)
			bar.rotation.x = hill_pitch(z)
			bar.material_override = _mat_chord_dead if any_missed else _mat_chord_bar
			# While a Pinball bounces the chord's notes apart they leave the bar (walls fold their paths),
			# so the bar waits until they are back in their lanes.
			bar.visible = pinball <= 0.0 or t - now <= PINBALL_SETTLE
		i -= 1
	for flash: Dictionary in _power_flashes:
		var t: float = flash["t"]
		if t >= 1.0:
			continue
		t = minf(1.0, t + delta * 2.6)
		flash["t"] = t
		var plate: MeshInstance3D = flash["plate"]
		var ring: MeshInstance3D = flash["ring"]
		var width: float = flash["width"]
		plate.scale = Vector3(width + 1.6 * t, 0.04, 0.5 + 3.5 * t)
		var ring_size: float = (width * 0.5 + 0.8) * (0.7 + 0.9 * t)
		ring.scale = Vector3(ring_size, 1.0, ring_size * 0.6)
		for mesh: MeshInstance3D in [plate, ring]:
			var mat: StandardMaterial3D = mesh.material_override
			mat.albedo_color.a = 0.95 * (1.0 - t)
			mat.emission_energy_multiplier = 5.0 * (1.0 - t)
			mesh.visible = t < 1.0


func _take_bar() -> MeshInstance3D:
	var bar: MeshInstance3D
	if _chord_bars.is_empty():
		bar = MeshInstance3D.new()
		bar.mesh = _box
		bar.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(bar)
	else:
		bar = _chord_bars.pop_back()
	bar.visible = true
	return bar


func _drop_bar(chord: Dictionary) -> void:
	var bar: MeshInstance3D = chord.get("bar")
	if bar:
		bar.visible = false
		_chord_bars.append(bar)
	chord["bar"] = null


## The whole chord landed: a wide white flash and a ring across its lanes, and a big fountain of
## sparks from its middle, on top of each note's own burst.
func _power_burst(chord: Dictionary) -> void:
	var x: float = (float(chord["left"]) + float(chord["right"])) * 0.5
	var width: float = float(chord["right"]) - float(chord["left"]) + KEY_WIDTH
	for flash: Dictionary in _power_flashes:
		if float(flash["t"]) >= 1.0:
			flash["t"] = 0.0
			flash["width"] = width
			(flash["plate"] as MeshInstance3D).position = Vector3(x, 0.5, -0.1)
			(flash["ring"] as MeshInstance3D).position = Vector3(x, 0.55, -0.1)
			break
	var sparks: CPUParticles3D = _power_sparks[_next_power_spark]
	_next_power_spark = (_next_power_spark + 1) % _power_sparks.size()
	sparks.position = Vector3(x, 0.5, -0.1)
	sparks.emission_box_extents = Vector3(width * 0.5, 0.1, 0.2)
	sparks.restart()
	sparks.emitting = true
	if Settings.motion:
		pulse(1.0)


func _update_beat_lines(now: float, speed: float) -> void:
	var beat: float = _chart.beat_seconds()
	# Imported songs rarely start on a downbeat at 0 s, so lines are laid from the detected first beat.
	var offset: float = _chart.beat_offset
	var index: int = int(ceil((now - offset) / beat))
	var used: int = 0
	while used < _beat_pool.size():
		var t: float = offset + float(index) * beat
		if t > now + horizon():
			break
		var line: MeshInstance3D = _beat_pool[used]
		if index >= 0:
			var bar: bool = index % _chart.beats_per_bar == 0
			line.visible = true
			line.material_override = _mat_bar if bar else _mat_beat
			line.scale = Vector3(half_width() * 2.0 + 1.0, 0.012, 0.16 if bar else 0.07)
			var z: float = road_z(t, now, speed)
			line.position = Vector3(0.0, hill_y(z) + 0.02, z)
			line.rotation.x = hill_pitch(z)
			line.visible = line.position.z > -(LENGTH + 1.0)
			used += 1
		index += 1
	for j: int in range(used, _beat_pool.size()):
		_beat_pool[j].visible = false


func _update_keys(now: float, delta: float) -> void:
	# A key lights only while its note can be hit: lit means a press now counts. It comes on at the
	# edge of the good window and brightens to its peak dead on the note, the perfect moment. (It used
	# to start glowing 0.7 s early, and a press when it lit was a guaranteed miss: playtest, 2026-11-10.)
	var hint: Dictionary = {}
	for view: NoteView in _active:
		var n: Chart.Note = view.note
		var offset: float = absf(n.t - now)
		if n.state == Chart.NoteState.PENDING and offset <= Judge.GOOD_WINDOW:
			hint[n.lane] = maxf(float(hint.get(n.lane, 0.0)), 1.0 - offset / Judge.GOOD_WINDOW)
	for lane: int in _keys:
		var key: Dictionary = _keys[lane]
		var glow: Color = _lane_color(lane)
		var mat: StandardMaterial3D = key["material"]
		key["wrong"] = maxf(float(key["wrong"]) - delta, 0.0)
		var down: bool = int(key["pressed"]) > 0
		mat.emission_enabled = true
		if float(key["wrong"]) > 0.0:
			mat.emission = COLOR_WRONG
			mat.emission_energy_multiplier = 2.2
		elif down:
			mat.emission = glow
			mat.emission_energy_multiplier = 2.0
		elif hint.has(lane):
			# Clearly on from the first hittable moment, brightest at the centre.
			mat.emission = glow
			mat.emission_energy_multiplier = 0.5 + 1.3 * float(hint[lane])
		else:
			mat.emission_energy_multiplier = 0.0
		var sink: float = 0.1 if down else 0.0
		for part: Node3D in key["parts"]:
			part.position.y = float(part.get_meta("rest_y")) - sink


func _update_bursts(delta: float) -> void:
	for burst: Dictionary in _bursts:
		var t: float = burst["t"]
		if t >= 1.0:
			continue
		t = minf(1.0, t + delta * 3.0)
		burst["t"] = t
		var ring: MeshInstance3D = burst["mesh"]
		var s: float = 0.9 + t * 2.2
		ring.scale = Vector3(s, 1.0, s)
		var mat: StandardMaterial3D = ring.material_override
		mat.albedo_color.a = 0.9 * (1.0 - t)
		ring.visible = t < 1.0


func _emissive(color: Color, energy: float, alpha: float = 1.0) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(color, alpha)
	mat.emission_enabled = true
	mat.emission = color
	mat.emission_energy_multiplier = energy
	mat.roughness = 0.35
	mat.disable_receive_shadows = true  # see _shadowless()
	if alpha < 1.0:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	return mat


## A lane's finger colour, sharps included (KeyMap.SHARP_FINGERS).
func _lane_color(lane: int) -> Color:
	return KeyMap.color_for(lane)


func _build_materials() -> void:
	for color: Color in KeyMap.FINGER_COLORS:
		_mat_heads.append(_emissive(color, 1.5))
		_mat_bodies.append(_emissive(color, 0.55, 0.72))
	# A power head keeps its finger's colour and glow: the white is in the bar and the
	# halo rim. (Lifted toward white and lit at 2.6, with the halo at 3.2, the bloom turned a chord
	# into one white smear: no finger colours, no letters.)
	for color: Color in KeyMap.FINGER_COLORS:
		_mat_heads_power.append(_emissive(color, POWER_HEAD_GLOW))
	_mat_sharp_power = _emissive(COLOR_PAINT_ODD, POWER_HEAD_GLOW)
	_mat_aura = _emissive(COLOR_POWER, POWER_AURA_GLOW, 0.85)
	_mat_aura.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_mat_chord_bar = _emissive(COLOR_POWER, POWER_BAR_GLOW)
	_mat_chord_dead = _emissive(COLOR_DEAD, 0.1, 0.7)
	_mat_sharp = _emissive(COLOR_PAINT_ODD, 1.6)
	_mat_sharp_cap = _emissive(COLOR_SHARP_CAP, 0.0)
	_mat_sharp_cap.roughness = 0.6
	if _wedges.is_empty():
		_wedges = [_wedge(1.0), _wedge(-1.0)]
	for color: Color in KeyMap.FINGER_COLORS + [COLOR_PAINT_ODD]:
		_rail_mats.append(_emissive(color, 0.8, 0.6))
	_mat_miss = _emissive(COLOR_MISS, 0.7, 0.75)
	_mat_hot = _emissive(COLOR_HOT, 3.4)
	_mat_dead = _emissive(COLOR_DEAD, 0.08, 0.6)
	_mat_beat = _emissive(Color(0.9, 0.82, 0.62), 0.12, 0.2)
	_mat_bar = _emissive(Color(1.0, 0.86, 0.55), 0.4, 0.42)


func _part(mesh: Mesh, size: Vector3, position: Vector3, material: Material) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	node.mesh = mesh
	node.scale = size
	node.position = position
	node.material_override = material
	node.set_meta("rest_y", position.y)
	add_child(node)
	return node


func _build_keyboard() -> void:
	for lane: int in KeyMap.COUNT:
		var x: float = lane_x(lane)
		var reach: bool = KeyMap.REACH.has(lane)
		var mat := StandardMaterial3D.new()
		mat.albedo_color = KEY_REACH if reach else KEY_REST
		mat.roughness = 0.4
		var parts: Array[Node3D] = []
		parts.append(_part(_box, Vector3(KEY_WIDTH * 0.92, 0.5, 2.3), Vector3(x, 0.25, 1.15), mat))
		if KeyMap.HOMING.has(lane):
			# The bump you feel on F and J, so the hands find home without looking.
			var bump := StandardMaterial3D.new()
			bump.albedo_color = Color(0.55, 0.58, 0.7)
			parts.append(_part(_box, Vector3(0.5, 0.05, 0.1), Vector3(x, 0.52, 2.05), bump))
		var label := Label3D.new()
		label.text = KeyMap.label_for(lane)
		label.font_size = 110
		label.pixel_size = 0.011
		label.modulate = Color(0.14, 0.16, 0.3) if not reach else Color(0.2, 0.24, 0.42)
		label.outline_size = 0
		label.rotation_degrees = Vector3(-90, 0, 0)
		label.shaded = false
		label.position = Vector3(x, 0.512, 1.2)
		label.set_meta("rest_y", 0.512)
		label.visible = letters
		add_child(label)
		parts.append(label)
		# A strip in the finger's colour along the key's far edge, where the notes land.
		parts.append(_part(_box, Vector3(KEY_WIDTH * 0.92, 0.04, 0.34), Vector3(x, 0.515, 0.2),
			_emissive(KeyMap.color_for(lane), 1.1)))
		_keys[lane] = {"material": mat, "pressed": 0, "wrong": 0.0, "parts": parts}
	if _chart.has_sharps():
		_build_sharp_keys()
	var line := MeshInstance3D.new()
	line.mesh = _box
	_line_mat = _emissive(Color(0.9, 0.97, 1.0), 2.6)
	line.material_override = _line_mat
	line.scale = Vector3(half_width() * 2.0 + 1.2, 0.05, 0.1)
	line.position = Vector3(0.0, 0.05, 0.0)
	add_child(line)


## Every letter a note can carry, drawn once now at the notes' size and outline: a font draws a glyph the
## first time it shows it and re-sends its whole page to the GPU, which the first sharp of a song did
## mid-song (a 1024x1024 page each, 2026-12-07). Below the road, out of every view; freed by update_view().
func _warm_letters() -> void:
	var letters_now := Label3D.new()
	letters_now.text = "WERTYUIOPASDFGHJKL;"
	letters_now.font_size = 110
	letters_now.outline_size = NOTE_LETTER_OUTLINE
	letters_now.position = Vector3(0.0, -60.0, 0.0)
	add_child(letters_now)
	_letters_warm = letters_now


## The dark keys between the home keys, set back like a piano's black keys and
## labelled with the top-row letter that plays them. Only for charts with sharps.
func _build_sharp_keys() -> void:
	for i: int in KeyMap.SHARPS.size():
		var lane: int = KeyMap.SHARP_BASE + i
		var x: float = lane_x(lane)
		var mat := StandardMaterial3D.new()
		mat.albedo_color = Color(0.12, 0.1, 0.16)
		mat.roughness = 0.5
		var parts: Array[Node3D] = []
		parts.append(_part(_box, Vector3(KEY_WIDTH * 0.5, 0.5, 1.1), Vector3(x, 0.72, 0.5), mat))
		var label := Label3D.new()
		label.text = KeyMap.label_for(lane)
		label.font_size = 96
		label.pixel_size = 0.0075
		var sides: Vector2i = KeyMap.sharp_sides(lane)
		label.modulate = KeyMap.color_for(sides.x).lerp(KeyMap.color_for(sides.y), 0.5).lerp(Color.WHITE, 0.45)
		label.outline_size = 0
		label.rotation_degrees = Vector3(-90, 0, 0)
		label.shaded = false
		label.position = Vector3(x, 0.98, 0.55)
		label.set_meta("rest_y", 0.98)
		label.visible = letters
		add_child(label)
		parts.append(label)
		# Along the far edge, as on the home keys, the colours its notes come in: its left key's on the
		# left half, its right key's on the right.
		for k: int in 2:
			var side_lane: int = sides.x if k == 0 else sides.y
			parts.append(_part(_box, Vector3(KEY_WIDTH * 0.25, 0.04, 0.22),
				Vector3(x + KEY_WIDTH * (-0.125 if k == 0 else 0.125), 0.975, 0.0),
				_emissive(KeyMap.color_for(side_lane), 1.1)))
		_keys[lane] = {"material": mat, "pressed": 0, "wrong": 0.0, "parts": parts}


## Faint lines down the road between lanes, so a note's lane reads at a distance,
## and a brighter one between G and H where the left hand ends and the right begins.
func _build_lane_guides() -> void:
	var faint := _emissive(Color(0.7, 0.8, 1.0), 0.05, 0.12)
	var split := _emissive(Color(0.9, 0.97, 1.0), 0.35, 0.3)
	# Each lane's floor carries a breath of its finger's colour all the way down the road.
	for lane: int in KeyMap.COUNT:
		var tint := MeshInstance3D.new()
		tint.mesh = _box
		# Unshaded, so the headlights and each region's own light leave it alone.
		var tint_mat := StandardMaterial3D.new()
		tint_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		tint_mat.albedo_color = Color(KeyMap.color_for(lane), LANE_TINT)
		tint_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		tint.material_override = tint_mat
		tint.scale = Vector3(KEY_WIDTH * 0.94, 0.008, LENGTH + 4.0)
		tint.position = Vector3(lane_x(lane), 0.008, -(LENGTH + 4.0) * 0.5)
		add_child(tint)
		_floor_boxes.append(tint)
	for edge: int in range(1, KeyMap.COUNT):
		var guide := MeshInstance3D.new()
		guide.mesh = _box
		var middle: bool = edge == KeyMap.COUNT / 2
		guide.material_override = split if middle else faint
		guide.scale = Vector3(0.06 if middle else 0.03, 0.01, LENGTH + 4.0)
		guide.position = Vector3(lane_x(edge) - KEY_WIDTH * 0.5, 0.012, -(LENGTH + 4.0) * 0.5)
		add_child(guide)
		_floor_boxes.append(guide)
		# The line a sharp rides down: lit as its rail while one is on the road (_update_rails()).
		if _chart.has_sharps():
			guide.set_meta("rest_material", guide.material_override)
			guide.set_meta("rest_width", guide.scale.x)
			_guides[edge] = guide


func _build_effects() -> void:
	var torus := TorusMesh.new()
	torus.inner_radius = 0.34
	torus.outer_radius = 0.5
	for i: int in 16:
		var ring := MeshInstance3D.new()
		ring.mesh = torus
		ring.visible = false
		var mat := _emissive(Color.WHITE, 3.0, 0.9)
		mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		ring.material_override = mat
		add_child(ring)
		_bursts.append({"mesh": ring, "t": 1.0})
	var spark_mesh := SphereMesh.new()
	spark_mesh.radius = 0.05
	spark_mesh.height = 0.1
	spark_mesh.radial_segments = 6
	spark_mesh.rings = 3
	var spark_mat := StandardMaterial3D.new()
	spark_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	spark_mat.vertex_color_use_as_albedo = true
	spark_mesh.material = spark_mat
	for i: int in 10:
		var sparks := CPUParticles3D.new()
		sparks.mesh = spark_mesh
		sparks.emitting = false
		sparks.one_shot = true
		sparks.amount = 14
		sparks.lifetime = 0.42
		sparks.explosiveness = 1.0
		sparks.direction = Vector3(0, 1, -0.25)
		sparks.spread = 58.0
		sparks.initial_velocity_min = 3.5
		sparks.initial_velocity_max = 8.0
		sparks.gravity = Vector3(0, -22, 0)
		add_child(sparks)
		_sparks.append(sparks)
	for i: int in 3:
		var plate := MeshInstance3D.new()
		plate.mesh = _box
		plate.visible = false
		var plate_mat := _emissive(COLOR_POWER, 5.0, 0.9)
		plate_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		plate_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		plate.material_override = plate_mat
		add_child(plate)
		var ring := MeshInstance3D.new()
		ring.mesh = torus
		ring.visible = false
		var ring_mat := _emissive(COLOR_POWER, 5.0, 0.9)
		ring_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		ring.material_override = ring_mat
		add_child(ring)
		_power_flashes.append({"plate": plate, "ring": ring, "t": 1.0, "width": 1.0})
		var fountain := CPUParticles3D.new()
		fountain.mesh = spark_mesh
		fountain.emitting = false
		fountain.one_shot = true
		fountain.amount = 48
		fountain.lifetime = 0.6
		fountain.explosiveness = 1.0
		fountain.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
		fountain.direction = Vector3(0, 1, -0.2)
		fountain.spread = 40.0
		fountain.initial_velocity_min = 6.0
		fountain.initial_velocity_max = 12.0
		fountain.gravity = Vector3(0, -24, 0)
		fountain.scale_amount_min = 1.2
		fountain.scale_amount_max = 2.0
		fountain.color = Color(1.0, 0.97, 0.88)
		add_child(fountain)
		_power_sparks.append(fountain)
	_hold_light = OmniLight3D.new()
	_hold_light.light_color = Color(0.85, 0.95, 1.0)
	_hold_light.light_energy = 3.5
	_hold_light.omni_range = 9.0
	_hold_light.position = Vector3(0, 1.4, -0.6)
	_hold_light.visible = false
	add_child(_hold_light)


# ---------------------------------------------------------------- road motion (battle items)

## The chart this road draws (ItemNotes makes a Hailstorm or a Minefield from it).
func chart() -> Chart:
	return _chart


## Seconds ahead of `now` that notes are made ready (spawn_margin), hidden until the road shows them.
func horizon() -> float:
	return lookahead * spawn_margin + 0.4


## The first song time past the road's far end as it stands at `now`: where a battle item's notes start
## (ItemEffects), so they roll in from the end like any note. Not a fixed lookahead: with a Yo-Yo slowing
## the road, notes a few seconds off are already part-way up it, and an item's notes popped in there.
func first_unseen(now: float) -> float:
	var speed: float = units_per_second()
	var t: float = now + lookahead * 0.5
	while t < now + horizon() and road_z(t, now, speed) > -(LENGTH + 1.0):
		t += 0.05
	return t


## The song time this road last drew (ItemEffects starts its items from it).
func song_now() -> float:
	return _now


## How far up the road (negative: ahead of the hit line) song time t is at song time `now`.
func road_z(t: float, now: float, speed: float) -> float:
	return -(_warped(t) - _warped(now)) * speed


## Yo-Yo from `now` for `seconds`: the road's speed swings round 1 (WARP_DEPTH, WARP_PERIOD), easing in
## and out. A table of the road's time against song time, so every note still crosses the line on its
## beat and the road never runs backwards (its speed stays above 1 - WARP_DEPTH).
func start_warp(now: float, seconds: float) -> void:
	_warp_base = _warped(now) - now
	_warp_from = now
	_warp_until = now + seconds
	var steps: int = int(ceil(seconds / WARP_STEP)) + 2
	_warp_table.resize(steps)
	var acc: float = 0.0
	for i: int in steps:
		_warp_table[i] = acc
		var u: float = float(i) * WARP_STEP
		var env: float = clampf(minf(u, seconds - u) / WARP_EASE, 0.0, 1.0)
		env = env * env * (3.0 - 2.0 * env)
		acc += WARP_DEPTH * env * sin(TAU * u / WARP_PERIOD) * WARP_STEP


## _warped() backwards: the song time whose road time is w. By halving, as the road time only ever rises.
func _unwarped(w: float) -> float:
	if _warp_table.is_empty():
		return w
	var lo: float = w - _warp_base - 4.0
	var hi: float = w - _warp_base + 4.0
	for i: int in 22:
		var mid: float = (lo + hi) * 0.5
		if _warped(mid) < w:
			lo = mid
		else:
			hi = mid
	return (lo + hi) * 0.5


func _warped(t: float) -> float:
	if _warp_table.is_empty():
		return t
	var x: float = (t - _warp_from) / WARP_STEP
	if x <= 0.0:
		return t + _warp_base
	var last: int = _warp_table.size() - 1
	if x >= float(last):
		return t + _warp_base + _warp_table[last]
	var i: int = int(x)
	return t + _warp_base + lerpf(_warp_table[i], _warp_table[i + 1], x - float(i))


## Whether the track bends (hills or Pinball), so hold bodies are drawn in pieces.
func bent() -> bool:
	return hills > 0.001 or pinball > 0.001


## Pinball: where a note of lane-centre x stands `tau` seconds before the line. It runs diagonally across
## the road (each note time its own way, so a chord's notes go together), bounces off the sides, and eases
## back into its lane by PINBALL_SETTLE.
func bounce_x(x: float, tau: float, key: float) -> float:
	if pinball <= 0.0 or tau <= PINBALL_SETTLE:
		return x
	var k: float = clampf((tau - PINBALL_SETTLE) / PINBALL_EASE, 0.0, 1.0)
	k = k * k * (3.0 - 2.0 * k) * pinball
	var edge: float = half_width() - KEY_WIDTH * 0.5
	var span: float = edge * 2.0
	var dir: float = 1.0 if int(floor(key * 7.31)) % 2 == 0 else -1.0
	var m: float = fposmod(x + edge + dir * PINBALL_SPEED * (tau - PINBALL_SETTLE), span * 2.0)
	return lerpf(x, (m if m <= span else span * 2.0 - m) - edge, k)


## Rollercoaster: the track's height at road distance z. The hills ride with the road (_scroll), so a note
## keeps its place on them; flat near the keys.
func hill_y(z: float) -> float:
	if hills <= 0.0 or z > -HILL_FLAT:
		return 0.0
	var a: float = clampf((-z - HILL_FLAT) / (HILL_FULL - HILL_FLAT), 0.0, 1.0)
	a = a * a * (3.0 - 2.0 * a)
	return HILL_HEIGHT * hills * a * (0.5 - 0.5 * cos(TAU * (z - _scroll) / HILL_WAVELENGTH))


## The track's lean at z (radians about X: positive when it climbs away from the keys).
func hill_pitch(z: float) -> float:
	if hills <= 0.0:
		return 0.0
	return atan((hill_y(z - 0.1) - hill_y(z + 0.1)) / 0.2)


## A hold's body from road distance `near` to `z_tail` in straight pieces along the bent track.
func _bend_body(n: Chart.Note, now: float, speed: float, near: float, z_tail: float, mat: Material) -> void:
	var far: float = maxf(z_tail, -(LENGTH + 1.0))
	if fog_depth > 0.0:
		far = maxf(far, -fog_depth)
	if near - far < 0.02:
		return
	var count: int = clampi(int(ceil((near - far) / 2.0)), 1, 14)
	var width: float = KEY_WIDTH * (0.5 if KeyMap.is_sharp(n.lane) else 0.84) * 0.46
	var prev: Vector3 = _body_point(n, now, speed, near)
	for k: int in range(1, count + 1):
		var point: Vector3 = _body_point(n, now, speed, lerpf(near, far, float(k) / float(count)))
		var step: Vector3 = point - prev
		var length: float = step.length()
		if length > 0.001:
			var piece: MeshInstance3D = _take_segment()
			var basis: Basis = Basis.looking_at(step / length, Vector3.UP) * Basis.from_scale(Vector3(width, 0.14, length + 0.04))
			piece.transform = Transform3D(basis, (prev + point) * 0.5)
			piece.material_override = mat
			piece.visible = true
		prev = point


func _body_point(n: Chart.Note, now: float, speed: float, z: float) -> Vector3:
	# The song time at z, through the Yo-Yo's warp, so a Pinball bounces each piece in time with its head.
	var t: float = _unwarped(_warped(now) - z / speed)
	return Vector3(bounce_x(lane_x(n.lane), t - now, n.t), hill_y(z) + 0.09, z)


func _take_segment() -> MeshInstance3D:
	if _seg_used >= _segments.size():
		var piece := MeshInstance3D.new()
		piece.mesh = _box
		piece.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(piece)
		_segments.append(piece)
	_seg_used += 1
	return _segments[_seg_used - 1]


## While the track has hills, strips that follow them stand in for the flat lane floors and lines (each in
## its box's current material and width, so the sharps' rails still light); the boxes come back after.
func _update_floor() -> void:
	var bend: bool = hills > 0.001
	if not bend and not _floor_bent:
		return
	_floor_bent = bend
	for i: int in _floor_boxes.size():
		var box: MeshInstance3D = _floor_boxes[i]
		var strip: MeshInstance3D = _floor_strips[i]
		box.visible = not bend
		strip.visible = bend
		if not bend:
			continue
		_strip(strip.mesh, box.position.x, box.scale.x * 0.5, box.position.y + box.scale.y * 0.5, 0.0)
		strip.material_override = box.material_override
	_deck.visible = bend
	for edge: MeshInstance3D in _deck_edges:
		edge.visible = bend
	if bend:
		_strip(_deck.mesh, 0.0, half_width() + 0.25, -0.01, -0.7)
		for i: int in _deck_edges.size():
			_strip(_deck_edges[i].mesh, (half_width() + 0.25) * (-1.0 if i == 0 else 1.0), 0.09, 0.03, -0.7)


## The coaster deck, its edges and the lane strips, made with the road (hidden) so their shaders are
## compiled before the first Rollercoaster, not in its first frame.
func _build_deck() -> void:
	_deck = MeshInstance3D.new()
	_deck.mesh = ArrayMesh.new()
	var deck_mat := StandardMaterial3D.new()
	deck_mat.albedo_color = Color(0.05, 0.055, 0.085)
	deck_mat.roughness = 0.55
	deck_mat.metallic = 0.3
	deck_mat.disable_receive_shadows = true
	_deck.material_override = deck_mat
	_deck.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_deck.visible = false
	add_child(_deck)
	var edge_mat := _emissive(Color(0.55, 0.95, 1.0), 2.2)
	edge_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	for side: int in 2:
		var edge := MeshInstance3D.new()
		edge.mesh = ArrayMesh.new()
		edge.material_override = edge_mat
		edge.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		edge.visible = false
		add_child(edge)
		_deck_edges.append(edge)
	for box: MeshInstance3D in _floor_boxes:
		var strip := MeshInstance3D.new()
		strip.mesh = ArrayMesh.new()
		strip.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		strip.visible = false
		add_child(strip)
		_floor_strips.append(strip)


## A flat ribbon centred on x, half its width wide, lifted `lift` over the track, from z_start up the road.
func _strip(mesh: ArrayMesh, x: float, half: float, lift: float, z_start: float) -> void:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var indices := PackedInt32Array()
	var rows: int = 40
	for r: int in rows + 1:
		var z: float = lerpf(z_start, -(LENGTH + 4.0), float(r) / float(rows))
		var y: float = hill_y(z) + lift
		var lean: float = hill_pitch(z)
		var normal := Vector3(0.0, cos(lean), sin(lean))
		verts.append(Vector3(x - half, y, z))
		verts.append(Vector3(x + half, y, z))
		normals.append(normal)
		normals.append(normal)
		if r > 0:
			var b: int = r * 2
			# Clockwise seen from above: Godot's front face.
			indices.append_array([b - 2, b, b - 1, b - 1, b, b + 1])
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.clear_surfaces()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)


# ---------------------------------------------------------------- battle items' notes

## Hailstorm notes and mines join the road (ItemNotes): they roll in from the far end like any note.
func add_extras(added: Array[Chart.Note]) -> void:
	_extras_pending.append_array(added)
	_extras_pending.sort_custom(func(a: Chart.Note, b: Chart.Note) -> bool: return a.t < b.t)


## A mine's look, made once: a dark spiked ball with a red band that blinks, nothing like a note's
## coloured block, so it reads at a glance as the thing not to press.
func _build_mines() -> void:
	_mine_ball = SphereMesh.new()
	_mine_ball.radius = 0.42
	_mine_ball.height = 0.84
	_mine_ball.radial_segments = 14
	_mine_ball.rings = 7
	_mine_spike = CylinderMesh.new()
	_mine_spike.top_radius = 0.0
	_mine_spike.bottom_radius = 0.11
	_mine_spike.height = 0.34
	_mine_spike.radial_segments = 6
	_mine_spike.rings = 1
	_mine_band = TorusMesh.new()
	_mine_band.inner_radius = 0.38
	_mine_band.outer_radius = 0.5
	_mine_band.rings = 16
	_mine_band.ring_segments = 6
	_mat_mine = StandardMaterial3D.new()
	_mat_mine.albedo_color = Color(0.07, 0.07, 0.09)
	_mat_mine.metallic = 0.7
	_mat_mine.roughness = 0.32
	_mat_mine.emission_enabled = true
	_mat_mine.emission = Color(0.35, 0.05, 0.05)
	_mat_mine.emission_energy_multiplier = 0.35
	_mat_mine.disable_receive_shadows = true
	_mat_mine_band = _emissive(Color(1.0, 0.16, 0.12), 3.0)
	_mat_mine_band.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	# One kept hidden from the start, so its shaders are compiled with the road's (_keep_shaders()).
	_mine_pool.append(_make_mine())


func _make_mine() -> Node3D:
	var root := Node3D.new()
	var ball := MeshInstance3D.new()
	ball.mesh = _mine_ball
	ball.material_override = _mat_mine
	root.add_child(ball)
	for dir: Vector3 in [Vector3.UP, Vector3.LEFT, Vector3.RIGHT, Vector3.FORWARD, Vector3.BACK,
			Vector3(0.7, 0.7, 0.0), Vector3(-0.7, 0.7, 0.0), Vector3(0.0, 0.7, 0.7), Vector3(0.0, 0.7, -0.7)]:
		var spike := MeshInstance3D.new()
		spike.mesh = _mine_spike
		spike.material_override = _mat_mine
		var up: Vector3 = dir.normalized()
		var side: Vector3 = Vector3.RIGHT if absf(up.dot(Vector3.RIGHT)) < 0.9 else Vector3.FORWARD
		var x_axis: Vector3 = side.cross(up).normalized()
		spike.transform = Transform3D(Basis(x_axis, up, x_axis.cross(up)), up * 0.5)
		root.add_child(spike)
	var band := MeshInstance3D.new()
	band.mesh = _mine_band
	band.material_override = _mat_mine_band
	root.add_child(band)
	# A third bigger than its parts: at the far end a mine was a red speck.
	root.scale = Vector3.ONE * 1.3
	root.visible = false
	add_child(root)
	_shadowless(root)
	return root


func _acquire_mine(n: Chart.Note) -> void:
	var root: Node3D = _mine_pool.pop_back() if not _mine_pool.is_empty() else _make_mine()
	_mines.append({"note": n, "root": root})


func _drop_mine(mine: Dictionary) -> void:
	var root: Node3D = mine["root"]
	root.visible = false
	_mine_pool.append(root)


func _update_mines(now: float, speed: float, delta: float) -> void:
	if _mines.is_empty():
		return
	_mat_mine_band.emission_energy_multiplier = 1.6 + 2.4 * (0.5 + 0.5 * sin(now * TAU * 2.5))
	var i: int = _mines.size() - 1
	while i >= 0:
		var mine: Dictionary = _mines[i]
		var n: Chart.Note = mine["note"]
		var root: Node3D = mine["root"]
		if n.state == Chart.NoteState.HIT:
			# Set off: a red blast on its key, and gone.
			flash_wrong(n.lane)
			_blast(lane_x(n.lane), Color(1.0, 0.3, 0.12))
			_drop_mine(mine)
			_mines.remove_at(i)
		elif n.t < now - 0.6:
			_drop_mine(mine)
			_mines.remove_at(i)
		else:
			var z: float = road_z(n.t, now, speed)
			root.position = Vector3(bounce_x(lane_x(n.lane), n.t - now, n.t), hill_y(z) + 0.62, z - HEAD_LENGTH * 0.5)
			root.rotation.y += delta * 1.6
			root.visible = z > -(LENGTH + 1.0) and not (fog_depth > 0.0 and z < -fog_depth)
		i -= 1


## A ring and sparks at the hit line in `color` (a mine going off).
func _blast(x: float, color: Color) -> void:
	for burst: Dictionary in _bursts:
		if float(burst["t"]) >= 1.0:
			burst["t"] = 0.0
			var ring: MeshInstance3D = burst["mesh"]
			ring.position = Vector3(x, 0.35, -0.2)
			var mat: StandardMaterial3D = ring.material_override
			mat.albedo_color = color
			mat.emission = color
			ring.visible = true
			break
	var sparks: CPUParticles3D = _sparks[_next_spark]
	_next_spark = (_next_spark + 1) % _sparks.size()
	sparks.position = Vector3(x, 0.4, -0.1)
	sparks.color = color
	sparks.restart()
	sparks.emitting = true
