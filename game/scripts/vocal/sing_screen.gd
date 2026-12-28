class_name SingScreen
extends Control
## Sing mode: a song's vocal part on a Rock Band-style lane, sung into the microphone, with no drive.
##
## Opened with main.gd --screen=sing --song=ID on a song that has a vocal chart (VocalChart.available).
## (On the route, V ticks singing on for the drive instead: PlaySession lays the same lane over the
## road.) The band plays without the voice (the chart's backing stem); the original voice is the guide
## (G: quiet, loud, off). VocalPart listens and judges, VocalLane draws; this screen adds the title,
## the score, the footer and the results, and the world's reactions.
##
## --sing-bot=guide routes the guide vocal into the microphone's bus instead of the speakers, so the
## original singer sings it (it should rate high); --sing-bot=silent listens to an empty bus (it should
## rate nothing). --quit-after-sing quits once the results are up, and --sing-from=SECONDS starts
## partway in. A bot run prints its progress every ten seconds and one line at the end: "SING result ...".

signal closed

const LEAD_IN := 3.0
const GREEN := VocalLane.GREEN
const GUIDE_LEVELS: Array = [["QUIET", -12.0], ["LOUD", -3.0], ["OFF", -80.0]]

## Kept between songs this session.
static var guide_level: int = 0

var song: Dictionary = {}
var difficulty: String = "normal"
var world: ThemeWorld
var bot: String = ""
var quit_when_done: bool = false
## Starts the song this far in (--sing-from, for checks; the lines before it rate MESSY).
var start_at: float = 0.0

var _chart: VocalChart
var _part: VocalPart
var _lane: VocalLane
var _overlay: Control
var _clock: SongClock
var _backing: AudioStreamPlayer
var _vocal: AudioStreamPlayer
var _last_beat: int = -1
var _faltering: bool = false
var _result: Dictionary = {}
var _error: String = ""
var _logged_at: float = -1.0
## The song time the run ended at (the lane stays there behind the results).
var _final_t: float = 0.0


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_part = VocalPart.new()
	_part.bot = bot
	_part.rated.connect(_on_rated)
	add_child(_part)
	_lane = VocalLane.new()
	_lane.part = _part
	_lane.now_source = _now
	_lane.show_lines = true
	add_child(_lane)
	# Over the lane: the footer and the results.
	_overlay = Control.new()
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay.draw.connect(_draw_overlay)
	add_child(_overlay)
	_begin()


func _exit_tree() -> void:
	_stop_audio()


func _begin() -> void:
	_stop_audio()
	_result = {}
	_final_t = 0.0
	_last_beat = -1
	_faltering = false
	_lane.clear_effects()
	_chart = VocalChart.load_file(VocalChart.path_for(str(song.get("id", ""))))
	if _chart == null:
		_error = "No vocal chart for this song."
		return
	if not _chart.has_stems():
		_error = "Sing mode's own audio for this song isn't in this copy of the game."
		return
	_part.reset(_chart, difficulty)
	_backing = _player(_chart.backing_path, 0.0, Settings.BUS_STEMS)
	_vocal = _player(_chart.vocal_path, float(GUIDE_LEVELS[guide_level][1]), Settings.BUS_STEMS)
	if bot == "guide":
		# The guide becomes the singer: into the mic's bus, heard and captured as a voice would be.
		_vocal.bus = MicInput.BUS
		_vocal.volume_db = 0.0
	elif bot == "silent":
		_vocal.volume_db = -80.0
	if _backing.stream == null or _vocal.stream == null:
		_error = "This song's sing stems are missing (tools/vocal/make_vocal_chart.py)."
		return
	_clock = SongClock.new(_backing, _vocal)
	_clock.offset = 0.0
	if start_at > 0.0:
		_clock.start_from(start_at)
	else:
		_clock.start(LEAD_IN)
	if world:
		world.settle()
		world.set_target_speed(1.0)
		world.set_heat(0.0)


func _player(path: String, volume_db: float, bus: String) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	if ResourceLoader.exists(path):
		player.stream = load(path)
	player.volume_db = volume_db
	player.bus = bus
	# Through Godot's mixer, also in a browser, so the bot's guide reaches the mic's capture and the
	# two stems stay together.
	player.playback_type = AudioServer.PLAYBACK_TYPE_STREAM
	add_child(player)
	return player


func _stop_audio() -> void:
	if _clock:
		_clock.stop()
		_clock = null
	for player: AudioStreamPlayer in [_backing, _vocal]:
		if player:
			player.stop()
			player.queue_free()
	_backing = null
	_vocal = null


func _now() -> float:
	return _clock.now() if _clock else _final_t


func _process(_delta: float) -> void:
	queue_redraw()
	_overlay.queue_redraw()
	var size: Vector2 = get_viewport_rect().size
	_lane.lane = Rect2(0.0, 120.0, size.x, minf(330.0, size.y * 0.4))
	_lane.lines_top = _lane.lane.end.y + 18.0
	if _clock == null or not _result.is_empty():
		return
	_clock.update()
	var t: float = _clock.now()
	_part.update(t)
	_beats(t)
	if bot != "" and floori(t / 10.0) != floori(_logged_at / 10.0):
		_logged_at = t
		print("SING t=%.1f rated=%d score=%d share=%.3f mic=%s" % [t, _part.judge.result()["phrases"], _part.judge.score,
				_part.judge.share_so_far(), _part.status()])
	if t > _chart.duration + 0.3 or (t > 1.0 and not _backing.playing and t > _chart.duration - 1.0):
		_finish()


func _beats(t: float) -> void:
	if world == null or _chart.bpm <= 0.0 or t < 0.0:
		return
	var beat: int = floori((t - _chart.beat_offset) * _chart.bpm / 60.0)
	if beat != _last_beat:
		_last_beat = beat
		world.beat(0.9 if posmod(beat, 4) == 0 else 0.45)


func _on_rated(index: int) -> void:
	var phrase: VocalChart.Phrase = _chart.phrases[index]
	_lane.popup(phrase.rating)
	if world == null:
		return
	var judge: VocalJudge = _part.judge
	world.set_heat(float(judge.multiplier - 1) / float(VocalJudge.MULTIPLIER_MAX - 1))
	match phrase.rating:
		"AWESOME":
			world.burst(1.0, "power")
		"STRONG":
			world.burst(0.6, "hold")
		"MESSY":
			world.falter(0.4)
			_faltering = true
	if phrase.rating in VocalJudge.KEEPS_STREAK and _faltering:
		world.recover()
		_faltering = false
	if phrase.rating in VocalJudge.KEEPS_STREAK and judge.streak > 0 and judge.streak % VocalJudge.MULTIPLIER_EVERY == 0 \
			and judge.multiplier <= VocalJudge.MULTIPLIER_MAX:
		world.streak(clampf(0.25 * judge.multiplier, 0.4, 1.0))


func _finish() -> void:
	_final_t = _now()
	_part.finish()
	_result = _part.judge.result()
	var counts: Dictionary = _result["counts"]
	print("SING result song=%s level=%s score=%d share=%.3f grade=%s awesome=%d strong=%d good=%d ok=%d messy=%d best_streak=%d" % [
			_chart.id, difficulty, _result["score"], _result["share"], _result["grade"], counts["AWESOME"], counts["STRONG"],
			counts["GOOD"], counts["OK"], counts["MESSY"], _result["best_streak"]])
	if world:
		world.set_target_speed(0.6)
		world.set_heat(0.0)
	_stop_audio()
	if quit_when_done:
		get_tree().create_timer(1.5).timeout.connect(func() -> void: get_tree().quit())


func _unhandled_input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	get_viewport().set_input_as_handled()
	var code: Key = (event as InputEventKey).physical_keycode
	match code:
		KEY_ESCAPE, KEY_BACKSPACE:
			_stop_audio()
			closed.emit()
		KEY_G:
			guide_level = (guide_level + 1) % GUIDE_LEVELS.size()
			if _vocal and bot == "":
				_vocal.volume_db = float(GUIDE_LEVELS[guide_level][1])
		KEY_ENTER, KEY_KP_ENTER, KEY_SPACE:
			if not _result.is_empty():
				_begin()
			elif _chart and _clock and _chart.phrases.size() > 0 and _now() > _chart.phrases[-1].e + 1.0:
				_finish()
		KEY_TAB:
			if not _result.is_empty():
				var levels: Array = VocalJudge.TOLERANCE.keys()
				difficulty = levels[(levels.find(difficulty) + 1) % levels.size()]


# --- Drawing ---------------------------------------------------------------------------------

func _draw() -> void:
	var size: Vector2 = get_viewport_rect().size
	var display: Font = Ui.display_font()
	var body: Font = Ui.font()
	if _error != "" or _chart == null:
		return
	draw_rect(Rect2(0, 0, size.x, 110), Color(0.02, 0.025, 0.04, 0.55))
	draw_string(display, Vector2(40, 62), str(song.get("title", _chart.title)).to_upper(), HORIZONTAL_ALIGNMENT_LEFT,
			size.x * 0.55, 40, Ui.TEXT)
	draw_string(body, Vector2(40, 94), "SING  ·  %s" % difficulty.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 20, Ui.ACCENT)
	var judge: VocalJudge = _part.judge
	draw_string(display, Vector2(size.x - 440, 66), str(judge.score), HORIZONTAL_ALIGNMENT_RIGHT, 400, 52, Ui.TEXT)
	var multiplier_color: Color = GREEN if judge.multiplier > 1 else Ui.MUTED
	draw_string(body, Vector2(size.x - 440, 96), "x%d   streak %d" % [judge.multiplier, judge.streak],
			HORIZONTAL_ALIGNMENT_RIGHT, 400, 22, multiplier_color)
	# The song's progress, a thin line under the header.
	var progress: float = clampf(_now() / maxf(1.0, _chart.duration), 0.0, 1.0)
	draw_rect(Rect2(0, 108, size.x, 3), Color(1, 1, 1, 0.08))
	draw_rect(Rect2(0, 108, size.x * progress, 3), Color(Ui.ACCENT, 0.8))


func _draw_overlay() -> void:
	var size: Vector2 = get_viewport_rect().size
	var display: Font = Ui.display_font()
	var body: Font = Ui.font()
	if _error != "" or _chart == null:
		_overlay.draw_rect(Rect2(Vector2.ZERO, size), Color(0.02, 0.025, 0.04, 0.8))
		_overlay.draw_string(display, Vector2(0, size.y * 0.45), _error, HORIZONTAL_ALIGNMENT_CENTER, size.x, 36, Ui.WARM)
		_overlay.draw_string(body, Vector2(0, size.y - 30), "%s  BACK" % Ui.back_key(), HORIZONTAL_ALIGNMENT_CENTER, size.x, 20,
				Ui.MUTED)
		return
	if _result.is_empty():
		_draw_footer(size, body)
	else:
		_draw_results(size, display, body)


func _draw_footer(size: Vector2, body: Font) -> void:
	var c: Control = _overlay
	var y: float = size.y - 30.0
	c.draw_rect(Rect2(0, size.y - 64, size.x, 64), Color(0.02, 0.025, 0.04, 0.75))
	var guide: String = "OFF (BOT)" if bot != "" else str(GUIDE_LEVELS[guide_level][0])
	var hints: String = "G  GUIDE VOCAL: %s      %s  BACK" % [guide, Ui.back_key()]
	if _result.is_empty() and _chart.phrases.size() > 0 and _now() > _chart.phrases[-1].e + 1.0:
		hints = "ENTER  RESULTS      " + hints
	c.draw_string(body, Vector2(0, y), hints, HORIZONTAL_ALIGNMENT_CENTER, size.x, 20, Ui.MUTED)
	# The mic: a level bar, and what is wrong when something is.
	var meter := Rect2(40, y - 16, 160, 10)
	c.draw_rect(meter, Color(1, 1, 1, 0.1))
	var fill: float = clampf((_part.level_db + 60.0) / 60.0, 0.0, 1.0)
	c.draw_rect(Rect2(meter.position, Vector2(meter.size.x * fill, meter.size.y)), GREEN if _part.voice > 0.0 else Color(Ui.MUTED, 0.7))
	c.draw_string(body, Vector2(40, y - 24), "MIC", HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Ui.MUTED)
	if not _part.listening():
		c.draw_string(body, Vector2(40, y - 48), _part.status(), HORIZONTAL_ALIGNMENT_LEFT, size.x * 0.6, 18, Ui.WARM)


func _draw_results(size: Vector2, display: Font, body: Font) -> void:
	var c: Control = _overlay
	c.draw_rect(Rect2(Vector2.ZERO, size), Color(0.02, 0.025, 0.04, 0.82))
	var cx: float = size.x * 0.5
	var top: float = size.y * 0.2
	c.draw_string(body, Vector2(0, top), "SING  ·  %s" % str(_result["level"]).to_upper(), HORIZONTAL_ALIGNMENT_CENTER, size.x,
			22, Ui.ACCENT)
	c.draw_string(display, Vector2(0, top + 56), str(song.get("title", _chart.title)).to_upper(), HORIZONTAL_ALIGNMENT_CENTER,
			size.x, 44, Ui.TEXT)
	c.draw_string(display, Vector2(0, top + 200), str(_result["grade"]), HORIZONTAL_ALIGNMENT_CENTER, size.x, 150,
			GREEN if str(_result["grade"]) in ["S", "A"] else Ui.TEXT)
	c.draw_string(display, Vector2(0, top + 262), "%d" % int(_result["score"]), HORIZONTAL_ALIGNMENT_CENTER, size.x, 48, Ui.TEXT)
	c.draw_string(body, Vector2(0, top + 300), "%d%% of the notes sung   ·   best streak %d lines" % [
			roundi(100.0 * float(_result["share"])), int(_result["best_streak"])], HORIZONTAL_ALIGNMENT_CENTER, size.x, 22, Ui.MUTED)
	var counts: Dictionary = _result["counts"]
	var x: float = cx - 380.0
	for rating: Array in VocalJudge.RATINGS:
		var name: String = rating[0]
		c.draw_string(display, Vector2(x, top + 370), str(counts[name]), HORIZONTAL_ALIGNMENT_CENTER, 152, 40,
				VocalLane.RATING_COLORS[name])
		c.draw_string(body, Vector2(x, top + 398), name, HORIZONTAL_ALIGNMENT_CENTER, 152, 16, Ui.MUTED)
		x += 152.0
	var hints: String = "ENTER  AGAIN      TAB  DIFFICULTY: %s      %s  BACK" % [difficulty.to_upper(), Ui.back_key()]
	c.draw_string(body, Vector2(0, size.y - 60), hints, HORIZONTAL_ALIGNMENT_CENTER, size.x, 22, Ui.TEXT)
