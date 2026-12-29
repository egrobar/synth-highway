class_name PlaySession
extends Node
## One run of one song: wires input, clock, judge, audio, world and HUD together.
##
## Scored runs have no seek and no speed control. Keys are timed against the
## audio clock. A bot can stand in for the player using the same input path,
## either in real time against real audio or stepped on a manual clock.
##
## A run starts only once it is ready: the clock stands at the lead-in's first moment while the road's
## shaders warm and, in the browser, the stems are decoded, until frames run steadily (READY_FRAMES).
##
## A practice run (options "practice", "speed") cannot fail, can play slower, and
## is never saved: it is where a player learns a song the scored run would end.
##
## The session also turns the run into feel: each beat of the song flares the world
## and the hit line, the combo heats the scenery up, a miss jolts the camera, and
## combo milestones are called out. And it keeps what the results screen teaches
## from: how early or late each hit was, and which keys were missed.
##
## It also tells the world how the run is going, so the scenery can answer (Evan's playtest,
## 2026-11-11): combo milestones (25, 50, 100, then every 100), fast streaks (STREAK_RUN
## quick hits in a row), long holds carried home and power chords struck whole, faltering (a combo of
## FALTER_COMBO or more broken, MISS_RUN misses in a row, the tank running low), recovering after
## it, and flow (a long combo held past full heat). This only reads the judge's results: it never
## touches timing or scoring.
##
## Singing (2026-12-11, Evan: "lets overlay it over the original game somehow. so you do both ... you
## should have to tick this on. and single or battle"): with the option "sing" (the song's VocalChart,
## main.gd passes it when the player ticked singing on and the song has one) the vocal lane (VocalLane)
## lies over the road's sky, under the HUD's corners (in a battle, under the rivals and right of the
## item slot), and VocalPart judges the microphone at the drive's level alongside the keys. Its points,
## SING_POINTS a second of notes (a fifth of Sing mode's: a good singer adds about a quarter of a
## perfect Normal drive), count in the run's score as they are earned, so a race's standings count
## them too; the result keeps both ("drive_score", and "sing": VocalJudge.result()). The song's audio
## stays the drive's own. "sing_bot": "guide" sings the guide vocal into the microphone's bus,
## started with the stems (a check), "silent" sings nothing.

signal finished(result: Dictionary)
signal quit_to_menu
signal restart_requested

const LEAD_IN := 3.0
const LEAD_BOOST_DB := 6.0
const END_TAIL := 1.6
const COUNT_IN_BEATS := 3
const FAIL_WAIT := 2.8
const STEP := 1.0 / 240.0
## A full-heat world at this combo; the same number the score multiplier tops out at.
const HEAT_COMBO := 50.0
## Called out once each, the first time the combo reaches it; past the last, one every 100.
const MILESTONES: Array[int] = [25, 50, 100, 200, 300, 400, 500]
## A fast streak: this many hits in a row averaging at most the chart's streak gap apart (STREAK_GAP,
## widened for a slow song up to STREAK_GAP_MAX so its densest passages still count).
const STREAK_RUN := 8
const STREAK_GAP := 0.25
const STREAK_GAP_MAX := 0.5
## Notes this close together are one chord: one onset for the streak (Chart.CHORD_SECONDS).
const CHORD_GAP := 0.03
## A hold this long or longer, carried to its end, is worth a burst in the world.
const LONG_HOLD := 1.5
## Faltering: a combo of at least this many broken, this many misses in a row, or the tank under
## LOW_FUEL (where the gauge turns red). Recovering: a combo of RECOVER_COMBO with the tank back
## over FUEL_RECOVERED.
const FALTER_COMBO := 20
const MISS_RUN := 3
const LOW_FUEL := 0.3
const FUEL_RECOVERED := 0.45
const RECOVER_COMBO := 12
## Flow rises from full heat (HEAT_COMBO) to 1 over this many more notes.
const FLOW_SPAN := 100.0
## Getting ready (2026-12-07, Evan: "huge freeze at the start of any song ... 1-2 seconds in it freezes.
## then jerks, then flows normal ... we need to frontload so it doesnt start until its ready"). A drive's
## first frames draw a new road and warm its shaders, and the lead-in clock used to start in begin(), so
## those slow frames landed inside the song. Now the clock stands at the lead-in's first moment until the
## stage's warm-ups are done and READY_FRAMES frames in a row have run steadily (none slower than
## READY_JITTER times their median plus READY_SLACK_S, or all under READY_FAST_S), and only then starts.
## READY_MAX_WAIT_S caps the wait, so a machine that never settles still plays. Not in a battle, whose
## racers start together at the race's own moment, nor on the manual test clock.
const READY_FRAMES := 8
const READY_JITTER := 2.0
const READY_SLACK_S := 0.01
const READY_FAST_S := 0.05
const READY_MAX_WAIT_S := 5.0
const SING_POINTS := 80.0

var chart: Chart
var judge: Judge
var clock: SongClock
## steps: how far the clock moved each frame, counted in bands (2026-12-01, the Windows lag): "still" under 1 ms
## (the notes stood still that frame), "short" 1-10, "frame" 10-25, "long" 25-50 and "jump" over 50 ms.
var timing := {"samples": 0, "max_stem_gap": 0.0, "max_error": 0.0, "min_step": 1.0e9, "max_step": 0.0,
	"steps": {"still": 0, "short": 0, "frame": 0, "long": 0, "jump": 0}}

var _highway: Highway
var _world: ThemeWorld
var _backing: AudioStreamPlayer
var _lead: AudioStreamPlayer
var _sfx: Dictionary = {}
var _held_keys: Dictionary = {}
var _lead_open_until: float = -INF
## How much of the song (first note to last) the vocal was open for, for the bot checks.
var _lead_time_total: float = 0.0
var _lead_time_open: float = 0.0
var _gate: float = 0.0
var _paused: bool = false
var _counting_in: bool = false
var _count_left: float = 0.0
var _count_number: int = 0
var _ended: bool = false
var _failed_at_usec: int = -1
var _first_note_time: float = 0.0
var _bot_actions: Array = []
var _bot_index: int = 0
var _bot_name: String = ""
var _timing_start_real: int = -1
var _timing_start_song: float = 0.0
var _last_now: float = -INF
## Getting ready (READY_FRAMES): the clock is held until this turns false. The frame times seen while
## waiting, in seconds, and when the wait and the last frame began (Time.get_ticks_usec()).
var _getting_ready: bool = false
var _ready_steps: Array[float] = []
var _ready_since_usec: int = 0
var _ready_last_usec: int = 0
## The web build plays the stems as Web Audio samples (the project's default_playback_type.web: the web
## export has no threads), and a sample is registered the first time it plays: AudioServer decodes the
## whole stem to PCM and hands it to the browser. For a three-minute song that froze the game for a
## second or more the moment the lead-in ended, and the notes then jerked to catch the audio up; a
## replay found its stems registered already, hence "if you replay that song, it doesnt have that"
## (2026-12-07). The stems still to register, done while getting ready (_register_samples()).
var _samples_pending: Array[AudioStream] = []

var _hud: CanvasLayer
var _score_label: Label
var _combo_label: Label
var _multiplier_label: Label
var _judgement: Label
var _judgement_tween: Tween
var _fuel_bar: ColorRect
var _progress_bar: ColorRect
var _center_label: Label
var _pause_menu: MenuOverlay
var _hands_cue: Label
var _milestone_label: Label
var _stage: Stage
var _practice: bool = false
var _speed: float = 1.0
## A battle race (Battle, scripts/battle/): the others keep driving, so nothing pauses the song. Escape
## (or Backspace) opens a menu over the run that only offers to leave, and tabbing away plays on.
var _battle: bool = false
var _battle_menu: MenuOverlay
var _last_beat: int = -1000000
var _next_milestone: int = 0
## Seconds early (negative) or late (positive) of every hit, for the results screen.
var _offsets: Array[float] = []
## Lane -> notes missed or holds dropped there.
var _trouble: Dictionary = {}
var _progress_at_end: float = 1.0
## The host ended the battle's song early (end_early): the run stopped short without running out of gas.
var _ended_early: bool = false
# Reading the run for the world (never for scoring).
var _streak_gap: float = STREAK_GAP
var _last_onset: float = -INF
var _onsets: Array[float] = []
var _streak_wait: int = 0
var _streak_level: int = 0
var _last_combo: int = 0
var _miss_run: int = 0
var _fuel_low: bool = false
var _faltering: bool = false
## Power note -> its chord (the notes struck together), and the chord's first note -> hits so far.
var _chord_of: Dictionary = {}
var _chord_hits: Dictionary = {}
## Singing (options "sing"): the part being sung, its lane, and the bot's voice.
var _vocal_part: VocalPart
var _vocal_lane: VocalLane
var _vocal_bot_voice: AudioStreamPlayer

const HANDS_TEXT := "Hands on the home row:  A S D F      J K L ;"
## Under the pause and battle menus: − and + set the volume any time (main.gd), even mid-song.
const VOLUME_TEXT := "−  +   volume, any time"


func begin(song: Chart, highway: Highway, world: ThemeWorld, sfx: Dictionary, options: Dictionary) -> void:
	chart = song
	_highway = highway
	_world = world
	_sfx = sfx
	_bot_name = options.get("bot", "")
	_stage = options.get("stage")
	_practice = options.get("practice", false)
	_speed = float(options.get("speed", 1.0)) if _practice else 1.0
	_first_note_time = chart.notes[0].t
	# The world may still show the last run's effects (it is kept between runs in one region).
	_world.settle()
	_streak_gap = _streak_gap_for(chart)
	_find_power_chords()
	judge = Judge.new(chart)
	judge.no_fail = _practice
	judge.note_hit.connect(_on_note_hit)
	judge.note_missed.connect(_on_note_missed)
	judge.wrong_key.connect(_on_wrong_key)
	judge.hold_ended.connect(_on_hold_ended)
	# Battle items' notes (Judge.extras): a Hailstorm note hit or missed, a mine set off, and new ones
	# for the bot to play.
	judge.extra_hit.connect(_on_extra_hit)
	judge.extra_missed.connect(_on_extra_missed)
	judge.mine_struck.connect(_on_mine_struck)
	judge.extras_added.connect(_on_extras_added)
	judge.ran_out_of_fuel.connect(_on_out_of_fuel)
	_highway.reset_run()
	if options.get("manual", false):
		clock = SongClock.new()
	else:
		_backing = _make_player(chart.backing_path, 0.0)
		_lead = _make_player(chart.lead_path, -80.0)
		_backing.pitch_scale = _speed
		_lead.pitch_scale = _speed
		Settings.set_practice_speed(_speed)
		clock = SongClock.new(_backing, _lead)
		clock.offset = options.get("offset", 0.0)
		clock.speed = _speed
		clock.pad = chart.audio_pad
		if options.get("clock_raw", false):
			clock.eased = false  # --clock-raw: the audio time as read, for an A/B of the eased clock
	# Read before the HUD is built: a practice battle's tag sits elsewhere (_build_hud).
	_battle = options.get("battle", false)
	_build_hud()
	if not clock.manual and options.get("sing") is VocalChart:
		_start_singing(options["sing"], str(options.get("sing_bot", "")))
	if not clock.manual:
		_warm_glyphs()
	if not _bot_name.is_empty():
		_build_bot(_bot_name)
	_world.set_target_speed(1.0)
	# A battle names its lead-in: the time left until the race's song time 0 (Battle.race.zero), so
	# every racer's song starts at the same moment however long this computer took to get here.
	_battle = options.get("battle", false)
	var lead_in: float = float(options.get("lead_in", LEAD_IN))
	if not clock.manual:
		_samples_pending = _unregistered_samples()
	if _battle and not _samples_pending.is_empty():
		# A racer cannot wait to get ready: the stems register now, before the lead-in counts, and the
		# time that took comes off the lead-in, so the song still starts on the race's zero.
		lead_in = maxf(lead_in - _register_samples(), 0.05)
	clock.start(lead_in)
	if not clock.manual and not _battle:
		# Held at the lead-in's first moment until the run is ready (READY_FRAMES): a pause the player
		# never sees, so now() reads that moment and the road draws it, and resume() starts the
		# lead-in in full from there.
		clock.pause()
		_getting_ready = true
		_ready_since_usec = Time.get_ticks_usec()


## Draws every character each HUD line will show, once, on invisible copies of those lines, so the
## fonts render their glyphs now rather than at the first hit. A font draws a glyph the first time it
## shows it at a size and re-sends its whole 512x512 page to the GPU for each one: the first hit's
## "PERFECT" and score sent eight pages in one frame, "HELD" three more (2026-12-07, after v16: "a bit
## of a stall right when first notes came"). A copy draws (and frees itself) with its alpha at 0.
func _warm_glyphs() -> void:
	var lines: Array = [
		[_judgement, "PERFECT GOOD MISS HELD LET GO"],
		[_score_label, "0123456789"],
		[_combo_label, "0123456789"],
		[_multiplier_label, "x0123456789."],
		[_milestone_label, "0123456789 COMBO"],
		[_center_label, "0123456789 OUT OF GAS"],
	]
	for line: Array in lines:
		var source: Label = line[0]
		if source == null:
			continue
		var copy: Label = source.duplicate(0)
		copy.text = line[1]
		copy.visible = true
		copy.modulate.a = 0.0
		copy.draw.connect(copy.queue_free, CONNECT_ONE_SHOT | CONNECT_DEFERRED)
		source.get_parent().add_child(copy)


## The run's HUD layer, for what a battle shows over the run (RivalBar).
func hud() -> CanvasLayer:
	return _hud


## The run's score: the keys', and the singing's when it is on.
func total_score() -> int:
	return judge.score() + (_vocal_part.judge.score if _vocal_part else 0)


func singing() -> bool:
	return _vocal_part != null


func _start_singing(vocal_chart: VocalChart, bot: String) -> void:
	_vocal_part = VocalPart.new().setup(vocal_chart, chart.difficulty, bot)
	_vocal_part.speed = _speed
	_vocal_part.judge.points_per_second = SING_POINTS
	_vocal_part.rated.connect(_on_phrase_rated)
	add_child(_vocal_part)
	_vocal_lane = VocalLane.new()
	_vocal_lane.part = _vocal_part
	_vocal_lane.now_source = func() -> float: return clock.now() if clock else 0.0
	_vocal_lane.compact = true
	_vocal_lane.show_count = false
	_vocal_lane.background_alpha = 0.74
	_vocal_lane.strip_h = 64.0
	_vocal_lane.word_size = 28
	_vocal_lane.pop_scale = 1.75
	# The now line over the road's middle rather than at the left edge (Evan, 2026-12-11: "its
	# definitely hard to focus on both"), with three seconds of song ahead of it.
	_vocal_lane.now_frac = 0.42
	_vocal_lane.seconds_ahead = 3.0
	_vocal_lane.fit = _sing_lane_rect
	# Under the HUD's own labels and menus.
	_hud.add_child(_vocal_lane)
	_hud.move_child(_vocal_lane, 0)
	# The judgement and the milestones flash under the lane rather than on it.
	var below: float = _sing_lane_rect(Vector2(1600, 900)).end.y
	Ui.anchor(_judgement, 0.5, 0.0, 0.5, 0.0, -300, below + 6.0, 300, below + 86.0, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(_milestone_label, 0.5, 0.0, 0.5, 0.0, -300, below + 84.0, 300, below + 144.0, HORIZONTAL_ALIGNMENT_CENTER)
	if bot == "guide":
		_vocal_bot_voice = AudioStreamPlayer.new()
		if ResourceLoader.exists(vocal_chart.vocal_path):
			_vocal_bot_voice.stream = load(vocal_chart.vocal_path)
		_vocal_bot_voice.bus = MicInput.BUS
		_vocal_bot_voice.playback_type = AudioServer.PLAYBACK_TYPE_STREAM
		_vocal_bot_voice.pitch_scale = _speed
		add_child(_vocal_bot_voice)
		clock.followers.append(_vocal_bot_voice)


## Where the vocal lane lies in a screen of `size`: across the sky under the score and combo, and in a
## battle under your place (RivalBar's plate, to y 166) and right of the item slot (ItemSlot, x 32-216);
## the rivals' panels step down the right edge under it while you sing (RivalBar.side).
func _sing_lane_rect(size: Vector2) -> Rect2:
	if _battle:
		return Rect2(232.0, 172.0, size.x - 256.0, 172.0)
	return Rect2(24.0, 142.0, size.x - 48.0, 176.0)


func _on_phrase_rated(index: int) -> void:
	var phrase: VocalChart.Phrase = _vocal_part.chart.phrases[index]
	_vocal_lane.popup(phrase.rating)
	if phrase.rating == "AWESOME" and not clock.manual:
		_world.burst(0.5, "hold")


## Plays the whole song on the manual clock in one go. Used by the headless test.
func run_to_end_headless() -> Dictionary:
	var result: Dictionary = {}
	# Lambdas capture locals by value, so fill the shared dictionary rather than reassign it.
	finished.connect(func(r: Dictionary) -> void: result.merge(r))
	var guard: int = 0
	while result.is_empty() and guard < 240 * 600:
		clock.advance(STEP)
		_step(STEP)
		guard += 1
	return result


func _exit_tree() -> void:
	# The pitch correction is on a shared bus; never leave it on for the next run.
	if clock != null and not clock.manual:
		Settings.set_practice_speed(1.0)
	# Leaving the run: the world behind the menus goes back to rest.
	if is_instance_valid(_world):
		_world.settle()


func _process(delta: float) -> void:
	if clock == null or clock.manual:
		return
	if _failed_at_usec >= 0:
		if Time.get_ticks_usec() - _failed_at_usec > int(FAIL_WAIT * 1000000.0):
			_finish(true)
		return
	if _counting_in:
		_tick_count_in(delta)
		_highway.update_view(clock.now(), delta, judge.is_holding())
		if _vocal_part:
			_vocal_part.drop_heard()
		return
	if _paused:
		if _vocal_part:
			_vocal_part.drop_heard()
		return
	if _getting_ready:
		if _vocal_part:
			_vocal_part.drop_heard()
		_tick_ready()
		_highway.update_view(clock.now(), delta, false)
		return
	clock.update()
	_record_timing()
	_step(delta)


## Starts the held clock once the run is ready (READY_FRAMES). Frames are timed by the clock, not
## `delta`: in a browser `delta` is smoothed and hides the very frames this waits out.
func _tick_ready() -> void:
	var now_usec: int = Time.get_ticks_usec()
	if _ready_last_usec > 0:
		_ready_steps.append(float(now_usec - _ready_last_usec) / 1000000.0)
	_ready_last_usec = now_usec
	# The stems register once the road has been on screen for a frame (two frames have begun since
	# begin(), which may have run before this frame was drawn), so the decode holds a road at rest
	# rather than the menu the player just left.
	if not _samples_pending.is_empty() and _ready_steps.size() >= 2:
		var took: float = _register_samples()
		print("PlaySession: song audio decoded for the browser in %d ms" % int(took * 1000.0))
		# One long frame: the steady frames and the wait count again from here.
		_ready_steps.clear()
		_ready_last_usec = Time.get_ticks_usec()
		_ready_since_usec = _ready_last_usec
		return
	var waited: float = float(now_usec - _ready_since_usec) / 1000000.0
	if waited < READY_MAX_WAIT_S and not _run_ready():
		return
	_getting_ready = false
	print("PlaySession: ready after %d ms over %d frames%s" % [int(waited * 1000.0), _ready_steps.size(),
		" (gave up waiting)" if waited >= READY_MAX_WAIT_S else ""])
	clock.resume()


func _run_ready() -> bool:
	if not _samples_pending.is_empty():
		return false
	if _stage and not _stage.warmed_up():
		return false
	if _ready_steps.size() < READY_FRAMES:
		return false
	var recent: Array[float] = _ready_steps.slice(-READY_FRAMES)
	var slowest: float = recent.max()
	if slowest < READY_FAST_S:
		return true
	var sorted: Array[float] = recent.duplicate()
	sorted.sort()
	return slowest <= sorted[sorted.size() >> 1] * READY_JITTER + READY_SLACK_S


func _input(event: InputEvent) -> void:
	if not event is InputEventKey or event.echo or _ended or not is_instance_valid(clock):
		return
	var key: InputEventKey = event
	# − and + are the overall volume, main.gd's on every screen: a menu here must not eat them.
	if Settings.volume_step(key.physical_keycode) != 0:
		return
	if key.pressed and _handle_control_key(key.physical_keycode):
		get_viewport().set_input_as_handled()
		return
	if _paused or _counting_in or _failed_at_usec >= 0:
		return
	var lane: int = KeyMap.lane_for(key.physical_keycode)
	if lane < 0:
		return
	_key_event(lane, key.physical_keycode, key.pressed)
	get_viewport().set_input_as_handled()


func _notification(what: int) -> void:
	# Tabbing away must never cost the player a run.
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT and clock != null and not _paused and not _ended and _bot_name.is_empty() \
			and not _battle:
		_pause()


func _handle_control_key(code: Key) -> bool:
	if _failed_at_usec >= 0:
		return false
	if _battle:
		return _battle_key(code)
	if _counting_in:
		return code == KEY_ESCAPE or code == KEY_SPACE
	if _paused and _pause_menu:
		return _pause_menu.handle_key(code)
	if code == KEY_ESCAPE or code == KEY_SPACE:
		_pause()
		return true
	return false


func _key_event(lane: int, source: Variant, pressed: bool) -> void:
	var t: float = clock.now()
	if pressed:
		if _held_keys.has(source):
			return
		_held_keys[source] = lane
		_highway.set_key_pressed(lane, true)
		# Noodling during the intro is free. Only presses near the first note are judged.
		if t >= _first_note_time - Judge.GOOD_WINDOW:
			judge.press(lane, source, t)
	else:
		if not _held_keys.has(source):
			return
		_highway.set_key_pressed(int(_held_keys[source]), false)
		_held_keys.erase(source)
		judge.release(source, t)


func _step(delta: float) -> void:
	var now: float = clock.now()
	_run_bot(now)
	judge.advance(now)
	if _vocal_part:
		_vocal_part.update(now)
	_update_lead_gate(now, delta)
	if now >= _first_note_time and now <= chart.last_note_end():
		_lead_time_total += delta
		if _lead_should_open(now):
			_lead_time_open += delta
	_highway.update_view(now, delta, judge.is_holding())
	_world.set_target_speed(0.74 + 0.26 * clampf(judge.fuel / 0.5, 0.0, 1.0))
	_world.set_headlight_level(judge.fuel / 0.4)
	_world.set_heat(float(judge.combo) / HEAT_COMBO)
	_read_the_run()
	_tick_beat(now)
	_tick_milestone()
	_update_hud(now)
	if not _ended and _failed_at_usec < 0 and now >= chart.last_note_end() + END_TAIL:
		_finish(false)


## Flares the world and the hit line on each beat of the song, harder on bar lines.
func _tick_beat(now: float) -> void:
	var index: int = int(floor((now - chart.beat_offset) / chart.beat_seconds()))
	if index == _last_beat:
		return
	_last_beat = index
	if index < 0 or now > chart.last_note_end() + 0.5:
		return
	var strength: float = 1.0 if index % chart.beats_per_bar == 0 else 0.5
	_world.beat(strength)
	if Settings.motion:
		_highway.pulse(strength)


## Calls out a combo milestone once, the first time the combo reaches it, and sets the world off:
## level 1 at 25, 2 at 50, 3 at 100, then one more for every 100.
func _tick_milestone() -> void:
	if judge.combo < _milestone_combo(_next_milestone):
		return
	var reached: int = _milestone_combo(_next_milestone)
	_next_milestone += 1
	_world.beat(1.6)
	_world.milestone(_next_milestone)
	_play(_sfx, "milestone")
	if clock.manual:
		return
	_milestone_label.text = "%d COMBO" % reached
	_milestone_label.pivot_offset = _milestone_label.size * 0.5
	_milestone_label.scale = Vector2.ONE * 1.5
	var tween := create_tween()
	tween.set_parallel(true)
	_milestone_label.modulate.a = 1.0
	tween.tween_property(_milestone_label, "scale", Vector2.ONE, 0.18)
	tween.tween_property(_milestone_label, "modulate:a", 0.0, 0.5).set_delay(0.9)


func _milestone_combo(index: int) -> int:
	if index < MILESTONES.size():
		return MILESTONES[index]
	return MILESTONES[MILESTONES.size() - 1] + 100 * (index - MILESTONES.size() + 1)


# ---------------------------------------------------------------- reading the run for the world

## Faltering, recovering and flow, from the judge's state after this frame's notes.
func _read_the_run() -> void:
	# A big combo broken (a miss or a wrong key; a dropped hold keeps the combo).
	if judge.combo < _last_combo and _last_combo >= FALTER_COMBO:
		_falter(clampf(float(_last_combo) / 100.0, 0.45, 1.0))
	_last_combo = judge.combo
	# The tank running low (never in practice, where it does not drain).
	if not _fuel_low and judge.fuel < LOW_FUEL:
		_fuel_low = true
		_falter(1.0)
	elif _fuel_low and judge.fuel > FUEL_RECOVERED:
		_fuel_low = false
	if _faltering and judge.combo >= RECOVER_COMBO and not _fuel_low:
		_faltering = false
		_world.recover()
	_world.set_flow(clampf(float(judge.combo - int(HEAT_COMBO)) / FLOW_SPAN, 0.0, 1.0))


func _falter(severity: float) -> void:
	_faltering = true
	_world.falter(severity)


## A quick hit extends the run. Whenever the last STREAK_RUN onsets (consecutive hits, a chord counting
## once) came at an average of at most the streak gap apart, the world hears of a streak; then it waits
## for STREAK_RUN more hits before the next. Streaks back to back grow stronger.
func _track_streak(n: Chart.Note) -> void:
	if n.t - _last_onset <= CHORD_GAP:
		return  # the rest of a chord (or a late key of one): one onset
	_last_onset = n.t
	_onsets.append(n.t)
	if _onsets.size() > STREAK_RUN:
		_onsets.pop_front()
	_streak_wait = maxi(_streak_wait - 1, 0)
	if _onsets.size() < STREAK_RUN:
		return
	if not _dense(_onsets, _streak_gap):
		_streak_level = 0
	elif _streak_wait == 0:
		_streak_wait = STREAK_RUN
		_streak_level += 1
		_world.streak(clampf(0.15 + 0.25 * float(_streak_level), 0.4, 1.0))


func _break_streak() -> void:
	_onsets.clear()
	_streak_level = 0
	_streak_wait = 0


static func _dense(onsets: Array[float], gap: float) -> bool:
	return onsets[onsets.size() - 1] - onsets[0] <= float(STREAK_RUN - 1) * gap


## The gap between quick hits for this chart: STREAK_GAP, or wider for a slow song, until a perfect
## run would set off at least three streaks (a slow song's busiest moments are still its fast ones).
static func _streak_gap_for(song: Chart) -> float:
	var onsets: Array[float] = []
	for n: Chart.Note in song.notes:
		if onsets.is_empty() or n.t - onsets[onsets.size() - 1] > CHORD_GAP:
			onsets.append(n.t)
	var gap: float = STREAK_GAP
	while gap < STREAK_GAP_MAX:
		var streaks: int = 0
		var wait: int = 0
		for i: int in range(STREAK_RUN - 1, onsets.size()):
			wait = maxi(wait - 1, 0)
			if wait == 0 and onsets[i] - onsets[i - STREAK_RUN + 1] <= float(STREAK_RUN - 1) * gap:
				streaks += 1
				wait = STREAK_RUN
		if streaks >= 3:
			return gap
		gap += 0.025
	return STREAK_GAP_MAX


## Groups the power notes (Hard: "pw" in the chart) struck together. Read with get(), so a chart
## class without power notes simply has none.
func _find_power_chords() -> void:
	_chord_of.clear()
	_chord_hits.clear()
	var current: Array = []
	for i: int in chart.notes.size() + 1:
		var n: Chart.Note = chart.notes[i] if i < chart.notes.size() else null
		var is_power: bool = n != null and n.get("power") == true
		if not current.is_empty() and (not is_power or n.t - (current[0] as Chart.Note).t > CHORD_GAP):
			if current.size() > 1:
				for member: Chart.Note in current:
					_chord_of[member] = current
			current = []
		if is_power:
			current.append(n)


func _track_power_chord(n: Chart.Note) -> void:
	if not _chord_of.has(n):
		return
	var chord: Array = _chord_of[n]
	var hits: int = int(_chord_hits.get(chord[0], 0)) + 1
	_chord_hits[chord[0]] = hits
	if hits == chord.size():
		_world.burst(1.0, "power")


## The melody stem is the player's to keep alive. A hit opens it, and it stays open
## through the gap until the next note is due, so a real vocal keeps singing between
## the charted notes (breaths, short words, notes Easy leaves out). A miss cuts it
## when that note's window closes; letting go of a hold cuts it at once.
func _lead_should_open(now: float) -> bool:
	return judge.is_holding() or now < _lead_open_until


## How long a hit on note n keeps the melody playing: until the next note's hit
## window closes, or a few seconds past the end of the last note.
func _carry_until(n: Chart.Note) -> float:
	var i: int = chart.notes.find(n)
	if i >= 0 and i + 1 < chart.notes.size():
		return chart.notes[i + 1].t + Judge.GOOD_WINDOW
	return n.end_time() + 3.0


func _update_lead_gate(now: float, delta: float) -> void:
	if clock.manual:
		return
	var open: bool = _lead_should_open(now)
	# Opens almost instantly so a hit feels immediate; closes a touch slower so it cannot click.
	_gate = move_toward(_gate, 1.0 if open else 0.0, delta / (0.012 if open else 0.06))
	_lead.volume_db = linear_to_db(maxf(_gate, 0.0001)) + LEAD_BOOST_DB


func _pause() -> void:
	_paused = true
	clock.pause()
	# The lead-in cue would sit right under the menu's own reminder: one is enough.
	if _hands_cue:
		_hands_cue.visible = false
	var items: Array[Dictionary] = [
		{"text": "Resume", "key": KEY_SPACE, "key_text": "SPACE", "action": _start_count_in},
		{"text": "Restart", "key": KEY_R, "key_text": "R", "action": func() -> void: restart_requested.emit()},
		{"text": "Back to the route", "key": KEY_BACKSPACE, "key_text": "BACKSPACE", "action": func() -> void: quit_to_menu.emit()},
	]
	if Ui.can_quit():  # in a browser, quitting freezes the page instead of closing it
		items.append({"text": "Quit game", "key": KEY_Q, "key_text": "Q", "action": func() -> void: get_tree().quit()})
	_pause_menu = MenuOverlay.new().setup("PAUSED", items, _start_count_in, Ui.ACCENT, HANDS_TEXT + "\n" + VOLUME_TEXT,
		func() -> void: _play(_sfx, "ui"))
	_hud.add_child(_pause_menu)


## A battle's keys outside the instrument: Escape or Backspace opens the battle menu (the song plays on
## under it, and the home keys still play: only the menu's own keys go to it), and closes it again.
## The host can end the song for everyone there (X: Battle.end_race, the standings come up and the lobby
## stays), and says what leaving does: the host's Q closes the lobby for everyone, anyone else's only
## takes them out of it (2026-12-08, Evan: "needs an exit song for host. and make leave battle more clear
## it ends the lobby"; it used to be just Keep racing and Leave the battle).
func _battle_key(code: Key) -> bool:
	if _battle_menu:
		if KeyMap.lane_for(code) >= 0:
			return false
		return _battle_menu.handle_key(KEY_ESCAPE if code == KEY_BACKSPACE else code)
	if code != KEY_ESCAPE and code != KEY_BACKSPACE:
		return false
	# The Battle autoload looked up when needed, not named: a test that runs a song without the game
	# around it (tests/bot_song.gd, a -s script) compiles this file before autoloads exist, and the bare
	# name stopped it compiling at all (broken since v18, found 2026-12-09).
	var battle: Node = get_node("/root/Battle")
	var host: bool = battle.is_host()
	var items: Array[Dictionary] = [
		{"text": "Keep racing", "key_text": Ui.back_key(), "action": _close_battle_menu},
	]
	var note: String = "The song plays on: the others are still driving.\nLeaving takes you out of the lobby."
	if host:
		items.append({"text": "End the song", "key": KEY_X, "key_text": "X", "action": func() -> void:
			_close_battle_menu()
			battle.end_race()})
		items.append({"text": "Close the lobby", "key": KEY_Q, "key_text": "Q", "action": func() -> void: quit_to_menu.emit()})
		note = "End the song: everyone goes to the standings.\nClose the lobby: the battle ends for everyone."
	else:
		items.append({"text": "Leave the lobby", "key": KEY_Q, "key_text": "Q", "action": func() -> void: quit_to_menu.emit()})
	_battle_menu = MenuOverlay.new().setup("STILL RACING", items, _close_battle_menu, Ui.ACCENT,
		note + "\n" + VOLUME_TEXT, func() -> void: _play(_sfx, "ui"))
	_hud.add_child(_battle_menu)
	return true


## The host ended the battle's song (Battle.race_cut): the run stops here, its numbers as they stand.
func end_early() -> void:
	if _ended:
		return
	_close_battle_menu()
	if _failed_at_usec >= 0:
		_finish(true)
		return
	_progress_at_end = clampf(clock.now() / maxf(chart.last_note_end(), 0.001), 0.0, 1.0)
	_ended_early = true
	_finish(false)


func _close_battle_menu() -> void:
	if _battle_menu:
		_battle_menu.queue_free()
		_battle_menu = null


func _start_count_in() -> void:
	if _pause_menu:
		_pause_menu.queue_free()
		_pause_menu = null
	if _hands_cue:
		_hands_cue.visible = true
	_paused = false
	_counting_in = true
	_count_number = COUNT_IN_BEATS
	_count_left = chart.beat_seconds()
	_show_count()


func _tick_count_in(delta: float) -> void:
	_count_left -= delta
	if _count_left > 0.0:
		return
	_count_number -= 1
	if _count_number > 0:
		_count_left += chart.beat_seconds()
		_show_count()
		return
	_counting_in = false
	_center_label.visible = false
	# Paused while still getting ready: the pause and the count-in gave the run time enough.
	_getting_ready = false
	# A key let go during the pause ends its hold now, not retroactively.
	for source: Variant in _held_keys.keys():
		if not Input.is_physical_key_pressed(source):
			_key_event(int(_held_keys[source]), source, false)
	clock.resume()


func _show_count() -> void:
	_center_label.text = str(_count_number)
	_center_label.visible = true
	_play(_sfx, "click")


func _on_note_hit(n: Chart.Note, verdict: String, offset: float) -> void:
	_offsets.append(offset)
	_miss_run = 0
	_track_streak(n)
	_track_power_chord(n)
	_highway.celebrate(n.lane, verdict == "perfect")
	_flash_judgement(verdict.to_upper(), Color(1.0, 0.93, 0.7) if verdict == "perfect" else Color(0.55, 0.95, 0.65))
	if not n.is_hold:
		_lead_open_until = maxf(_lead_open_until, _carry_until(n))


func _on_note_missed(n: Chart.Note) -> void:
	_trouble[n.lane] = int(_trouble.get(n.lane, 0)) + 1
	_break_streak()
	_miss_run += 1
	if _miss_run == MISS_RUN or _miss_run == MISS_RUN * 2:
		_falter(0.6 if _miss_run == MISS_RUN else 0.85)
	if _stage:
		_stage.jolt(0.7)
	_lead_open_until = minf(_lead_open_until, clock.now())
	_flash_judgement("MISS", Color(1.0, 0.34, 0.46))


func _on_wrong_key(lane: int) -> void:
	_break_streak()
	_highway.flash_wrong(lane)
	_play(_sfx, "wrong")


## A Hailstorm note hit: it bursts like a note, keeps the combo going, and scores nothing (Judge).
func _on_extra_hit(n: Chart.Note) -> void:
	_miss_run = 0
	_highway.celebrate(n.lane, n.verdict == "perfect")
	_flash_judgement("DODGED", Color(0.7, 0.9, 1.0))


## A Hailstorm note let by: the combo goes (Judge) and the road jolts like a miss, but the melody plays on
## and it is no "trouble key" on the results: the chart's own notes are what those coach.
func _on_extra_missed(_n: Chart.Note) -> void:
	_break_streak()
	if _stage:
		_stage.jolt(0.5)
	_flash_judgement("MISS", Color(1.0, 0.34, 0.46))


## A mine set off: a blast on its key (Highway), the combo gone, a jolt, and some gas.
func _on_mine_struck(_n: Chart.Note) -> void:
	_break_streak()
	if _stage:
		_stage.jolt(1.0)
	_flash_judgement("BOOM", Color(1.0, 0.45, 0.2))
	_play(_sfx, "wrong")


## A battle bot plays Hailstorm notes like the chart's, by its profile, and leaves mines alone.
func _on_extras_added(added: Array) -> void:
	if _bot_name.is_empty():
		return
	var rng := RandomNumberGenerator.new()
	rng.seed = int(chart.notes.size() + added.size())
	for n: Chart.Note in added:
		if n.extra != "hail" or _bot_name == "afk" or (_bot_name == "sloppy" and rng.randf() < 0.1):
			continue
		var press: float = n.t + (rng.randf_range(-0.12, 0.12) if _bot_name == "sloppy" else 0.0)
		_bot_actions.append([press, true, n.lane])
		_bot_actions.append([press + 0.06, false, n.lane])
	var pending: Array = _bot_actions.slice(_bot_index)
	pending.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
	_bot_actions = _bot_actions.slice(0, _bot_index) + pending


func _on_hold_ended(n: Chart.Note, completed: bool) -> void:
	if completed:
		_lead_open_until = maxf(_lead_open_until, _carry_until(n))
		_highway.celebrate(n.lane, true)
		_flash_judgement("HELD", Color(0.75, 0.97, 1.0))
		_play(_sfx, "held")
		if n.d >= LONG_HOLD:
			_world.burst(clampf(n.d / 3.0, 0.5, 1.0), "hold")
	else:
		_trouble[n.lane] = int(_trouble.get(n.lane, 0)) + 1
		_lead_open_until = minf(_lead_open_until, clock.now())
		_flash_judgement("LET GO", Color(0.65, 0.68, 0.8))


func _on_out_of_fuel() -> void:
	_failed_at_usec = Time.get_ticks_usec()
	_progress_at_end = clampf(clock.now() / maxf(chart.last_note_end(), 0.001), 0.0, 1.0)
	_world.set_heat(0.0)
	_world.set_flow(0.0)
	_world.set_target_speed(0.0)
	_world.set_headlight_level(0.0)
	if clock.manual:
		_finish(true)
		return
	clock.stop()
	_center_label.text = "OUT OF GAS"
	_center_label.visible = true
	_play(_sfx, "out_of_gas")


func _finish(failed: bool) -> void:
	if _ended:
		return
	_ended = true
	var holds_total: int = 0
	for n: Chart.Note in chart.notes:
		if n.is_hold:
			holds_total += 1
	if not clock.manual:
		clock.stop()
	for source: Variant in _held_keys.keys():
		_highway.set_key_pressed(int(_held_keys[source]), false)
	_held_keys.clear()
	_hud.visible = false
	var sung: Dictionary = {}
	if _vocal_part:
		_vocal_part.finish()
		sung = _vocal_part.judge.result()
		var counts: Dictionary = sung["counts"]
		print("SING result song=%s level=%s score=%d share=%.3f grade=%s awesome=%d strong=%d good=%d ok=%d messy=%d best_streak=%d" % [
				chart.id, sung["level"], sung["score"], sung["share"], sung["grade"], counts["AWESOME"], counts["STRONG"],
				counts["GOOD"], counts["OK"], counts["MESSY"], sung["best_streak"]])
		print(_vocal_part.mic_report())
	_world.set_heat(0.0)
	# The results screen sits over a calm world: whatever broke rights itself.
	_world.set_flow(0.0)
	_world.recover()
	var sorted_offsets: Array[float] = _offsets.duplicate()
	sorted_offsets.sort()
	var trouble: Array = []
	for lane: int in _trouble:
		trouble.append([lane, int(_trouble[lane])])
	trouble.sort_custom(func(a: Array, b: Array) -> bool: return int(a[1]) > int(b[1]) or (int(a[1]) == int(b[1]) and int(a[0]) < int(b[0])))
	finished.emit({
		"practice": _practice, "speed": _speed, "progress": _progress_at_end if failed or _ended_early else 1.0,
		"ended": _ended_early,
		# The median, so a few wild presses do not hide a steady habit of rushing or dragging.
		"typical_offset": sorted_offsets[sorted_offsets.size() / 2] if sorted_offsets.size() >= 8 else 0.0,
		"offsets_counted": sorted_offsets.size(), "trouble": trouble,
		"lead_open_share": snappedf(_lead_time_open / maxf(_lead_time_total, 0.001), 0.001),
		"song_id": chart.id, "title": chart.title, "failed": failed, "difficulty": chart.difficulty, "theme": chart.theme,
		"score": total_score(), "drive_score": judge.score(), "sing": sung,
		"grade": "" if failed or _ended_early else judge.grade(), "accuracy": judge.accuracy(),
		"hits": judge.hits, "total": chart.notes.size(), "perfects": judge.perfects, "goods": judge.goods,
		"misses": judge.misses, "wrong": judge.wrong_presses, "max_combo": judge.max_combo,
		"holds_completed": judge.holds_completed, "holds_dropped": judge.holds_dropped, "holds_total": holds_total,
	})


## Compares the audio-derived clock against real elapsed time, for the timing check.
func _record_timing() -> void:
	if clock.mode != SongClock.Mode.PLAYING:
		return
	var now: float = clock.now()
	var real: int = Time.get_ticks_usec()
	if _timing_start_real < 0:
		if now > 0.5:
			_timing_start_real = real
			_timing_start_song = now
			_last_now = now
		return
	var elapsed_real: float = float(real - _timing_start_real) / 1000000.0
	timing["samples"] = int(timing["samples"]) + 1
	timing["max_error"] = maxf(float(timing["max_error"]), absf((now - _timing_start_song) - elapsed_real))
	timing["max_stem_gap"] = maxf(float(timing["max_stem_gap"]), clock.stem_gap())
	timing["min_step"] = minf(float(timing["min_step"]), now - _last_now)
	timing["max_step"] = maxf(float(timing["max_step"]), now - _last_now)
	var step_ms: float = (now - _last_now) * 1000.0
	var band: String = "still" if step_ms < 1.0 else ("short" if step_ms < 10.0 else ("frame" if step_ms < 25.0 else ("long" if step_ms < 50.0 else "jump")))
	timing["steps"][band] = int(timing["steps"][band]) + 1
	_last_now = now
	var trace: Array = timing.get_or_add("trace", [])
	if trace.size() < int(elapsed_real / 5.0) + 1:
		trace.append([snappedf(elapsed_real, 0.001), snappedf(now - _timing_start_song, 0.001),
			snappedf(_backing.get_playback_position(), 0.001), snappedf(AudioServer.get_time_since_last_mix(), 0.0001),
			snappedf(AudioServer.get_output_latency(), 0.0001), AudioServer.get_mix_rate()])


## Built-in songs are imported resources; the player's own are plain files in user://,
## Ogg Vorbis since 2026-11-10 and WAV before that, so both load.
static func _load_stem(path: String) -> AudioStream:
	if path.begins_with("res://"):
		return load(path)
	if path.get_extension().to_lower() == "ogg":
		return AudioStreamOggVorbis.load_from_file(path)
	return AudioStreamWAV.load_from_file(path)


## The stems that will play as Web Audio samples and are not registered yet (see _samples_pending).
## Empty outside the web build, where streams play through Godot's own mixer and need no registering.
func _unregistered_samples() -> Array[AudioStream]:
	var found: Array[AudioStream] = []
	for player: AudioStreamPlayer in [_backing, _lead]:
		if player and player.stream and _plays_as_sample(player) \
				and not AudioServer.is_stream_registered_as_sample(player.stream):
			found.append(player.stream)
	return found


static func _plays_as_sample(player: AudioStreamPlayer) -> bool:
	if not OS.has_feature("web"):
		return false
	if player.playback_type != AudioServer.PLAYBACK_TYPE_DEFAULT:
		return player.playback_type == AudioServer.PLAYBACK_TYPE_SAMPLE
	# The project setting's own enum: 0 is Stream, 1 is Sample (the web default).
	return int(ProjectSettings.get_setting_with_override("audio/general/default_playback_type")) == 1


## Registers every pending stem as a sample, the same AudioStream objects the players hold, so play()
## finds them registered. Returns the seconds it took.
func _register_samples() -> float:
	var started: int = Time.get_ticks_usec()
	for stream: AudioStream in _samples_pending:
		if not AudioServer.is_stream_registered_as_sample(stream):
			AudioServer.register_stream_as_sample(stream)
	_samples_pending.clear()
	return float(Time.get_ticks_usec() - started) / 1000000.0


func _make_player(path: String, volume_db: float) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	# Built-in songs are imported resources; imported songs are plain WAV files in user://.
	player.stream = _load_stem(path)
	player.volume_db = volume_db
	player.bus = Settings.BUS_STEMS
	add_child(player)
	return player


func _play(bank: Dictionary, name: String) -> void:
	if clock != null and clock.manual:
		return
	var player: AudioStreamPlayer = bank.get(name)
	if player:
		player.play()


func _build_bot(profile: String) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	for n: Chart.Note in chart.notes:
		var press: float = n.t
		var release: float = n.t + 0.06
		match profile:
			"perfect":
				release = n.end_time() if n.is_hold else n.t + 0.06
			"tapper":
				release = n.t + STEP * 2.0
			"sloppy":
				if rng.randf() < 0.1:
					continue
				press = n.t + rng.randf_range(-0.12, 0.12)
				if n.is_hold:
					release = n.t + n.d * rng.randf_range(0.55, 1.0)
				else:
					release = press + 0.08
			"afk":
				continue
		_bot_actions.append([press, true, n.lane])
		_bot_actions.append([release, false, n.lane])
	_bot_actions.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])


func _run_bot(now: float) -> void:
	while _bot_index < _bot_actions.size() and float(_bot_actions[_bot_index][0]) <= now:
		var action: Array = _bot_actions[_bot_index]
		_bot_index += 1
		_key_event(int(action[2]), KeyMap.key_for(int(action[2])), bool(action[1]))


func _flash_judgement(text: String, color: Color) -> void:
	_judgement.text = text
	_judgement.modulate = color
	_judgement.pivot_offset = _judgement.size * 0.5
	if clock.manual:
		return
	if _judgement_tween:
		_judgement_tween.kill()
	_judgement.scale = Vector2.ONE * 1.25
	_judgement_tween = create_tween()
	_judgement_tween.set_parallel(true)
	_judgement_tween.tween_property(_judgement, "scale", Vector2.ONE, 0.09)
	_judgement_tween.tween_property(_judgement, "modulate:a", 0.0, 0.3).set_delay(0.28)


func _update_hud(now: float) -> void:
	_score_label.text = str(total_score())
	_combo_label.text = str(judge.combo)
	_multiplier_label.text = "x%.1f" % judge.multiplier()
	_fuel_bar.anchor_right = judge.fuel
	_fuel_bar.color = Color(1.0, 0.3, 0.3) if judge.fuel < 0.3 else Color(1.0, 0.76, 0.32)
	_progress_bar.anchor_right = clampf(now / chart.last_note_end(), 0.0, 1.0)
	# The cue fades out just before the first note arrives.
	if _hands_cue:
		_hands_cue.modulate.a = clampf((_first_note_time - 0.6 - now) / 0.8, 0.0, 1.0)


func _build_hud() -> void:
	_hud = CanvasLayer.new()
	add_child(_hud)
	var score_caption := Ui.label("SCORE", 18, Ui.MUTED)
	Ui.anchor(score_caption, 1.0, 0.0, 1.0, 0.0, -260, 22, -32, 46, HORIZONTAL_ALIGNMENT_RIGHT)
	_hud.add_child(score_caption)
	_score_label = Ui.heading("0", 46, Ui.TEXT)
	Ui.anchor(_score_label, 1.0, 0.0, 1.0, 0.0, -360, 42, -32, 104, HORIZONTAL_ALIGNMENT_RIGHT)
	_hud.add_child(_score_label)

	var combo_caption := Ui.label("COMBO", 18, Ui.MUTED)
	Ui.anchor(combo_caption, 0.0, 0.0, 0.0, 0.0, 32, 22, 260, 46)
	_hud.add_child(combo_caption)
	_combo_label = Ui.heading("0", 46, Ui.ACCENT)
	Ui.anchor(_combo_label, 0.0, 0.0, 0.0, 0.0, 32, 42, 180, 104)
	_hud.add_child(_combo_label)
	_multiplier_label = Ui.label("x1.0", 24, Ui.MUTED)
	Ui.anchor(_multiplier_label, 0.0, 0.0, 0.0, 0.0, 150, 60, 280, 100)
	_hud.add_child(_multiplier_label)

	var gas_caption := Ui.label("GAS", 18, Ui.MUTED)
	Ui.anchor(gas_caption, 0.0, 0.0, 0.0, 0.0, 32, 112, 90, 136)
	_hud.add_child(gas_caption)
	var gas_track := ColorRect.new()
	gas_track.color = Color(1, 1, 1, 0.14)
	Ui.anchor(gas_track, 0.0, 0.0, 0.0, 0.0, 84, 119, 284, 131)
	_hud.add_child(gas_track)
	_fuel_bar = ColorRect.new()
	_fuel_bar.anchor_bottom = 1.0
	_fuel_bar.anchor_right = 1.0
	gas_track.add_child(_fuel_bar)

	_judgement = Ui.heading("", 58, Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(_judgement, 0.5, 0.26, 0.5, 0.26, -300, -40, 300, 40, HORIZONTAL_ALIGNMENT_CENTER)
	_judgement.modulate.a = 0.0
	_hud.add_child(_judgement)
	_milestone_label = Ui.heading("", 44, Ui.WARM, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(_milestone_label, 0.5, 0.15, 0.5, 0.15, -300, -30, 300, 30, HORIZONTAL_ALIGNMENT_CENTER)
	_milestone_label.modulate.a = 0.0
	_hud.add_child(_milestone_label)
	if _practice:
		var tag_text: String = "PRACTICE   ·   no fail, not scored"
		if _speed < 0.999:
			tag_text = "PRACTICE   ·   %d%% speed   ·   no fail, not scored" % int(round(_speed * 100.0))
		if _battle:
			# A practice battle still races for the highest score; only running out of gas is off. Its
			# tag goes along the bottom: the top centre is the rivals' panels (RivalBar).
			tag_text = "PRACTICE RACE   ·   %s   ·   nobody runs out of gas" % (
				("%d%% speed" % int(round(_speed * 100.0))) if _speed < 0.999 else "full speed")
		var tag := Ui.label(tag_text, 22, Ui.WARM, HORIZONTAL_ALIGNMENT_CENTER)
		if _battle:
			tag.add_theme_constant_override("outline_size", 6)
			tag.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
			Ui.anchor(tag, 0.0, 1.0, 1.0, 1.0, 0, -46, 0, -16, HORIZONTAL_ALIGNMENT_CENTER)
		else:
			Ui.anchor(tag, 0.0, 0.0, 1.0, 0.0, 0, 22, 0, 52, HORIZONTAL_ALIGNMENT_CENTER)
		_hud.add_child(tag)

	_center_label = Ui.heading("", 120, Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(_center_label, 0.5, 0.42, 0.5, 0.42, -500, -90, 500, 90, HORIZONTAL_ALIGNMENT_CENTER)
	_center_label.visible = false
	_hud.add_child(_center_label)

	var progress_track := ColorRect.new()
	progress_track.color = Color(1, 1, 1, 0.12)
	Ui.anchor(progress_track, 0.0, 1.0, 1.0, 1.0, 0, -5, 0, 0)
	_hud.add_child(progress_track)
	_progress_bar = ColorRect.new()
	_progress_bar.color = Ui.ACCENT
	_progress_bar.anchor_bottom = 1.0
	_progress_bar.anchor_right = 0.0
	progress_track.add_child(_progress_bar)

	# Shown through the lead-in, so every song starts from the same hand position.
	_hands_cue = Ui.label(HANDS_TEXT, 30, Ui.ACCENT, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(_hands_cue, 0.0, 0.62, 1.0, 0.62, 0, 0, 0, 50, HORIZONTAL_ALIGNMENT_CENTER)
	_hud.add_child(_hands_cue)
