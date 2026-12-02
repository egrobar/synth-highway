## Windows browsers (2026-12-01, Evan: "lagging like crazy on windows. basically unplayable").
##
## Every browser on Windows (Chrome, Edge, Firefox) draws WebGL through ANGLE on Direct3D 11, and Godot
## 4.7.2's Compatibility renderer (the Web build's) has paths that cost next to nothing in a Mac or Linux
## browser and a great deal there. The upstream fixes are all after 4.7.2, the latest release, so this file
## steers round the two this game meets, in Windows browsers only: the Mac's web look and the desktop game
## are unchanged.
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
## (The third, a 3D render scale under 1.0, stretches the stencil on the CPU every frame, #119317: this game
## never lowers it. Keep it that way on the Web.)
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

static var _forced := false
static var _installed := false


## Whether this run takes the Windows path: a Web build in a Windows browser, or the test flag in any
## browser. Never off the Web: the desktop game has no ANGLE.
static func active() -> bool:
	return OS.has_feature("web") and (_forced or OS.has_feature("web_windows"))


## Call first thing in main._ready with the parsed user args, before any world is built.
static func setup(options: Dictionary) -> void:
	if not OS.has_feature("web") or _installed or not ClassDB.class_exists("JavaScriptBridge"):
		return
	_forced = options.has("web-windows") or bool(JavaScriptBridge.eval(URL_FLAG_JS, true))
	if not active():
		return
	_installed = true
	var hook := str(JavaScriptBridge.eval(BUFFER_HINTS_JS, true))
	var gpu := str(JavaScriptBridge.eval(RENDERER_JS, true))
	print("[web-windows] %s; SSAO off, skinned buffers DYNAMIC_COPY (%s); GPU: %s"
		% ["forced for a test" if _forced and not OS.has_feature("web_windows") else "Windows browser", hook, gpu])


## How many skinned-mesh buffers the hook has changed so far (-1 where it is not installed). For tests.
static func swapped_buffers() -> int:
	if not _installed:
		return -1
	return int(JavaScriptBridge.eval("window.__synthD3DHints ? window.__synthD3DHints() : -1", true))
