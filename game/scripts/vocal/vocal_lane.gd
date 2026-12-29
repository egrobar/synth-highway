class_name VocalLane
extends Control
## Draws a VocalPart as a Rock Band-style lane: notes scroll in from the right to the now line, the
## singer's arrow rides that line (in the octave nearest the note: the octave never counts), and the
## lyrics ride a strip along the lane's bottom, each word under its note.
##
## Sing mode (SingScreen) gives it the top of the screen and the lyric lines under it (show_lines);
## a drive with singing ticked on (PlaySession) lays it over the road's sky, under the HUD's corners
## (compact).
##
## The look (2026-12-11, Evan after the first sing: "more visualization of the lyrics moving and
## arriving ... bigger pop out size on the lyric you are supposed to be on ... more style on the
## notes"):
##   notes   neon tubes, coloured by pitch (low pink, violet, high cyan), with a glow, a highlight
##           and a bright head; a slide joins notes sung in one breath; a ring flares on the now line
##           as your voice lands on each; the part sung on pitch fills gold, and sparks fly while you hold it;
##           sung notes stay lit, missed ones go grey
##   lyrics  each word rides under its note (two rows, so close words don't collide); the word
##           being sung pops out big on the now line. Under the lane (show_lines) the current line
##           slides up into place, its words rise and brighten as they come due, the one being sung
##           pops out, and the next line waits under it
## Second pass the same day, after Evan drove with it ("make the singing part bit more visually
## appealing ... up the size of the lyrics ... its definitely hard to focus on both"): the lane is dark
## glass with neon edges that fades out at both ends, beat lines scroll with the song, a spotlight
## marks where you sing, notes get a rim and a shadow, the past dims away to the left, words carry an
## outline, and the word being sung sits in a glowing pill with a bar sweeping through it as you hold
## it.
## Only a voice makes it answer (2026-12-27, Evan with a dead mic: "the singing bar doesnt seem to be
## responding to my voice input its just moving with the notes"): green words, rings and sparks mean you
## hit it, the brackets dim while nobody is heard, and VocalPart.trouble() fills the corner badge.
## A drive moves the now line toward the middle (now_frac), over the road, so the eye travels less.

const NOW_X := 0.2
const SECONDS_AHEAD := 4.0
const GREEN := Color(0.45, 1.0, 0.55)
const GOLD := Color(1.0, 0.84, 0.42)
const TALK := Color(1.0, 0.8, 0.45)
const LOW_HUE := Color(1.0, 0.32, 0.72)
const MID_HUE := Color(0.64, 0.44, 1.0)
const HIGH_HUE := Color(0.3, 0.9, 1.0)
const RATING_COLORS := {"AWESOME": Color(0.45, 1.0, 0.55), "STRONG": Color(0.55, 0.9, 1.0),
	"GOOD": Color(0.92, 0.94, 1.0), "OK": Color(0.7, 0.72, 0.8), "MESSY": Color(1.0, 0.55, 0.35)}
## A pitched note this close after the one before, in the same phrase, is joined to it by a slide.
const SLIDE_GAP := 0.2
## A word pops out this fast as it comes due, and settles back this slowly once it is sung.
const POP_IN := 0.07
const POP_OUT := 0.3
## The pitch window: the notes in view set the range the lane shows, at least MIN_SPAN semitones, and
## it glides (WINDOW_GLIDE per second) as they move on, so a phrase sung high or low fills the lane
## instead of a corner of the song's whole range. Rock Band's vocal lane moves the same way.
const MIN_SPAN := 11.0
const WINDOW_GLIDE := 2.5

var part: VocalPart
## The song time to draw: a Callable returning float.
var now_source: Callable
## The lane: pitch area on top, the lyric strip (strip_h) along its bottom, in this control's space.
var lane: Rect2 = Rect2(0, 120, 1600, 330)
var strip_h: float = 56.0
var word_size: int = 24
## How much bigger the word being sung is drawn, at the top of its pop.
var pop_scale: float = 1.9
var background_alpha: float = 0.88
## The lyric lines under the lane (Sing mode): the current line at lines_top, the next under it.
var show_lines: bool = false
var lines_top: float = 470.0
var line_size: int = 44
## The lead-in's count, from 3 (Sing mode; a drive counts in its own way).
var show_count: bool = true
## The drive's overlay: a corner tag with the multiplier, and the mic's meter and trouble inside the lane.
var compact: bool = false
## Places the lane for the screen's size each frame, when set: a Callable (Vector2) -> Rect2.
var fit: Callable
## Where the now line sits across the lane (0..1), and how many seconds of song lie ahead of it.
var now_frac: float = NOW_X
var seconds_ahead: float = SECONDS_AHEAD

var _popups: Array[Dictionary] = []
var _sparks: Array[Dictionary] = []
var _flares: Array[Dictionary] = []
var _flared: VocalChart.VNote
var _last_now: float = -INF
var _words: Array[Dictionary] = []
var _words_for: VocalChart
var _rows_for_speed: float = -1.0
var _line_index: int = -1
var _line_since_ms: int = 0
var _rng := RandomNumberGenerator.new()
var _view_low: float = NAN
var _view_high: float = NAN
var _badge := StyleBoxFlat.new()
var _pill := StyleBoxFlat.new()


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rng.seed = 11
	_badge.set_corner_radius_all(9)
	_badge.set_border_width_all(2)
	_pill.set_corner_radius_all(10)
	_pill.set_border_width_all(2)
	_pill.shadow_size = 12


## A phrase's rating, rising from the now line.
func popup(text: String) -> void:
	_popups.append({"text": text, "born": Time.get_ticks_msec()})


## Forget the effects in flight (a new run of the song).
func clear_effects() -> void:
	_popups.clear()
	_sparks.clear()
	_flares.clear()
	_flared = null
	_last_now = -INF
	_line_index = -1
	_view_low = NAN
	_view_high = NAN


func _now() -> float:
	return float(now_source.call()) if now_source.is_valid() else 0.0


func _process(delta: float) -> void:
	queue_redraw()
	if fit.is_valid():
		lane = fit.call(get_viewport_rect().size)
	if part == null or part.chart == null:
		return
	var now: float = _now()
	_glide_window(now, delta)
	_tick_flares(now)
	_tick_sparks(now, delta)


func _glide_window(now: float, delta: float) -> void:
	var span: Vector2 = _visible_span(now)
	var low: float = INF
	var high: float = -INF
	for note: VocalChart.VNote in part.chart.notes:
		if note.end_time() < span.x:
			continue
		if note.t > span.y + 0.5:
			break
		if not note.talk:
			low = minf(low, float(note.p))
			high = maxf(high, float(note.p))
	if low == INF:
		return  # nothing in view: it holds where it was
	var mid: float = (low + high) * 0.5
	var half: float = maxf(MIN_SPAN, high - low) * 0.5
	if is_nan(_view_low) or absf(now - _last_now) > 1.0:
		_view_low = mid - half
		_view_high = mid + half
		return
	var k: float = clampf(delta * WINDOW_GLIDE, 0.0, 1.0)
	_view_low = lerpf(_view_low, mid - half, k)
	_view_high = lerpf(_view_high, mid + half, k)


# --- Geometry ---------------------------------------------------------------------------------

func pitch_area() -> Rect2:
	return Rect2(lane.position, Vector2(lane.size.x, lane.size.y - strip_h))


func now_x() -> float:
	return lane.position.x + lane.size.x * now_frac


func px_per_second() -> float:
	return (lane.end.x - now_x()) / seconds_ahead


func x_of(at: float, now: float) -> float:
	return now_x() + (at - now) * px_per_second()


func y_of(midi: float) -> float:
	var area: Rect2 = pitch_area()
	var low: float = (float(part.chart.low) if is_nan(_view_low) else _view_low) - 1.0
	var high: float = (float(part.chart.high) if is_nan(_view_high) else _view_high) + 1.0
	var pad: float = clampf(area.size.y * 0.08, 6.0, 18.0)
	return area.end.y - pad - (midi - low) / (high - low) * (area.size.y - 2.0 * pad)


func _semitone() -> float:
	return absf(y_of(1.0) - y_of(0.0))


func _tube_h() -> float:
	return clampf(_semitone() * 1.35, 14.0 if compact else 16.0, 22.0 if compact else 26.0)


## A note's height, kept inside the lane while the window glides to it.
func _note_y(note: VocalChart.VNote) -> float:
	var area: Rect2 = pitch_area()
	if note.talk:
		return area.get_center().y
	var edge: float = _tube_h() * 0.5 + 3.0
	return clampf(y_of(note.p), area.position.y + edge, area.end.y - edge)


## A note's colour by its height in the song's range: low pink, violet, high cyan.
func _hue(note: VocalChart.VNote) -> Color:
	if note.talk:
		return TALK
	var f: float = clampf(float(note.p - part.chart.low) / maxf(1.0, float(part.chart.high - part.chart.low)), 0.0, 1.0)
	return LOW_HUE.lerp(MID_HUE, f * 2.0) if f < 0.5 else MID_HUE.lerp(HIGH_HUE, f * 2.0 - 1.0)


# --- Effects in flight ------------------------------------------------------------------------

## A ring as the voice lands on a note, once for each.
func _tick_flares(now: float) -> void:
	if part.hitting(now) and part.hitting_note != _flared:
		_flared = part.hitting_note
		_flares.append({"y": _note_y(_flared), "color": _hue(_flared), "born": now})
	_last_now = now
	while not _flares.is_empty() and now - float(_flares[0]["born"]) > 0.45:
		_flares.pop_front()


func _tick_sparks(now: float, delta: float) -> void:
	if part.hitting(now) and now >= 0.0:
		var note: VocalChart.VNote = part.hitting_note
		var origin := Vector2(now_x(), _note_y(note))
		for _i: int in (2 if compact else 3):
			_sparks.append({"p": origin + Vector2(_rng.randf_range(-2, 2), _rng.randf_range(-3, 3)),
				"v": Vector2(_rng.randf_range(-260, -60), _rng.randf_range(-150, 150)), "life": 0.0,
				"span": _rng.randf_range(0.25, 0.5), "c": GOLD.lerp(Color.WHITE, _rng.randf() * 0.6)})
	var keep: Array[Dictionary] = []
	for s: Dictionary in _sparks:
		s["life"] = float(s["life"]) + delta
		if float(s["life"]) >= float(s["span"]):
			continue
		s["p"] = (s["p"] as Vector2) + (s["v"] as Vector2) * delta
		s["v"] = (s["v"] as Vector2) * 0.92 + Vector2(0, 220.0 * delta)
		keep.append(s)
	_sparks = keep


# --- Drawing ----------------------------------------------------------------------------------

func _draw() -> void:
	if part == null or part.chart == null:
		return
	var now: float = _now()
	var display: Font = Ui.display_font()
	var body: Font = Ui.font()
	_draw_backdrop(now)
	_draw_notes(now)
	_draw_now_line(now)
	_draw_voice(now)
	_draw_effects(now)
	_draw_strip(now, display)
	_draw_popups(display)
	if compact:
		_draw_corner(body, display)
	if show_lines:
		_draw_lines(now, display, body)
	if show_count and now < 0.0:
		draw_string(display, Vector2(lane.position.x, pitch_area().get_center().y + 30), str(ceili(-now)),
				HORIZONTAL_ALIGNMENT_CENTER, lane.size.x, 80, Ui.TEXT)


func _draw_backdrop(now: float) -> void:
	var area: Rect2 = pitch_area()
	var fade: float = minf(90.0, lane.size.x * 0.07)
	# Dark glass, deepest through the middle, that fades out at both ends instead of stopping at a box edge.
	var glass := Color(0.025, 0.02, 0.07, background_alpha)
	var half: float = area.size.y * 0.5
	_band(Rect2(area.position, Vector2(area.size.x, half)), Color(glass, glass.a * 0.72), glass, fade)
	_band(Rect2(area.position.x, area.position.y + half, area.size.x, area.size.y - half), glass, Color(glass, glass.a * 0.9), fade)
	var ink := Color(0.0, 0.0, 0.025, minf(1.0, background_alpha * 1.12))
	_band(Rect2(lane.position.x, area.end.y, lane.size.x, strip_h), ink, Color(ink, ink.a * 0.85), fade)
	# The spotlight where you sing: light round the now line, reaching further ahead than behind.
	var x: float = now_x()
	var light := Color(Ui.ACCENT, 0.11)
	var clear := Color(Ui.ACCENT, 0.0)
	draw_polygon(PackedVector2Array([Vector2(x - 60.0, lane.position.y), Vector2(x, lane.position.y), Vector2(x, lane.end.y),
			Vector2(x - 60.0, lane.end.y)]), PackedColorArray([clear, light, light, clear]))
	draw_polygon(PackedVector2Array([Vector2(x, lane.position.y), Vector2(x + 150.0, lane.position.y), Vector2(x + 150.0, lane.end.y),
			Vector2(x, lane.end.y)]), PackedColorArray([light, clear, clear, light]))
	# Beat lines scroll with the notes, each bar's first beat brighter, so the lane moves with the song.
	if part.chart.bpm > 0.0:
		var beat_len: float = 60.0 / part.chart.bpm
		var span: Vector2 = _visible_span(now)
		var k: int = ceili((span.x - part.chart.beat_offset) / beat_len)
		var t: float = part.chart.beat_offset + k * beat_len
		while t <= span.y:
			var bx: float = x_of(t, now)
			var a: float = (0.14 if posmod(k, 4) == 0 else 0.055) * _fade(bx)
			draw_line(Vector2(bx, area.position.y + 3.0), Vector2(bx, area.end.y - 3.0), Color(1, 1, 1, a), 1.0)
			k += 1
			t = part.chart.beat_offset + k * beat_len
	# Faint pitch lines: one per C, and the staff's other lines between.
	for n: int in range(part.chart.low - 2, part.chart.high + 3):
		var y: float = y_of(n)
		if y < area.position.y + 2.0 or y > area.end.y - 2.0:
			continue
		var is_c: bool = posmod(n, 12) == 0
		if is_c or posmod(n, 12) in [4, 7]:
			_edge(y, Color(1, 1, 1, 0.09 if is_c else 0.035), fade, false)
	# Neon edges along the top and bottom, and a faint seam over the words.
	_edge(lane.position.y, Ui.ACCENT, fade, true)
	_edge(lane.end.y, Ui.ACCENT, fade, true)
	_edge(area.end.y, Color(Ui.ACCENT, 0.3), fade, false)


func _visible_span(now: float) -> Vector2:
	var t0: float = now - (now_x() - lane.position.x) / px_per_second()
	return Vector2(t0, now + seconds_ahead)


func _draw_notes(now: float) -> void:
	var span: Vector2 = _visible_span(now)
	var tube_h: float = _tube_h()
	var area: Rect2 = pitch_area()
	# Phrase ends: a dashed bar with a small diamond, as Rock Band marks them.
	for phrase: VocalChart.Phrase in part.chart.phrases:
		if phrase.e < span.x or phrase.t > span.y:
			continue
		var px: float = x_of(phrase.e + 0.15, now)
		var shade: float = _fade(px)
		var y: float = area.position.y + 4.0
		while y < area.end.y - 4.0:
			draw_line(Vector2(px, y), Vector2(px, minf(y + 6.0, area.end.y - 4.0)), Color(1, 1, 1, 0.16 * shade), 2.0)
			y += 11.0
		draw_colored_polygon(PackedVector2Array([Vector2(px, area.position.y + 2), Vector2(px + 5, area.position.y + 8),
				Vector2(px, area.position.y + 14), Vector2(px - 5, area.position.y + 8)]), Color(1, 1, 1, 0.3 * shade))
	var previous: VocalChart.VNote = null
	for note: VocalChart.VNote in part.chart.notes:
		if note.end_time() < span.x - 0.3:
			previous = note
			continue
		if note.t > span.y:
			break
		# A slide from the note before, sung in one breath.
		if previous != null and not previous.talk and not note.talk and previous.phrase == note.phrase \
				and note.t - previous.end_time() < SLIDE_GAP:
			var a := Vector2(x_of(previous.end_time(), now) - tube_h * 0.3, _note_y(previous))
			var b := Vector2(x_of(note.t, now) + tube_h * 0.3, _note_y(note))
			var slide_color: Color = _hue(previous).lerp(_hue(note), 0.5)
			slide_color.a = (0.25 if now > note.t else 0.5) * _fade((a.x + b.x) * 0.5)
			draw_line(a, b, slide_color, maxf(3.0, tube_h * 0.32), true)
		previous = note
		_draw_note(note, now, tube_h)


func _draw_note(note: VocalChart.VNote, now: float, tube_h: float) -> void:
	var x0: float = x_of(note.t, now)
	var x1: float = maxf(x_of(note.end_time(), now), x0 + tube_h * 0.6)
	var y: float = _note_y(note)
	var rect := Rect2(x0, y - tube_h * 0.5, x1 - x0, tube_h)
	var passed: bool = now > note.end_time()
	# Live from the time on pitch, the same reckoning the phrase is rated by: a note sung well lights at
	# once, not only when its whole line is rated.
	var share: float = part.judge.note_share(note)
	var hue: Color = _hue(note)
	var color: Color = hue
	if passed:
		# Sung notes stay lit, missed ones go grey.
		color = GOLD.lerp(hue, 0.35) if share >= 0.7 else hue.lerp(Color(0.45, 0.45, 0.5), 0.7)
	var alpha: float = 1.0 if not passed else (0.8 if share >= 0.7 else 0.4)
	alpha *= _fade(clampf(now_x(), x0, x1))
	if alpha <= 0.01:
		return
	# Cut at the lane's ends (it has faded out by then) rather than running on past them.
	var cut0: float = maxf(x0, lane.position.x)
	var cut1: float = minf(x1, lane.end.x)
	if cut1 - cut0 < 2.0:
		return
	rect = Rect2(cut0, rect.position.y, cut1 - cut0, rect.size.y)
	if note.talk:
		_draw_tube(rect.grow(3.0), Color(color, 0.1 * alpha))
		draw_rect(rect, Color(color, 0.12 * alpha))
		draw_rect(rect, Color(color, 0.8 * alpha), false, 2.0)
		if share > 0.0:
			draw_rect(Rect2(rect.position, Vector2(rect.size.x * minf(1.0, share), rect.size.y)), Color(GOLD, 0.45 * alpha))
		return
	# A shadow, the glow, a bright rim, the body, a highlight along its top and a bright head.
	_draw_tube(Rect2(rect.position + Vector2(0.0, 3.0), rect.size), Color(0, 0, 0, 0.4 * alpha))
	_draw_tube(rect.grow(tube_h * 0.4), Color(color, 0.08 * alpha))
	_draw_tube(rect.grow(tube_h * 0.2), Color(color, 0.18 * alpha))
	_draw_tube(rect.grow(1.5), Color(color.lightened(0.55), 0.9 * alpha))
	_draw_tube(rect, Color(color.darkened(0.3), 0.95 * alpha))
	_draw_tube(Rect2(rect.position + Vector2(2, 2), Vector2(maxf(rect.size.x - 4.0, 1.0), rect.size.y * 0.42)),
			Color(color.lightened(0.45), 0.55 * alpha))
	# The part sung on pitch, gold, up to the now line while the note sounds.
	if share > 0.0 and now >= note.t:
		var reach: float = rect.size.x if passed else clampf(x_of(now, now) - rect.position.x, 0.0, rect.size.x)
		var fill := Rect2(rect.position, Vector2(reach, rect.size.y))
		var lit: bool = not passed and part.hitting(now) and part.hitting_note == note
		_draw_tube(fill.grow(2.0), Color(GOLD, (0.35 if lit else 0.18) * share * alpha))
		_draw_tube(fill, Color(GOLD.lerp(Color.WHITE, 0.4 if lit else 0.0), (0.45 + 0.5 * share) * alpha))
	if x0 >= lane.position.x:
		var head := Vector2(x0 + tube_h * 0.5, y)
		draw_circle(head, tube_h * 0.5 + 1.5, Color(color.lightened(0.35), 0.95 * alpha))
		draw_circle(head, tube_h * 0.2, Color(1, 1, 1, 0.85 * alpha))


func _draw_now_line(now: float) -> void:
	var x: float = now_x()
	# A beat pulse in its glow.
	var pulse: float = 0.0
	if part.chart.bpm > 0.0 and now >= 0.0:
		var beat: float = (now - part.chart.beat_offset) * part.chart.bpm / 60.0
		pulse = pow(1.0 - fposmod(beat, 1.0), 3.0)
	# A beam, brightest through the middle of the notes, with a bright core through the words too.
	var top := Vector2(x, lane.position.y)
	var mid := Vector2(x, pitch_area().get_center().y)
	var bottom := Vector2(x, lane.end.y)
	for glow: Vector2 in [Vector2(20.0, 0.07 + 0.09 * pulse), Vector2(8.0, 0.2 + 0.16 * pulse)]:
		draw_polyline_colors(PackedVector2Array([top, mid, bottom]),
				PackedColorArray([Color(Ui.ACCENT, glow.y * 0.35), Color(Ui.ACCENT, glow.y), Color(Ui.ACCENT, glow.y * 0.35)]), glow.x)
	draw_line(top, bottom, Color(Ui.ACCENT.lightened(0.35), 0.95), 2.0)
	# Brackets at the pitch to sing next, with a glow.
	var target: int = part.chart.guide_pitch(now, 0.6)
	if target > 0:
		var area: Rect2 = pitch_area()
		var h: float = _tube_h() * 0.5 + 5.0
		var y: float = clampf(y_of(target), area.position.y + h, area.end.y - h)
		for side: float in [-1.0, 1.0]:
			var bx: float = x + side * 10.0
			var bracket := PackedVector2Array([Vector2(bx + side * 5.0, y - h), Vector2(bx, y - h), Vector2(bx, y + h),
					Vector2(bx + side * 5.0, y + h)])
			var live: float = 1.0 if part.heard() else 0.35
			draw_polyline(bracket, Color(Ui.ACCENT, (0.25 + 0.2 * pulse) * live), 6.0)
			draw_polyline(bracket, Color(1, 1, 1, (0.7 + 0.3 * pulse) * live), 2.0)


func _draw_voice(now: float) -> void:
	var area: Rect2 = pitch_area()
	var semitone: float = _semitone()
	# The voice, as it was sung, folded to the octave of the note under it.
	var previous: Vector2 = Vector2.INF
	var previous_at: float = -INF
	for p: Array in part.trace:
		var at: float = float(p[0])
		var shown: float = part.fold(float(p[1]), at)
		var point := Vector2(x_of(at, now), clampf(y_of(shown), area.position.y + 4, area.end.y - 4))
		if point.x < lane.position.x:
			continue
		var color: Color = GREEN if bool(p[2]) else Color(1, 1, 1, 0.75)
		color.a *= _fade(point.x)
		if previous != Vector2.INF and at - previous_at < 0.05 and absf(point.y - previous.y) < semitone * 2.0:
			draw_line(previous, point, Color(color, 0.22), 7.0, true)
			draw_line(previous, point, color, 2.5, true)
		previous = point
		previous_at = at
	# The singer's arrow, with a halo when on the note.
	if part.voice > 0.0:
		var x: float = now_x()
		var shown_now: float = part.fold(part.voice, now - part.latency)
		var y: float = clampf(y_of(shown_now), area.position.y + 8, area.end.y - 8)
		var on: bool = part.hitting(now)
		var color: Color = GREEN if on else Ui.TEXT
		var size: float = 11.0 if compact else 14.0
		if on:
			draw_circle(Vector2(x, y), size * 1.6, Color(GREEN, 0.18))
		draw_colored_polygon(PackedVector2Array([Vector2(x + 3, y), Vector2(x - size * 1.7, y - size), Vector2(x - size * 1.7, y + size)]),
				color)


func _draw_effects(now: float) -> void:
	for flare: Dictionary in _flares:
		var age: float = now - float(flare["born"])
		var f: float = clampf(age / 0.45, 0.0, 1.0)
		var color: Color = flare["color"]
		var r: float = lerpf(_tube_h() * 0.5, _tube_h() * 1.8, f)
		draw_arc(Vector2(now_x(), float(flare["y"])), r, 0.0, TAU, 28, Color(color.lightened(0.3), 0.8 * (1.0 - f)), 3.0, true)
	for s: Dictionary in _sparks:
		var f: float = float(s["life"]) / float(s["span"])
		var c: Color = s["c"]
		var p: Vector2 = s["p"]
		var v: Vector2 = s["v"]
		draw_line(p, p - v.normalized() * (6.0 + 6.0 * (1.0 - f)), Color(c, 1.0 - f), 2.0, true)


func _draw_popups(display: Font) -> void:
	var keep: Array[Dictionary] = []
	var area: Rect2 = pitch_area()
	var big: int = 34 if compact else 44
	for popup: Dictionary in _popups:
		var age: float = (Time.get_ticks_msec() - int(popup["born"])) / 1000.0
		if age > 1.4:
			continue
		keep.append(popup)
		var color: Color = RATING_COLORS.get(popup["text"], Ui.TEXT)
		color.a = clampf(1.6 - age * 1.2, 0.0, 1.0)
		# Bursts in a size over, settles, and rises.
		var bounce: float = 1.0 + 0.35 * maxf(0.0, 1.0 - age * 7.0)
		var y: float = area.position.y + area.size.y * 0.62 - age * 24.0
		var text: String = str(popup["text"])
		var size: int = int(big * bounce)
		# Left of the now line, over what was just sung, so it hides none of what is coming.
		var width: float = display.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
		var x: float = maxf(lane.position.x + 6.0, now_x() - 22.0 - width)
		draw_string_outline(display, Vector2(x, y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, 6, Color(0, 0, 0, 0.6 * color.a))
		draw_string(display, Vector2(x, y), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)
	_popups = keep


## The drive's corner badge: a mic that lights while you're heard, the multiplier and the mic's level; or,
## when no voice arrives, what is wrong, in red, with the mic crossed out.
func _draw_corner(body: Font, display: Font) -> void:
	var trouble: String = part.trouble()
	if trouble != "":
		_draw_trouble(trouble, display)
		return
	var mult: int = part.judge.multiplier
	var hot: bool = mult > 1
	var heard: bool = part.voice > 0.0
	var box := Rect2(lane.position.x + 10.0, lane.position.y + 9.0, 98.0, 42.0)
	_badge.bg_color = Color(0.0, 0.0, 0.03, 0.72)
	_badge.border_color = Color(GREEN, 0.75) if hot else Color(Ui.MUTED, 0.45)
	draw_style_box(_badge, box)
	# The mic: a capsule on a stand.
	var mic := Vector2(box.position.x + 20.0, box.position.y + 15.0)
	var mic_color: Color = GREEN if heard else Color(Ui.TEXT, 0.75)
	draw_circle(mic + Vector2(0, -3), 5.0, mic_color)
	draw_circle(mic + Vector2(0, 3), 5.0, mic_color)
	draw_rect(Rect2(mic.x - 5.0, mic.y - 3.0, 10.0, 6.0), mic_color)
	draw_arc(mic + Vector2(0, 3), 8.5, 0.0, PI, 12, mic_color, 2.0, true)
	draw_line(mic + Vector2(0, 11.5), mic + Vector2(0, 16), mic_color, 2.0)
	draw_line(mic + Vector2(-5, 16), mic + Vector2(5, 16), mic_color, 2.0)
	var text: String = "x%d" % mult
	draw_string_outline(display, Vector2(box.position.x + 40.0, box.position.y + 30.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 26, 4,
			Color(0, 0, 0, 0.6))
	draw_string(display, Vector2(box.position.x + 40.0, box.position.y + 30.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 26,
			GREEN if hot else Ui.TEXT)
	# The mic's level along the badge's foot.
	var meter := Rect2(box.position.x + 8.0, box.end.y - 7.0, box.size.x - 16.0, 3.0)
	draw_rect(meter, Color(1, 1, 1, 0.12))
	var fill: float = clampf((part.level_db + 60.0) / 60.0, 0.0, 1.0)
	draw_rect(Rect2(meter.position, Vector2(meter.size.x * fill, meter.size.y)), GREEN if heard else Color(Ui.MUTED, 0.7))
	if not part.listening():
		var y: float = box.end.y + 20.0
		draw_string_outline(body, Vector2(box.position.x, y), part.status(), HORIZONTAL_ALIGNMENT_LEFT, lane.size.x * 0.4, 15, 4,
				Color(0, 0, 0, 0.7))
		draw_string(body, Vector2(box.position.x, y), part.status(), HORIZONTAL_ALIGNMENT_LEFT, lane.size.x * 0.4, 15, Ui.WARM)


func _draw_trouble(text: String, display: Font) -> void:
	var width: float = display.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 26).x
	var box := Rect2(lane.position.x + 10.0, lane.position.y + 9.0, width + 62.0, 42.0)
	var beat: float = 0.5 + 0.5 * sin(Time.get_ticks_msec() * 0.006)
	_badge.bg_color = Color(0.55 + 0.12 * beat, 0.06, 0.08, 0.94)
	_badge.border_color = Color(1.0, 0.55, 0.5, 0.95)
	draw_style_box(_badge, box)
	var mic := Vector2(box.position.x + 24.0, box.get_center().y - 2.0)
	draw_circle(mic + Vector2(0, -5), 5.0, Color.WHITE)
	draw_circle(mic + Vector2(0, 1), 5.0, Color.WHITE)
	draw_rect(Rect2(mic.x - 5.0, mic.y - 5.0, 10.0, 6.0), Color.WHITE)
	draw_arc(mic + Vector2(0, 1), 8.5, 0.0, PI, 12, Color.WHITE, 2.0, true)
	draw_line(mic + Vector2(0, 9.5), mic + Vector2(0, 14), Color.WHITE, 2.0)
	draw_line(mic + Vector2(-12, -12), mic + Vector2(12, 15), _badge.bg_color, 7.0)
	draw_line(mic + Vector2(-12, -12), mic + Vector2(12, 15), Color.WHITE, 2.5, true)
	draw_string(display, Vector2(box.position.x + 46.0, box.get_center().y + 9.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 26, Color.WHITE)


## A rounded bar: a rectangle with half-circle ends.
func _draw_tube(rect: Rect2, color: Color) -> void:
	var r: float = rect.size.y * 0.5
	if rect.size.x <= rect.size.y:
		draw_circle(rect.get_center(), maxf(r, rect.size.x * 0.5), color)
		return
	draw_rect(Rect2(rect.position.x + r, rect.position.y, rect.size.x - 2.0 * r, rect.size.y), color)
	draw_circle(Vector2(rect.position.x + r, rect.get_center().y), r, color)
	draw_circle(Vector2(rect.end.x - r, rect.get_center().y), r, color)


## A rectangle shaded from `top` to `bottom`, fading out over `fade` px at its left and right ends.
func _band(rect: Rect2, top: Color, bottom: Color, fade: float) -> void:
	var xs: Array[float] = [rect.position.x, rect.position.x + fade, rect.end.x - fade, rect.end.x]
	var edge: Array[float] = [0.0, 1.0, 1.0, 0.0]
	for i: int in 3:
		var l: float = xs[i]
		var r: float = xs[i + 1]
		draw_polygon(PackedVector2Array([Vector2(l, rect.position.y), Vector2(r, rect.position.y), Vector2(r, rect.end.y),
				Vector2(l, rect.end.y)]), PackedColorArray([Color(top, top.a * edge[i]), Color(top, top.a * edge[i + 1]),
				Color(bottom, bottom.a * edge[i + 1]), Color(bottom, bottom.a * edge[i])]))


## A line across the lane at y that fades out at both ends; `neon` gives it a glow.
func _edge(y: float, color: Color, fade: float, neon: bool) -> void:
	var points := PackedVector2Array([Vector2(lane.position.x, y), Vector2(lane.position.x + fade, y),
			Vector2(lane.end.x - fade, y), Vector2(lane.end.x, y)])
	var gone := Color(color, 0.0)
	if neon:
		var glow := Color(color, 0.22 * color.a)
		draw_polyline_colors(points, PackedColorArray([gone, glow, glow, gone]), 7.0)
		var core := Color(color.lightened(0.2), 0.85 * color.a)
		draw_polyline_colors(points, PackedColorArray([gone, core, core, gone]), 1.5)
	else:
		draw_polyline_colors(points, PackedColorArray([gone, color, color, gone]), 1.0)


## How strongly to draw what sits at x: full from the now line to near the lane's right end, where what
## is coming slides in out of nothing; behind the line the past dims away toward the left end.
func _fade(x: float) -> float:
	var right: float = clampf((lane.end.x - x) / 80.0, 0.0, 1.0)
	var nx: float = now_x()
	if x >= nx:
		return right
	return sqrt(clampf((x - lane.position.x) / maxf(nx - lane.position.x, 1.0), 0.0, 1.0)) * right


# --- Lyrics -----------------------------------------------------------------------------------

## The song's words, each {text, t, end, talk, phrase, row, w, at}: a note with a word starts one, a "-"
## note carries the one before. Rows: two, so a word that would run into the one before it in the
## strip drops to the other; when both are taken (a chart's words bunched up), it waits in the row that
## frees first, drawn at `at`, a moment after its note.
func _ensure_words(font: Font) -> void:
	var speed: float = px_per_second()
	if _words_for == part.chart and is_equal_approx(_rows_for_speed, speed):
		return
	_words_for = part.chart
	_rows_for_speed = speed
	_words.clear()
	for note: VocalChart.VNote in part.chart.notes:
		if note.word == "-" or note.word == "":
			if not _words.is_empty() and int(_words[-1]["phrase"]) == note.phrase:
				_words[-1]["end"] = note.end_time()
			continue
		_words.append({"text": note.word, "t": note.t, "end": note.end_time(), "talk": note.talk, "phrase": note.phrase})
	var row_end: Array[float] = [-INF, -INF]
	var space: float = font.get_string_size(" ", HORIZONTAL_ALIGNMENT_LEFT, -1, word_size).x
	for w: Dictionary in _words:
		var width: float = font.get_string_size(str(w["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, word_size).x
		w["w"] = width
		var t: float = float(w["t"])
		var row: int = 0
		if t < row_end[0]:
			row = 1 if t >= row_end[1] or row_end[1] < row_end[0] else 0
		w["row"] = row
		w["at"] = maxf(t, row_end[row])
		row_end[row] = float(w["at"]) + (width + space) / speed


## The word being sung at `now`: how far out it pops, 0..1.
func _pop(w: Dictionary, now: float) -> float:
	var t: float = float(w["t"])
	var e: float = maxf(float(w["end"]), t + 0.12)
	if now < t - 0.02 or now > e + POP_OUT:
		return 0.0
	if now < t + POP_IN:
		return ease(clampf((now - t + 0.02) / (POP_IN + 0.02), 0.0, 1.0), 0.4)
	if now <= e:
		return 1.0
	return 1.0 - ease((now - e) / POP_OUT, 1.6)


func _draw_strip(now: float, display: Font) -> void:
	if not part.chart.has_lyrics:
		return
	var font: Font = Ui.font()
	_ensure_words(font)
	var span: Vector2 = _visible_span(now)
	var area: Rect2 = pitch_area()
	var row_h: float = strip_h * 0.5
	var shown: Array[Dictionary] = []
	var popped: Dictionary = {}
	var popped_amount: float = 0.0
	for w: Dictionary in _words:
		if float(w["end"]) < span.x - 1.0:
			continue
		if float(w["t"]) > span.y:
			break
		shown.append(w)
		var amount: float = _pop(w, now)
		if amount > popped_amount:
			popped = w
			popped_amount = amount
	for w: Dictionary in shown:
		var t: float = float(w["t"])
		var x: float = x_of(float(w["at"]), now)
		var y: float = area.end.y + row_h * (float(w["row"]) + 1.0) - 6.0
		var sung: bool = now >= float(w["end"])
		var color: Color = Ui.TEXT
		if sung:
			color = Color(Ui.ACCENT, 0.7)
		elif bool(w["talk"]):
			color = TALK
		# Words come in faint at the right and brighten as they near the now line; sung ones dim away.
		var due: float = clampf((t - now) / seconds_ahead, 0.0, 1.0)
		color.a *= lerpf(1.0, 0.55, due) * _fade(x + float(w["w"]) * 0.5)
		if (is_same(w, popped) and popped_amount > 0.0) or color.a <= 0.01:
			continue
		draw_string_outline(font, Vector2(x, y), str(w["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, word_size, 5,
				Color(0, 0, 0, 0.75 * color.a))
		draw_string(font, Vector2(x, y), str(w["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, word_size, color)
	# The word being sung, out of its row and big on the now line, drawn last so it is never hidden.
	if not popped.is_empty() and popped_amount > 0.0:
		var size: int = int(round(lerpf(float(word_size), float(word_size) * pop_scale, popped_amount)))
		var width: float = display.get_string_size(str(popped["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
		var x: float = maxf(lane.position.x + 4.0, x_of(float(popped["at"]), now) - width * 0.15 * popped_amount)
		var base_y: float = area.end.y + row_h * (float(popped["row"]) + 1.0) - 6.0
		var y: float = lerpf(base_y, area.end.y + strip_h * 0.5 + size * 0.36, popped_amount)
		var hit: bool = part.hitting_until >= float(popped["t"])
		var color: Color = Color.WHITE.lerp(GREEN, popped_amount) if hit else (TALK if bool(popped["talk"]) else Color.WHITE)
		# A glowing pill behind it, so the words it covers don't read through, with a bar along its foot
		# sweeping through as the word is held.
		var plate := Rect2(x - 10.0, y - size * 0.86, width + 20.0, size * 1.22)
		var glow: Color = GREEN if hit else (TALK if bool(popped["talk"]) else Color(0.7, 0.72, 0.8))
		_pill.bg_color = Color(0.015, 0.02, 0.05, 0.9 * popped_amount)
		_pill.border_color = Color(glow, 0.8 * popped_amount)
		_pill.shadow_color = Color(glow, 0.3 * popped_amount)
		draw_style_box(_pill, plate)
		var t0: float = float(popped["t"])
		var held: float = clampf((now - t0) / maxf(float(popped["end"]) - t0, 0.1), 0.0, 1.0)
		var bar := Rect2(plate.position.x + 8.0, plate.end.y - 6.0, plate.size.x - 16.0, 3.0)
		draw_rect(bar, Color(1, 1, 1, 0.12 * popped_amount))
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * held, bar.size.y)), Color(glow, 0.95 * popped_amount))
		draw_string_outline(display, Vector2(x, y), str(popped["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, size, 16,
				Color(glow, 0.16 * popped_amount))
		draw_string_outline(display, Vector2(x, y), str(popped["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, size, 7,
				Color(0, 0, 0, 0.8))
		draw_string(display, Vector2(x, y), str(popped["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)


## Sing mode's lyric lines under the lane: the current line, its words rising and brightening as they
## come due and the one being sung popped out, and the next line under it. A new line slides up.
func _draw_lines(now: float, display: Font, body: Font) -> void:
	if not part.chart.has_lyrics:
		return
	var index: int = part.chart.phrase_at(now)
	if index < 0:
		return
	if index != _line_index:
		_line_index = index
		_line_since_ms = Time.get_ticks_msec()
	var slide: float = 1.0 - ease(clampf((Time.get_ticks_msec() - _line_since_ms) / 260.0, 0.0, 1.0), 0.35)
	var size: Vector2 = get_viewport_rect().size
	draw_rect(Rect2(0, lines_top, size.x, line_size * 2.6 + 20.0), Color(0.02, 0.025, 0.04, 0.6))
	var center_y: float = lines_top + line_size * 1.35 + slide * 40.0
	_draw_line_words(part.chart.phrases[index], now, Vector2(size.x * 0.5, center_y), display, line_size, true, 1.0 - slide)
	if index + 1 < part.chart.phrases.size():
		_draw_line_words(part.chart.phrases[index + 1], now, Vector2(size.x * 0.5, center_y + line_size * 1.15), body,
				int(line_size * 0.58), false, 1.0 - slide * 0.6)


func _draw_line_words(phrase: VocalChart.Phrase, now: float, center: Vector2, font: Font, font_size: int, live: bool,
		alpha: float) -> void:
	var words: Array[Dictionary] = []
	for note: VocalChart.VNote in phrase.notes:
		if note.word == "-" or note.word == "":
			if not words.is_empty():
				words[-1]["end"] = note.end_time()
			continue
		words.append({"text": note.word, "t": note.t, "end": note.end_time(), "talk": note.talk})
	var space: float = font.get_string_size(" ", HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	var total: float = 0.0
	for w: Dictionary in words:
		w["width"] = font.get_string_size(str(w["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
		total += float(w["width"]) + space
	var x: float = center.x - (total - space) * 0.5
	var popped: Dictionary = {}
	var popped_amount: float = 0.0
	var popped_x: float = 0.0
	if live:
		var at: float = x
		for w: Dictionary in words:
			var amount: float = _pop(w, now)
			if amount > popped_amount:
				popped = w
				popped_amount = amount
				popped_x = at
			at += float(w["width"]) + space
	# The line makes room for the popped word: the words before it step left, the ones after it right.
	var popped_size: int = int(round(lerpf(float(font_size), float(font_size) * 1.55, popped_amount)))
	var popped_width: float = 0.0
	var room: float = 0.0
	if not popped.is_empty():
		popped_width = font.get_string_size(str(popped["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, popped_size).x
		room = maxf(0.0, popped_width - float(popped["width"])) * 0.5
	var before: bool = true
	for w: Dictionary in words:
		var color: Color = Color(Ui.MUTED, 0.85)
		var lift: float = 0.0
		var shift: float = 0.0
		if not popped.is_empty():
			if is_same(w, popped):
				before = false
			else:
				shift = -room if before else room
		if live:
			var t: float = float(w["t"])
			if now >= float(w["end"]):
				color = Ui.ACCENT
			else:
				# Coming due: rises into place and brightens over its last half second.
				var due: float = clampf((t - now) / 0.5, 0.0, 1.0)
				color = Color(Ui.TEXT, lerpf(1.0, 0.6, due))
				lift = 6.0 * due
			if bool(w["talk"]):
				color = color.lerp(TALK, 0.5)
		color.a *= alpha
		if not (live and is_same(w, popped) and popped_amount > 0.0):
			draw_string(font, Vector2(x + shift, center.y + lift), str(w["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)
		x += float(w["width"]) + space
	if not popped.is_empty():
		# Popped out: bigger, centred on where it sits in the line.
		var size: int = popped_size
		var width: float = popped_width
		var px: float = popped_x + float(popped["width"]) * 0.5 - width * 0.5
		var hit: bool = part.hitting_until >= float(popped["t"])
		var color: Color = Color.WHITE.lerp(GREEN, popped_amount) if hit else (TALK if bool(popped["talk"]) else Color.WHITE)
		color.a *= alpha
		draw_string_outline(font, Vector2(px, center.y + size * 0.12), str(popped["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, size, 10,
				Color(0, 0, 0, 0.7 * alpha))
		draw_string(font, Vector2(px, center.y + size * 0.12), str(popped["text"]), HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)
