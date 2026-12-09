class_name BattleSpectate
extends Node
## Watching a rival's run, full screen, after you run out of gas in a battle (Evan, 2026-12-02: "right
## now you die and watch and hear nothing. should make you view full screen one of your opponents. and
## let you click between them. should hear same they do").
##
## The race's road on your own screen, in the region's world, plays the watched rival's run from their
## reports (RivalReplay, as their panel's miniature does), DELAY behind the race so their hits have
## arrived before their notes reach the line. The song plays at that same moment, and its melody stem
## opens and closes on their hits as it does for them (PlaySession's lead gate): you hear what they
## hear. Attacks sent at them land on this road too (ItemEffects, with no judge of yours to touch).
##
## Along the top: who you're watching (place, score, combo, gas), and a tab for each rival; click one,
## or press 1 2 3 or the arrows. When the one you watch finishes or runs out, the view moves to the
## next still driving; when nobody is, `done` (main.gd shows the standings). Escape shows the
## standings at once. main.gd owns the keys (key()) and frees this when the screen changes.

## Nobody is left driving: show the standings.
signal done

## Seconds behind the race: a little more than the panels' (RivalHighway.DELAY), as a full-size road
## shows a late report more plainly.
const DELAY := 0.45
## After the watched rival stops, the view holds on them this long before moving on.
const SWITCH_AFTER := 1.6

var watching: int = 0
var _stage: Stage
var _chart_path: String = ""
var _level: String = "normal"
var _theme: String = ""
## Race song time 0 on this computer's clock (Time.get_ticks_usec()), and the race's speed.
var _zero_usec: int = 0
var _speed: float = 1.0
var _sfx: Dictionary = {}
var _chart: Chart
var _highway: Highway
var _replay: RivalReplay
var _effects: ItemEffects
var _backing: AudioStreamPlayer
var _lead: AudioStreamPlayer
var _clock: SongClock
var _lead_open_until: float = -INF
var _gate: float = 0.0
var _seen_at: int = -1
var _stopped_for: float = 0.0
var _hud: CanvasLayer
var _name: Label
var _line: Label
var _gas: ColorRect
var _tabs: Control
var _tabs_shown: Array = []


## `zero_usec`: the race's song time 0 on this computer's clock; `my_line`: your own run, in a line.
func setup(stage: Stage, chart_path: String, level: String, theme: String, zero_usec: int, speed: float,
		offset: float, sfx: Dictionary, my_line: String) -> void:
	_stage = stage
	_chart_path = chart_path
	_level = level
	_theme = theme
	_zero_usec = zero_usec
	_speed = speed
	_sfx = sfx
	_build_hud(my_line)
	# The song, from where the view is: the same two stems the racers play.
	var source: Chart = Chart.load_file(chart_path, level)
	_backing = _make_player(source.backing_path, 0.0)
	_lead = _make_player(source.lead_path, -80.0)
	_backing.pitch_scale = _speed
	_lead.pitch_scale = _speed
	Settings.set_practice_speed(_speed)
	_clock = SongClock.new(_backing, _lead)
	_clock.offset = offset
	_clock.speed = _speed
	_clock.pad = source.audio_pad
	_clock.start_from(race_now() - DELAY)
	_stage.world.settle()
	_stage.world.set_target_speed(1.0)
	_stage.world.set_headlight_level(1.0)
	watch(_first_driving())


func _exit_tree() -> void:
	if _clock:
		_clock.stop()
	if _speed != 1.0:
		Settings.set_practice_speed(1.0)
	if is_instance_valid(_stage) and _stage.world:
		_stage.world.set_heat(0.0)


## The race's song time now.
func race_now() -> float:
	return float(Time.get_ticks_usec() - _zero_usec) / 1000000.0 * _speed


## Watch this racer: a fresh road with the race's notes, their run from here on.
func watch(peer: int) -> void:
	if peer == 0:
		return
	watching = peer
	_stopped_for = 0.0
	_chart = Chart.load_file(_chart_path, _level)
	_highway = _stage.show_chart(_theme, _chart)
	_highway.reset_run()
	_replay = RivalReplay.new(_chart, _highway)
	_replay.note_hit.connect(_on_hit)
	var entry: Dictionary = Battle.live.get(peer, {})
	var view_now: float = _clock.now() if _clock else race_now() - DELAY
	# The latest report's own hits are on notes still ahead of the view (it runs DELAY behind): count
	# the hits before it as seen, and let _process read it again so those notes land as hits.
	var lanes_in_report: int = 0
	var mask: int = int(entry.get("hit_lanes", 0))
	while mask != 0:
		lanes_in_report += mask & 1
		mask >>= 1
	_replay.skip_to(view_now, maxi(int(entry.get("hits", 0)) - lanes_in_report, 0))
	_seen_at = -2
	_lead_open_until = -INF
	# Out of the tree now, not at the frame's end: its _exit_tree puts the region's fog back before the
	# new one reads it as the baseline (or a Fog Bank's haze stayed for the whole view; review 2026-12-02).
	if _effects and is_instance_valid(_effects):
		remove_child(_effects)
		_effects.queue_free()
	_effects = ItemEffects.new()
	add_child(_effects)
	_effects.setup(_stage, _highway, null, _hud)
	_tabs_shown = []
	_refresh_hud()


## The next racer still driving, `step` along the panel order (1 or -1).
func cycle(step: int) -> void:
	var order: Array = _rivals()
	if order.is_empty():
		return
	var at: int = order.find(watching)
	for i: int in range(1, order.size() + 1):
		var peer: int = int(order[wrapi(at + step * i, 0, order.size())])
		if _driving(peer):
			if peer != watching:
				_play_ui()
				watch(peer)
			return


## 1, 2 or 3: the rival in that tab.
func watch_index(index: int) -> void:
	var order: Array = _rivals()
	if index < order.size() and _driving(int(order[index])) and int(order[index]) != watching:
		_play_ui()
		watch(int(order[index]))


## Someone used an item: on the watched rival's road it lands here too, as it does on theirs.
func item_sent(from: int, to: int, item: String, from_name: String) -> void:
	if _effects == null:
		return
	if to != watching:
		_effects.feed("%s → %s" % [from_name, RivalBar.short_name(Battle.name_of(to)).to_upper()], item, false)
		return
	if from == to:
		_effects.apply(item)
		_effects.feed("%s · %s" % [from_name, BattleItems.item_name(item)], item, false)
	elif _effects.receive(item):
		_play("item_hit")
		_effects.announce(item, RivalBar.short_name(Battle.name_of(from)))
		_effects.feed("%s → %s" % [from_name, RivalBar.short_name(Battle.name_of(to)).to_upper()], item, true)
	else:
		_play("item_block")
		_effects.feed("BLOCKED · %s" % from_name, "shield", true)


func _process(delta: float) -> void:
	if _clock == null or _replay == null:
		return
	_clock.update()
	var now: float = _clock.now()
	var entry: Dictionary = Battle.live.get(watching, {})
	if int(entry.get("at", -1)) != _seen_at:
		_seen_at = int(entry.get("at", -1))
		_replay.report(int(entry.get("hit_lanes", 0)), int(entry.get("miss_lanes", 0)), int(entry.get("hits", 0)), now + DELAY)
	_replay.advance(now, delta)
	# Their melody: open on a hit until the next note's window closes, or while a hold is held.
	var open: bool = _replay.holding() or now < _lead_open_until
	_gate = move_toward(_gate, 1.0 if open else 0.0, delta / (0.012 if open else 0.06))
	_lead.volume_db = linear_to_db(maxf(_gate, 0.0001)) + PlaySession.LEAD_BOOST_DB
	_stage.world.set_heat(clampf(float(entry.get("combo", 0)) / PlaySession.HEAT_COMBO, 0.0, 1.0))
	if not _driving(watching):
		_stopped_for += delta
		if _stopped_for >= SWITCH_AFTER:
			var next: int = _first_driving()
			if next == 0:
				set_process(false)
				done.emit()
				return
			watch(next)
	_refresh_hud()


func _on_hit(n: Chart.Note) -> void:
	var i: int = _chart.notes.find(n)
	var until: float = n.end_time() + 3.0
	if i >= 0 and i + 1 < _chart.notes.size():
		until = _chart.notes[i + 1].t + Judge.GOOD_WINDOW
	_lead_open_until = maxf(_lead_open_until, until)


## The other racers, best first (the order their tabs and panels show).
func _rivals() -> Array:
	var out: Array = []
	for row: Dictionary in Battle.standings():
		if not bool(row["me"]):
			out.append(int(row["peer"]))
	return out


func _driving(peer: int) -> bool:
	return int((Battle.live.get(peer, {}) as Dictionary).get("state", Battle.STATE_LEFT)) == Battle.STATE_DRIVING


## The best-placed rival still driving, or 0.
func _first_driving() -> int:
	for peer: int in _rivals():
		if _driving(peer):
			return peer
	return 0


# ---------------------------------------------------------------- the HUD

func _build_hud(my_line: String) -> void:
	_hud = CanvasLayer.new()
	_hud.layer = 1
	add_child(_hud)
	# A frame round the whole screen in the region's accent: this is someone else's road, not yours
	# (graphics review 1: the small caption alone didn't say "spectating").
	var frame := Panel.new()
	var frame_box := StyleBoxFlat.new()
	frame_box.bg_color = Color(0, 0, 0, 0)
	frame_box.set_border_width_all(6)
	frame_box.border_color = Color(Ui.ACCENT, 0.7)
	frame.add_theme_stylebox_override("panel", frame_box)
	frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud.add_child(frame)
	var card := Ui.card(true)
	Ui.anchor(card, 0.5, 0.0, 0.5, 0.0, -340, 34, 340, 156)
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud.add_child(card)
	# SPECTATING on a filled badge over the card's top edge, so the mode reads before the name
	# (graphics review 2: as a caption inside the card, the name read first).
	var badge := Panel.new()
	var badge_box := StyleBoxFlat.new()
	badge_box.bg_color = Ui.ACCENT
	badge_box.set_corner_radius_all(10)
	badge.add_theme_stylebox_override("panel", badge_box)
	badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	Ui.anchor(badge, 0.5, 0.0, 0.5, 0.0, -130, 14, 130, 52)
	_hud.add_child(badge)
	var caption := Ui.caption("SPECTATING", 26, Color(0.04, 0.03, 0.06), HORIZONTAL_ALIGNMENT_CENTER)
	caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(caption, 0.0, 0.0, 1.0, 1.0, 0, 0, 0, 0, HORIZONTAL_ALIGNMENT_CENTER)
	badge.add_child(caption)
	_name = Ui.heading("", 44, Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	_name.clip_text = true
	_name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	Ui.anchor(_name, 0.0, 0.0, 1.0, 0.0, 20, 20, -20, 72, HORIZONTAL_ALIGNMENT_CENTER)
	card.add_child(_name)
	_line = Ui.label("", 29, Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(_line, 0.0, 0.0, 1.0, 0.0, 20, 70, -20, 104, HORIZONTAL_ALIGNMENT_CENTER)
	card.add_child(_line)
	var gas_track := ColorRect.new()
	gas_track.color = Color(1, 1, 1, 0.1)
	gas_track.mouse_filter = Control.MOUSE_FILTER_IGNORE
	Ui.anchor(gas_track, 0.0, 1.0, 1.0, 1.0, 24, -11, -24, -6)
	card.add_child(gas_track)
	_gas = ColorRect.new()
	_gas.anchor_bottom = 1.0
	_gas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	gas_track.add_child(_gas)
	_tabs = Control.new()
	_tabs.mouse_filter = Control.MOUSE_FILTER_IGNORE
	Ui.anchor(_tabs, 0.0, 0.0, 1.0, 0.0, 0, 168, 0, 222)
	_hud.add_child(_tabs)
	# Your own run, top left, where your combo and gas were: on a card, so it holds over a busy sky.
	var mine_card := Ui.card(false)
	Ui.anchor(mine_card, 0.0, 0.0, 0.0, 0.0, 28, 24, 330, 76)
	mine_card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud.add_child(mine_card)
	var mine := Ui.label(my_line, 26, Ui.WARM)
	mine.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.shrink_to_fit(mine, 270.0, 16)
	Ui.anchor(mine, 0.0, 0.0, 1.0, 1.0, 16, 0, -12, 0)
	mine_card.add_child(mine)
	# The host can end the song from here too (main.gd _spectate_key; 2026-12-08).
	var hint := Ui.caption("1 2 3  OR  ← →   SWITCH DRIVER        CLICK A NAME        %s%s   STANDINGS"
		% ["X   END THE SONG        " if Battle.is_host() else "", Ui.back_key()], 27, Ui.ACCENT, HORIZONTAL_ALIGNMENT_CENTER)
	hint.add_theme_constant_override("outline_size", 6)
	hint.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	Ui.shrink_to_fit(hint, Ui.DESIGN_WIDTH - 80.0, 14)
	Ui.anchor(hint, 0.0, 1.0, 1.0, 1.0, 40, -64, -40, -26, HORIZONTAL_ALIGNMENT_CENTER)
	_hud.add_child(hint)


func _refresh_hud() -> void:
	var rows: Array = Battle.standings()
	var entry: Dictionary = Battle.live.get(watching, {})
	var place: int = 0
	for i: int in rows.size():
		if int(rows[i]["peer"]) == watching:
			place = i
	var shown: String = RivalBar.short_name(Battle.name_of(watching)).to_upper()
	if _name.text != shown:
		_name.text = shown
	var state: int = int(entry.get("state", Battle.STATE_LEFT))
	var line: String = "%s  ·  %s  ·  combo %d" % [RivalBar.ORDINALS[mini(place, 3)], RivalBar._num(int(entry.get("score", 0))),
		int(entry.get("combo", 0))]
	if state != Battle.STATE_DRIVING:
		line = {Battle.STATE_OUT: "OUT OF GAS", Battle.STATE_DONE: "FINISHED", Battle.STATE_LEFT: "LEFT"}.get(state, "") \
			+ "  ·  " + RivalBar._num(int(entry.get("score", 0)))
	if _line.text != line:
		_line.text = line
	var fuel: float = clampf(float(entry.get("fuel", 1.0)), 0.0, 1.0)
	_gas.anchor_right = fuel
	_gas.color = Color(1.0, 0.3, 0.3) if fuel < 0.3 else Color(1.0, 0.76, 0.32)
	# The tabs: one per rival, in place order; redrawn only when something on them changed.
	var tabs: Array = []
	for peer: int in _rivals():
		tabs.append([peer, RivalBar.short_name(Battle.name_of(peer)), _driving(peer), peer == watching])
	if tabs == _tabs_shown:
		return
	_tabs_shown = tabs
	for child: Node in _tabs.get_children():
		child.queue_free()
	# One rival: their tab would only say their name again (graphics review 2).
	if tabs.size() < 2:
		return
	var w: float = 230.0
	var gap: float = 14.0
	var left: float = -(tabs.size() * w + maxf(tabs.size() - 1, 0) * gap) * 0.5
	for i: int in tabs.size():
		var tab: Array = tabs[i]
		var x: float = left + i * (w + gap)
		var chip := Ui.card(bool(tab[3]))
		Ui.anchor(chip, 0.5, 0.0, 0.5, 0.0, x, 0, x + w, 50)
		if not bool(tab[2]):
			chip.modulate.a = 0.45
			chip.mouse_filter = Control.MOUSE_FILTER_IGNORE
		else:
			chip.mouse_filter = Control.MOUSE_FILTER_STOP
			chip.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			var peer: int = int(tab[0])
			chip.gui_input.connect(func(e: InputEvent) -> void:
				if e is InputEventMouseButton and e.pressed and (e as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
					if peer != watching:
						_play_ui()
						watch(peer))
		_tabs.add_child(chip)
		var key := Ui.caption(str(i + 1), 20, Ui.ACCENT)
		key.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		Ui.anchor(key, 0.0, 0.0, 0.0, 1.0, 14, 0, 40, 0)
		chip.add_child(key)
		var label := Ui.label(str(tab[1]) + ("" if bool(tab[2]) else "  · out"), 22, Ui.TEXT)
		label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		Ui.shrink_to_fit(label, w - 60.0, 14)
		Ui.anchor(label, 0.0, 0.0, 1.0, 1.0, 44, 0, -10, 0)
		chip.add_child(label)


# ---------------------------------------------------------------- sound

func _make_player(path: String, volume_db: float) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	player.stream = PlaySession._load_stem(path)
	player.volume_db = volume_db
	player.bus = Settings.BUS_STEMS
	add_child(player)
	return player


func _play(name: String) -> void:
	if _sfx.has(name):
		(_sfx[name] as AudioStreamPlayer).play()


func _play_ui() -> void:
	_play("ui")
