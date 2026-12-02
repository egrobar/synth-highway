## Windows browsers (2026-12-01, Evan: "lagging like crazy on windows. basically unplayable").
##
## Every browser on Windows (Chrome, Edge, Firefox) draws WebGL through ANGLE on Direct3D 11, and Godot
## 4.7.2's Compatibility renderer (the Web build's) has paths that cost next to nothing in a Mac or Linux
## browser and a great deal there. The upstream fixes are all after 4.7.2, the latest release, so this file
## steers round the two this game meets, and caps the pixels it draws (3, below), in Windows browsers only:
## the Mac's web look and the desktop game are unchanged.
##
## 1. MSAA (project.godot: 4x) with anything that reads the depth buffer: here SSAO, which the high-detail
##    stack (Settings.high_graphics, on by default) turns on. Each frame the multisampled depth AND stencil
##    is copied into a back buffer for it, and ANGLE resolves multisampled stencil on the CPU.
##    godotengine/godot#124323: 1.5 -> 10.3 ms a frame at 1904x985 on an RTX 4060, more at fullscreen and on
##    weaker GPUs; fixed by #124342 for 4.8. Here: no SSAO (theme_world.gd). MSAA stays: the lane lines and
##    neon edges need it, and no material here reads the depth buffer, so without SSAO nothing is copied.
##    (The Compatibility renderer has no SSIL, SSR or volumetric fog, so SSAO was the only one of the stack
##    that drew there.)
## 2. Skinned meshes. The renderer skins each one into a vertex buffer it creates as DYNAMIC_DRAW, and ANGLE
##    never binds a DYNAMIC_DRAW buffer to a draw: it copies it into a streaming buffer at every draw, reading
##    back what the GPU has just written. #124204 (50 animated characters on an RTX 4080: 560 fps on native
##    GL, 100 on ANGLE's D3D11, 220 with the fix) creates those buffers DYNAMIC_COPY instead, which ANGLE
##    treats as static and binds directly; not merged (4.9). Here: setup() wraps WebGL2's bufferData so an
##    allocation shaped like those (ARRAY_BUFFER, size only, no data, DYNAMIC_DRAW) asks for DYNAMIC_COPY.
##    The 2D ninepatch buffer (256 bytes, written by the CPU) is the only other allocation of that shape, and
##    the 1 KB floor leaves it alone.
## A 3D render scale under 1.0 stretches the stencil on the CPU every frame there (#119317): this game never
## lowers it, and 3 (below) cuts pixels without it. Keep it that way on the Web.
##
## Testing on the Mac: --web-windows, or ?web-windows on a page served from localhost, takes the Windows path
## in any browser, so the look and the hook can be checked here. The speed-up itself only shows on Windows.
## The page's console gets one [web-windows] line saying what was done and which GPU the browser drew with,
## for a Windows player to send back.
extends RefCounted

## The JavaScript side of 2 (see the header). Idempotent; window.__synthD3DHints() reads how many buffers
## it has changed so far.
const BUFFER_HINTS_JS := """
(function () {
	if (window.__synthD3DHints) { return 'already'; }
	var gl2 = window.WebGL2RenderingContext;
	if (!gl2 || !gl2.prototype.bufferData) { return 'no webgl2'; }
	var original = gl2.prototype.bufferData;
	var swapped = 0;
	gl2.prototype.bufferData = function (target, sizeOrData, usage) {
		// ARRAY_BUFFER 0x8892, DYNAMIC_DRAW 0x88E8 -> DYNAMIC_COPY 0x88EA. Emscripten passes a bare size
		// for glBufferData(..., nullptr, ...), and the heap plus an offset when there is data.
		if (target === 0x8892 && usage === 0x88E8 && typeof sizeOrData === 'number' && sizeOrData >= 1024) {
			var a = Array.prototype.slice.call(arguments);
			a[2] = 0x88EA;
			swapped++;
			return original.apply(this, a);
		}
		return original.apply(this, arguments);
	};
	window.__synthD3DHints = function () { return swapped; };
	return 'installed';
})()
"""

## The GPU the browser draws with, unmasked where the browser allows it (Chrome and Edge do; Firefox gives
## a rounded name). On Windows it ends "Direct3D11 ...": what the console line reports.
const RENDERER_JS := """
(function () {
	try {
		var c = document.querySelector('canvas');
		var gl = c && c.getContext('webgl2');
		if (!gl) { return 'unknown'; }
		var ext = gl.getExtension('WEBGL_debug_renderer_info');
		return String(gl.getParameter(ext ? ext.UNMASKED_RENDERER_WEBGL : gl.RENDERER));
	} catch (e) { return 'unknown'; }
})()
"""

## ?web-windows on a page served from this machine (a test page), never on the released game's host.
const URL_FLAG_JS := """
(function () {
	var h = location.hostname;
	return (h === 'localhost' || h === '127.0.0.1') && new URLSearchParams(location.search).has('web-windows');
})()
"""

## 3. Pixels (2026-12-01, after v13: "still lagging. not as bad as before but still a lot", yet smooth when
##    the same PC played it in a small side panel, with ~4 ms of main-thread work a frame): the GPU's per-pixel
##    work is what is left. Godot sizes the canvas from window.devicePixelRatio, read live every frame
##    (library_godot_display.js updateSize), so DPR_JS caps the pixels it is told about: the canvas is drawn at
##    most BUDGETS[level] pixels and the browser stretches it to the window, which costs the GPU next to nothing.
##    Lowering Godot's own 3D render scale instead would hit #119317 (a scaled stencil copy on the CPU every
##    frame). Input maps by the canvas's real size against its CSS size, so clicks stay where they land.
##    The Governor starts at the game's design size (1600x900) and steps down, a level at a time, while the
##    frames run under ~50 fps: fewer pixels, then 2x MSAA, then none. A step is kept for the next visit
##    (user://web_quality.cfg). A step that does not make the frames faster is undone and the stepping stops
##    for the visit (a browser capping its own frame rate, Chrome's Energy saver at 30 fps, is not helped by
##    fewer pixels), so it never blurs the game for nothing and cannot oscillate.

## The JavaScript side of 3: window.devicePixelRatio, capped so the canvas holds at most
## window.__synthPixelBudget pixels (0: uncapped). Idempotent.
const DPR_JS := """
(function () {
	if (window.__synthDpr) { return 'already'; }
	var desc = Object.getOwnPropertyDescriptor(window, 'devicePixelRatio')
		|| Object.getOwnPropertyDescriptor(Object.getPrototypeOf(window), 'devicePixelRatio');
	if (!desc || !desc.get) { return 'no devicePixelRatio accessor'; }
	var real = desc.get;
	window.__synthPixelBudget = 0;
	Object.defineProperty(window, 'devicePixelRatio', { configurable: true, get: function () {
		var r = real.call(window) || 1;
		var b = window.__synthPixelBudget;
		if (!b) { return r; }
		var css = Math.max(1, window.innerWidth * window.innerHeight);
		return Math.max(0.35, Math.min(r, Math.sqrt(b / css)));
	} });
	window.__synthDpr = function () { return [real.call(window), window.devicePixelRatio, window.innerWidth, window.innerHeight]; };
	return 'installed';
})()
"""

## The Governor's levels: the most canvas pixels, and the MSAA drawn at them. Level 0 is the game's design
## size, 1600x900, at the project's 4x MSAA.
const BUDGETS: Array[int] = [1440000, 1000000, 1000000, 640000, 640000, 400000]
const MSAA: Array[int] = [Viewport.MSAA_4X, Viewport.MSAA_4X, Viewport.MSAA_2X, Viewport.MSAA_2X, Viewport.MSAA_DISABLED,
	Viewport.MSAA_DISABLED]
const LEVEL_FILE := "user://web_quality.cfg"

static var _forced := false
static var _installed := false


## Whether this run takes the Windows path: a Web build in a Windows browser, or the test flag in any
## browser. Never off the Web: the desktop game has no ANGLE.
static func active() -> bool:
	return OS.has_feature("web") and (_forced or OS.has_feature("web_windows"))


## Call first thing in main._ready with the parsed user args, before any world is built. `host` gets the
## Governor (3). Test options: --web-windows (the Windows path anywhere), --web-level=N (start at level N),
## --web-slow-ms=X (step down while the median frame is over X ms; 20 by default).
static func setup(options: Dictionary, host: Node) -> void:
	if not OS.has_feature("web") or _installed or not ClassDB.class_exists("JavaScriptBridge"):
		return
	_forced = options.has("web-windows") or bool(JavaScriptBridge.eval(URL_FLAG_JS, true))
	if not active():
		return
	_installed = true
	var hook := str(JavaScriptBridge.eval(BUFFER_HINTS_JS, true))
	var gpu := str(JavaScriptBridge.eval(RENDERER_JS, true))
	var dpr := str(JavaScriptBridge.eval(DPR_JS, true))
	print("[web-windows] %s; SSAO off, skinned buffers DYNAMIC_COPY (%s), pixel cap (%s); GPU: %s"
		% ["forced for a test" if _forced and not OS.has_feature("web_windows") else "Windows browser", hook, dpr, gpu])
	var governor := Governor.new()
	governor.name = "WebWindowsGovernor"
	governor.slow_ms = float(options.get("web-slow-ms", 20.0))
	governor.start_level = int(options.get("web-level", -1))
	host.add_child(governor)


## Watches the frame times and steps the pixel budget and MSAA down while the game runs slowly (3).
class Governor:
	extends Node

	## A median frame over this (ms) is slow: under ~50 fps.
	var slow_ms := 20.0
	## -1: the level saved from the last visit, else 0.
	var start_level := -1
	var level := 0
	## A step on trial (2026-12-01, Evan: the lag "is chrome only edge is fine"): a browser that caps the frame
	## rate itself, as Chrome's Energy saver does at 30 fps, reads as slow at every level, and stepping down
	## would only blur the game. So each step must speed the frames up by at least STEP_GAIN, or it is undone
	## and the Governor stops for this visit. _trial_from is the level stepped down from (-1: none on trial),
	## _trial_median its median frame. Only a step that helped is saved for the next visit.
	const STEP_GAIN := 0.1
	var settled := false
	var _trial_from := -1
	var _trial_median := 0.0
	var _intervals: PackedFloat32Array = PackedFloat32Array()
	var _last_usec := 0
	var _cooldown_until_usec := 0

	func _ready() -> void:
		process_mode = Node.PROCESS_MODE_ALWAYS
		var saved := ConfigFile.new()
		var from_file := 0
		if saved.load(LEVEL_FILE) == OK:
			from_file = int(saved.get_value("web", "level", 0))
		apply(clampi(start_level if start_level >= 0 else from_file, 0, BUDGETS.size() - 1), "start")

	func apply(new_level: int, why: String) -> void:
		level = new_level
		JavaScriptBridge.eval("window.__synthPixelBudget = %d" % BUDGETS[level], true)
		get_viewport().msaa_3d = MSAA[level] as Viewport.MSAA
		_intervals.clear()
		# The canvas and its buffers are rebuilt on the next frame: let that frame pass before judging again.
		_cooldown_until_usec = Time.get_ticks_usec() + 2000000
		print("[web-windows] level %d (%s): at most %d pixels, MSAA %s; canvas %s"
			% [level, why, BUDGETS[level], ["off", "2x", "4x", "8x"][MSAA[level]],
			str(JavaScriptBridge.eval("window.__synthDpr ? JSON.stringify(window.__synthDpr()) : ''", true))])

	func _process(_delta: float) -> void:
		# The wall clock, not delta: on the Web delta is smoothed (a 250 ms frame reads as ~120 ms).
		var now := Time.get_ticks_usec()
		var gap := float(now - _last_usec) / 1000.0
		_last_usec = now
		if now < _cooldown_until_usec or gap <= 0.0 or gap > 250.0:
			return  # a fresh level, the first frame, or a hitch or a hidden tab: not a measure of steady speed
		_intervals.append(gap)
		if _intervals.size() < 90:
			return
		var sorted := _intervals.duplicate()
		sorted.sort()
		var median := sorted[sorted.size() >> 1]
		_intervals.clear()
		if _trial_from >= 0:
			if median > _trial_median * (1.0 - STEP_GAIN):
				# Fewer pixels did not make the frames faster: the GPU is not what holds them back.
				var from := _trial_from
				_trial_from = -1
				settled = true
				apply(from, "level %d did not help (%.1f -> %.1f ms): the frame rate is capped elsewhere" % [level,
					_trial_median, median])
				_save(from)
				return
			_trial_from = -1
			_save(level)
		if settled:
			return
		if median > slow_ms and level < BUDGETS.size() - 1:
			_trial_from = level
			_trial_median = median
			apply(level + 1, "median frame %.1f ms" % median)

	func _save(saved_level: int) -> void:
		var cfg := ConfigFile.new()
		cfg.set_value("web", "level", saved_level)
		cfg.save(LEVEL_FILE)


## How many skinned-mesh buffers the hook has changed so far (-1 where it is not installed). For tests.
static func swapped_buffers() -> int:
	if not _installed:
		return -1
	return int(JavaScriptBridge.eval("window.__synthD3DHints ? window.__synthD3DHints() : -1", true))
