class_name BattleScreen
extends Control
## The battle's screens outside a run (Battle, battle.gd), drawn over the rolling world like the
## title, in the region's style (Ui):
##   "connect":   host a battle, or join one by its lobby code (online) or the host's address (LAN).
##   "lobby":     the code to share, four seats, each racer's song suggestion, the difficulty
##                (the host's to change), and the host's Draw.
##   "standings": after your run, the live order while the others finish, then the final results.
## And the draw's reveal (play_reveal): the suggestions spin and land on the song that will be raced.
##
## Every screen has a Back (or Leave) button in its top-left corner for the mouse, which acts as
## Escape does ("back").
##
## The code box takes a paste (2026-12-08, Evan: "add paste into the code spot"): Ctrl+V / Cmd+V, or the
## Paste button beside it, and a pasted message keeps just the code in it (paste_text). In a browser
## Godot cancels every key press on its canvas, Cmd+V included, so the browser never pasted: while the
## box has focus, a listener ahead of Godot's lets that one shortcut through and hands the paste event's
## text over (_arm_web_paste). The button reads the clipboard itself (navigator.clipboard), which a page
## may refuse; then it says to press the keys.
##
## main.gd owns the keys and the network and calls present(model) whenever something changes; this
## only draws, and says what was clicked through `acted`. The models:
##   connect   {"kind", "online": bool, "lan": bool, "input": ""|"code"|"address", "busy": bool, "message"}
##   lobby     {"kind", "code" (Copy / C puts it on the clipboard: copy_code), "transport",
##              "slots": [{"empty", "name", "host", "me", "suggestion"}],
##              "difficulty", "practice": {"on": bool, "text"} (the host's P, for everyone),
##              "sing": bool (this racer's own V: singing over the race, on songs with a vocal chart),
##              "sing_offered": bool (false: no button or hint for it, as a web page without the mic),
##              "is_host", "can_draw", "draw_note", "ping": int, "message"}
##   standings {"kind", "final": bool, "headline", "rows": [{"place", "name", "score", "detail", "me",
##              "dim"}], "is_host", "can_end" (the host, others still driving: X / End the song)}

signal acted(action: String, arg: Variant)

const SEATS := 4
const LEVELS: Array[String] = ["easy", "normal", "hard", "expert"]

var _content: Control
var _input: LineEdit
## Which box it is: "code", "address", or "" for none.
var _input_kind: String = ""
var _reveal: Control
## The lobby's code (or address) as shown, for Copy; its button's label, and until when it reads
## "Copied" (the lobby redraws on every ping change, so the state outlives one drawing).
var _code: String = ""
var _copy_label: Label
var _copied_until: int = 0
## Web paste (see the header): the callbacks the page's listeners call, kept alive here, and whether
## the page is passing Cmd/Ctrl+V through to the browser right now.
var _paste_cb: JavaScriptObject
var _paste_fail_cb: JavaScriptObject
var _paste_armed: bool = false
var _paste_note: Label

## Installs the page's paste listeners once: a keydown listener that runs before Godot's and stops a
## Cmd/Ctrl+V from reaching it (so the browser pastes instead of Godot cancelling it), and a paste
## listener that hands the text to the game. Both do nothing unless the game arms them.
const _WEB_PASTE_JS := """
if (!window.__shPaste) {
  window.__shPaste = {armed: false, cb: null, fail: null};
  window.addEventListener('keydown', function (e) {
    if (window.__shPaste.armed && (e.ctrlKey || e.metaKey) && !e.altKey && e.code === 'KeyV') {
      e.stopImmediatePropagation();
    }
  }, true);
  window.addEventListener('paste', function (e) {
    if (!window.__shPaste.armed || !window.__shPaste.cb) return;
    window.__shPaste.cb((e.clipboardData && e.clipboardData.getData('text')) || '');
  }, true);
}
"""


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func present(model: Dictionary) -> void:
	# What the player had typed in the code box survives a redraw (a sign-in finishing, a message).
	# A code doesn't carry over to the address box, nor an address to the code's.
	var typed: String = _input.text if _input and _input_kind == str(model.get("input", "")) else ""
	_input_kind = str(model.get("input", ""))
	if _content:
		_content.queue_free()
	_input = null
	_content = Control.new()
	_content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_content)
	if _reveal:
		move_child(_reveal, -1)
	match str(model.get("kind", "")):
		"connect":
			_draw_connect(model)
		"lobby":
			_draw_lobby(model)
		"standings":
			_draw_standings(model)
	if _input and not typed.is_empty():
		_input.text = typed
		_input.caret_column = typed.length()


func has_input_focus() -> bool:
	return _input != null and _input.has_focus()


func _process(_delta: float) -> void:
	_arm_web_paste(is_instance_valid(_input) and _input.has_focus() and is_visible_in_tree())


func _exit_tree() -> void:
	_arm_web_paste(false)


## Puts `text` in the code box: for a lobby code, the six-character code in it (a whole "join my battle:
## ABC123" message pasted at once keeps ABC123), else the letters and digits, upper case; for an address,
## the text without spaces.
func paste_text(text: String) -> void:
	if not is_instance_valid(_input):
		return
	var clean: String = text.strip_edges()
	if _input.max_length == 6:
		# Of the six-character words in it, the one that looks most like a code: written in capitals
		# as the game shows codes, or with a digit in it ("Join me! Code QW12ER, thanks" keeps QW12ER,
		# not THANKS). On a tie, the last.
		var found: String = ""
		var best: int = -1
		var regex := RegEx.create_from_string("(?<![A-Za-z0-9])[A-Za-z0-9]{6}(?![A-Za-z0-9])")
		var digit := RegEx.create_from_string("[0-9]")
		for m: RegExMatch in regex.search_all(clean):
			var word: String = m.get_string()
			var score: int = (2 if word == word.to_upper() else 0) + (2 if digit.search(word) != null else 0)
			if score >= best:
				best = score
				found = word.to_upper()
		if found.is_empty():
			var kept: PackedStringArray = []
			for c: String in clean.to_upper():
				if (c >= "A" and c <= "Z") or (c >= "0" and c <= "9"):
					kept.append(c)
			found = "".join(kept).left(6)
		clean = found
	else:
		clean = clean.replace(" ", "").left(_input.max_length)
	if clean.is_empty():
		_note("Nothing to paste: copy the code first.")
		return
	_input.text = clean
	_input.caret_column = clean.length()
	_input.grab_focus()
	_note("")


## The Paste button: the clipboard straight into the box. A browser may refuse the page the clipboard
## (permissions, or the game's frame): then the note says to press the keys, which always work.
func paste_from_clipboard() -> void:
	if not OS.has_feature("web"):
		paste_text(DisplayServer.clipboard_get())
		return
	_ensure_web_paste()
	JavaScriptBridge.eval("""
navigator.clipboard.readText().then(function (t) { if (window.__shPaste.cb) window.__shPaste.cb(t); })
  .catch(function (e) { if (window.__shPaste.fail) window.__shPaste.fail(String(e)); });
""", true)


func _ensure_web_paste() -> void:
	if _paste_cb != null:
		return
	JavaScriptBridge.eval(_WEB_PASTE_JS, true)
	_paste_cb = JavaScriptBridge.create_callback(func(args: Array) -> void: paste_text(str(args[0]) if not args.is_empty() else ""))
	_paste_fail_cb = JavaScriptBridge.create_callback(func(_args: Array) -> void:
		_note("Press %s to paste." % ("Cmd+V" if OS.has_feature("web_macos") else "Ctrl+V")))
	var state: JavaScriptObject = JavaScriptBridge.get_interface("window").__shPaste
	state.cb = _paste_cb
	state.fail = _paste_fail_cb


func _arm_web_paste(on: bool) -> void:
	if on == _paste_armed or not OS.has_feature("web"):
		return
	_ensure_web_paste()
	_paste_armed = on
	JavaScriptBridge.eval("window.__shPaste.armed = %s;" % ("true" if on else "false"), true)


func _note(text: String) -> void:
	if is_instance_valid(_paste_note):
		_paste_note.text = text


# ---------------------------------------------------------------- connect

func _draw_connect(model: Dictionary) -> void:
	_content.add_child(Ui.dim_panel(0.62))
	_back_button("Back")
	_title("BATTLE", "Race up to three friends through the same song, at the same moment. Highest score wins.")
	_steps(270.0)
	var online: bool = bool(model.get("online", false))
	var lan: bool = bool(model.get("lan", false))
	var rows: Array = []
	if online:
		rows.append(["H", "Host a battle", "Friends join with your lobby code. Everyone signs in with WASD Engine.", "host"])
		rows.append(["J", "Join a battle", "Type the six-letter code the host shares.", "join"])
	if lan:
		# The installed game has both (2026-12-28): online on the left, the same network on the right.
		rows.append(["N" if online else "H", "Host on this network", "Friends on the same Wi-Fi join with your address.", "host_lan"])
		rows.append(["A" if online else "J", "Join by address", "Type the address on the host's screen.", "join_lan"])
	var card_w: float = 840.0 if rows.size() <= 2 else 720.0
	for i: int in rows.size():
		var top: float = 372.0 + (i % 2) * 118.0
		var left: float = -card_w * 0.5 if rows.size() <= 2 else (-card_w - 12.0 if i < 2 else 12.0)
		var card := Ui.card(false)
		Ui.anchor(card, 0.5, 0.0, 0.5, 0.0, left, top, left + card_w, top + 100)
		_clickable(card, str(rows[i][3]))
		_content.add_child(card)
		var key := Ui.heading(str(rows[i][0]), 46, Ui.ACCENT, HORIZONTAL_ALIGNMENT_CENTER)
		Ui.anchor(key, 0.0, 0.0, 0.0, 1.0, 10, 14, 90, -14, HORIZONTAL_ALIGNMENT_CENTER)
		card.add_child(key)
		var name := Ui.shrink_to_fit(Ui.label(str(rows[i][1]), 32, Ui.TEXT), card_w - 120.0)
		Ui.anchor(name, 0.0, 0.0, 1.0, 0.0, 100, 12, -20, 52)
		card.add_child(name)
		var note := Ui.shrink_to_fit(Ui.label(str(rows[i][2]), 21, Ui.MUTED), card_w - 120.0, 15)
		Ui.anchor(note, 0.0, 0.0, 1.0, 0.0, 100, 54, -20, 84)
		card.add_child(note)
	if rows.is_empty():
		_line("Battles need the browser version on WASD Engine, or a desktop build on the same network.", 300.0, 26, Ui.WARM)
	var input: String = str(model.get("input", ""))
	if not input.is_empty():
		_input = LineEdit.new()
		_input.placeholder_text = "LOBBY CODE" if input == "code" else "192.168.1.20"
		_input.max_length = 6 if input == "code" else 40
		_input.alignment = HORIZONTAL_ALIGNMENT_CENTER
		_input.add_theme_font_override("font", Ui.mono_font())
		_input.add_theme_font_size_override("font_size", 40)
		_input.add_theme_stylebox_override("normal", Ui.card_style(true))
		_input.add_theme_stylebox_override("focus", Ui.card_style(true))
		Ui.anchor(_input, 0.5, 0.0, 0.5, 0.0, -240, 614, 240, 680)
		_input.text_submitted.connect(func(text: String) -> void: acted.emit("submit", text))
		_input.gui_input.connect(func(e: InputEvent) -> void:
			if e is InputEventKey and e.pressed and (e as InputEventKey).physical_keycode == KEY_ESCAPE:
				get_viewport().set_input_as_handled()
				acted.emit("cancel_input", null)
			# The box's own paste would cut a pasted message at six characters ("JOIN M"): paste_text
			# finds the code in it. (In a browser the shortcut never gets here: _arm_web_paste.)
			elif e is InputEventKey and e.pressed and e.is_action("ui_paste"):
				get_viewport().set_input_as_handled()
				paste_text(DisplayServer.clipboard_get()))
		_content.add_child(_input)
		_input.grab_focus.call_deferred()
		_paste_button(Vector2(256, 622))
		var paste_keys: String = "CMD+V" if OS.has_feature("macos") or OS.has_feature("web_macos") else "CTRL+V"
		_line("ENTER to join        %s to paste" % paste_keys, 686.0, 22, Ui.MUTED)
		_paste_note = Ui.label("", 22, Ui.WARM, HORIZONTAL_ALIGNMENT_CENTER)
		Ui.anchor(_paste_note, 0.5, 0.0, 0.5, 0.0, 256, 676, 560, 704)
		_content.add_child(_paste_note)
	var message: String = str(model.get("message", ""))
	if not message.is_empty():
		_line(message, 728.0, 26, Ui.WARM)
	var library_note: String = str(model.get("library_note", ""))
	if not library_note.is_empty():
		_line(library_note, 780.0, 26, Ui.TEXT)
	var keys: String = "H  host        J  join        "
	if online and lan:
		keys = "H  host online        J  join online        N  host on this network        A  join by address        "
	_hint((keys if not rows.is_empty() else "") + "ESC  back")


# ---------------------------------------------------------------- lobby

func _draw_lobby(model: Dictionary) -> void:
	_content.add_child(Ui.dim_panel(0.74))
	# What leaving does, on the button (2026-12-08): the host's closes the lobby for everyone.
	_back_button("Close lobby" if bool(model.get("is_host", false)) else "Leave lobby", 300.0)
	var heading := Ui.heading("BATTLE LOBBY", 60, Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(heading, 0.0, 0.0, 1.0, 0.0, 0, 30, 0, 102, HORIZONTAL_ALIGNMENT_CENTER)
	_content.add_child(heading)
	var lan: bool = str(model.get("transport", "")) == "lan"
	var code_box := Ui.card(true)
	Ui.anchor(code_box, 0.5, 0.0, 0.5, 0.0, -300, 124, 300, 214)
	_code = str(model.get("code", ""))
	_copy_button(Vector2(318, 144))
	code_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_content.add_child(code_box)
	var code_caption := Ui.caption("ADDRESS" if lan else "LOBBY CODE", 20, Ui.MUTED, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(code_caption, 0.0, 0.0, 1.0, 0.0, 0, 4, 0, 30, HORIZONTAL_ALIGNMENT_CENTER)
	code_box.add_child(code_caption)
	var code := Ui.heading(str(model.get("code", "")), 46, Ui.ACCENT, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(code, 0.0, 0.0, 1.0, 1.0, 0, 26, 0, -6, HORIZONTAL_ALIGNMENT_CENTER)
	code_box.add_child(code)
	_line("Friends pick Battle, then %s." % ("Join by address and type this" if lan else "Join a battle and type this code"),
		220.0, 24, Ui.TEXT)
	# Four seats in a row: who's in, and the song each put in the draw.
	var slots: Array = model.get("slots", [])
	var seat_w: float = 330.0
	var gap: float = 22.0
	var left: float = -(SEATS * seat_w + (SEATS - 1) * gap) * 0.5
	for i: int in SEATS:
		var slot: Dictionary = slots[i] if i < slots.size() else {"empty": true}
		var x: float = left + i * (seat_w + gap)
		var empty: bool = bool(slot.get("empty", false))
		var seat := Ui.card(bool(slot.get("me", false)))
		Ui.anchor(seat, 0.5, 0.0, 0.5, 0.0, x, 270, x + seat_w, 470)
		seat.mouse_filter = Control.MOUSE_FILTER_IGNORE
		if empty:
			seat.modulate.a = 0.72
		_content.add_child(seat)
		var tag := Ui.caption("SEAT %d%s%s" % [i + 1, "  ·  HOST" if bool(slot.get("host", false)) else "",
			"  ·  YOU" if bool(slot.get("me", false)) else ""], 20, Ui.ACCENT if not empty else Ui.MUTED)
		Ui.shrink_to_fit(tag, seat_w - 40.0, 12)
		Ui.anchor(tag, 0.0, 0.0, 1.0, 0.0, 20, 10, -20, 38)
		seat.add_child(tag)
		var name := Ui.heading("open seat" if empty else str(slot.get("name", "")), 32, Ui.TEXT if not empty else Ui.MUTED)
		name.clip_text = true
		name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		Ui.anchor(name, 0.0, 0.0, 1.0, 0.0, 20, 40, -20, 84)
		seat.add_child(name)
		var pick_caption := Ui.shrink_to_fit(Ui.caption("" if empty else "SONG FOR THE DRAW", 19, Ui.MUTED), seat_w - 40.0, 12)
		Ui.anchor(pick_caption, 0.0, 0.0, 1.0, 0.0, 20, 96, -20, 122)
		seat.add_child(pick_caption)
		var suggestion: String = str(slot.get("suggestion", ""))
		var pick_text: String = "waiting for a driver" if empty else ("not picked yet" if suggestion.is_empty() else suggestion)
		var pick := Ui.label(pick_text, 24, Ui.WARM if not suggestion.is_empty() else Ui.MUTED)
		pick.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		pick.max_lines_visible = 2
		Ui.anchor(pick, 0.0, 0.0, 1.0, 0.0, 20, 122, -20, 192)
		seat.add_child(pick)
	# The level everyone plays: the host's choice.
	var is_host: bool = bool(model.get("is_host", false))
	_line("EVERYONE PLAYS", 488.0, 20, Ui.MUTED)
	# One size for all four names, the widest's (the region's face decides which), so NORMAL and
	# EXPERT do not come out smaller than EASY and HARD.
	var pill_size: int = 28
	for level: String in LEVELS:
		var probe := Ui.shrink_to_fit(Ui.heading(level.to_upper(), 28, Ui.TEXT), 116.0, 20)
		pill_size = mini(pill_size, probe.get_theme_font_size("font_size"))
		probe.free()
	for i: int in LEVELS.size():
		var level: String = LEVELS[i]
		var on: bool = level == str(model.get("difficulty", "normal"))
		var pill := Ui.card(on)
		# Left of centre, with Practice to their right (it was centred before Practice came, 2026-12-02).
		# Four since Expert came (2026-12-07): 136 wide, where three were 170.
		var px: float = -500.0 + i * 146.0
		Ui.anchor(pill, 0.5, 0.0, 0.5, 0.0, px, 520, px + 136, 574)
		if is_host:
			_clickable(pill, "difficulty", level)
		else:
			pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
			if not on:
				pill.modulate.a = 0.45
		_content.add_child(pill)
		var text := Ui.heading(level.to_upper(), pill_size, Ui.ACCENT if on else Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
		Ui.anchor(text, 0.0, 0.0, 1.0, 1.0, 0, 8, 0, -8, HORIZONTAL_ALIGNMENT_CENTER)
		text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER  # below 28 px it sat high in the pill
		pill.add_child(text)
	# Practice, as on the route: no one runs out of gas, at the speed it names. The host's P steps it.
	var practice: Dictionary = model.get("practice", {"on": false, "text": "off"})
	var practising: bool = bool(practice.get("on", false))
	var practice_pill := Ui.card(practising, Ui.WARM)
	Ui.anchor(practice_pill, 0.5, 0.0, 0.5, 0.0, 96, 520, 500, 574)
	if is_host:
		_clickable(practice_pill, "practice")
	else:
		practice_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_content.add_child(practice_pill)
	var practice_key := Ui.caption("P" if is_host else "", 22, Ui.ACCENT)
	practice_key.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(practice_key, 0.0, 0.0, 0.0, 1.0, 18, 0, 50, 0)
	practice_pill.add_child(practice_key)
	var practice_text := Ui.heading("PRACTICE  ·  %s" % str(practice.get("text", "off")).to_upper(), 26,
		Ui.WARM if practising else Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.shrink_to_fit(practice_text, 340.0, 16)
	Ui.anchor(practice_text, 0.0, 0.0, 1.0, 1.0, 40, 8, -20, -8, HORIZONTAL_ALIGNMENT_CENTER)
	practice_pill.add_child(practice_text)
	var buttons: Array = [["S", "Change your song" if bool(model.get("picked", false)) else "Pick your song", "suggest"]]
	var sing_offered: bool = bool(model.get("sing_offered", true))
	if sing_offered:
		buttons.append(["V", "Singing: ON" if bool(model.get("sing", false)) else "Singing: off", "sing"])
	if is_host:
		# While it can't draw it says what it is waiting for, so the next step is on the button itself.
		buttons.append(["ENTER", str(model.get("draw_text", "Draw a song and race")), "draw"])
	var button_w: float = 420.0 if buttons.size() < 3 else 380.0
	var total: float = buttons.size() * button_w + (buttons.size() - 1) * 24.0
	for i: int in buttons.size():
		var bx: float = -total * 0.5 + i * (button_w + 24.0)
		var ready: bool = str(buttons[i][2]) != "draw" or bool(model.get("can_draw", false))
		var button := Ui.card((str(buttons[i][2]) == "draw" and ready) or (str(buttons[i][2]) == "sing" and bool(model.get("sing", false))))
		Ui.anchor(button, 0.5, 0.0, 0.5, 0.0, bx, 604, bx + button_w, 670)
		_clickable(button, str(buttons[i][2]))
		if not ready:
			button.modulate.a = 0.5
		_content.add_child(button)
		var key := Ui.caption(str(buttons[i][0]), 22, Ui.ACCENT)
		key.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		Ui.anchor(key, 0.0, 0.0, 0.0, 1.0, 18, 0, 110, 0)
		button.add_child(key)
		var label := Ui.shrink_to_fit(Ui.label(str(buttons[i][1]), 28, Ui.TEXT), button_w - 120.0, 18)
		Ui.anchor(label, 0.0, 0.0, 1.0, 1.0, 104, 12, -16, -12)
		button.add_child(label)
	var note: String = str(model.get("draw_note", ""))
	if is_host and not note.is_empty():
		_line(note, 680.0, 24, Ui.TEXT)
	elif not is_host:
		_line("The host draws one of the picked songs. Everyone races it at the same moment.", 680.0, 24, Ui.TEXT)
	var message: String = str(model.get("message", ""))
	if not message.is_empty():
		_line(message, 716.0, 24, Ui.WARM)
	var ping: int = int(model.get("ping", 0))
	if not is_host and ping >= 0:
		var ping_label := Ui.caption("ping %d ms" % ping, 20, Ui.MUTED, HORIZONTAL_ALIGNMENT_RIGHT)
		Ui.anchor(ping_label, 1.0, 0.0, 1.0, 0.0, -260, 24, -30, 48, HORIZONTAL_ALIGNMENT_RIGHT)
		_content.add_child(ping_label)
	var sing_hint: String = "V  singing        " if sing_offered else ""
	_hint(("S  pick your song        %sTAB  difficulty        P  practice        ENTER  draw        C  copy code        ESC  close lobby" if is_host
		else "S  pick your song        %sC  copy code        ESC  leave lobby") % sing_hint)


# ---------------------------------------------------------------- standings

func _draw_standings(model: Dictionary) -> void:
	_content.add_child(Ui.dim_panel(0.7))
	_back_button("Close lobby" if bool(model.get("is_host", false)) else "Leave lobby", 300.0)
	var final: bool = bool(model.get("final", false))
	# A long winner's name ("EVANGELINE ROBERTSON WINS") steps down to stay clear of the Leave button.
	var heading := Ui.shrink_to_fit(Ui.heading(str(model.get("headline", "")), 76, Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER),
		Ui.DESIGN_WIDTH - 2.0 * 360.0, 40)
	Ui.anchor(heading, 0.0, 0.0, 1.0, 0.0, 0, 60, 0, 150, HORIZONTAL_ALIGNMENT_CENTER)
	_content.add_child(heading)
	_line("FINAL STANDINGS" if final else "STILL DRIVING: THE ORDER SO FAR", 154.0, 24, Ui.MUTED)
	var rows: Array = model.get("rows", [])
	for i: int in rows.size():
		var row: Dictionary = rows[i]
		var top: float = 210.0 + i * 112.0
		var card := Ui.card(bool(row.get("me", false)), Ui.WARM if i == 0 and final else Color(0, 0, 0, 0))
		Ui.anchor(card, 0.5, 0.0, 0.5, 0.0, -560, top, 560, top + 96)
		card.mouse_filter = Control.MOUSE_FILTER_IGNORE
		if bool(row.get("dim", false)):
			card.modulate.a = 0.6
		_content.add_child(card)
		var place := Ui.heading(str(row.get("place", "")), 52, Ui.WARM if i == 0 else Ui.ACCENT, HORIZONTAL_ALIGNMENT_CENTER)
		Ui.anchor(place, 0.0, 0.0, 0.0, 1.0, 10, 12, 150, -10, HORIZONTAL_ALIGNMENT_CENTER)
		card.add_child(place)
		var name := Ui.heading(str(row.get("name", "")), 36, Ui.TEXT)
		name.clip_text = true
		name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		Ui.anchor(name, 0.0, 0.0, 0.0, 0.0, 160, 10, 640, 56)
		card.add_child(name)
		var detail := Ui.shrink_to_fit(Ui.label(str(row.get("detail", "")), 24, Ui.MUTED), 580.0, 16)
		Ui.anchor(detail, 0.0, 0.0, 0.0, 0.0, 160, 56, 760, 86)
		card.add_child(detail)
		var score := Ui.heading(RivalBar._num(int(row.get("score", 0))), 50, Ui.TEXT, HORIZONTAL_ALIGNMENT_RIGHT)
		Ui.anchor(score, 1.0, 0.0, 1.0, 1.0, -380, 12, -30, -12, HORIZONTAL_ALIGNMENT_RIGHT)
		card.add_child(score)
	if final:
		_hint("ENTER  next race        ESC  close the lobby" if bool(model.get("is_host", false))
			else "The host starts the next race        ESC  leave the lobby")
	elif bool(model.get("can_end", false)):
		_end_song_button()
		_hint("X  end the song for everyone        ESC  close the lobby")
	else:
		_hint("ESC  close the lobby" if bool(model.get("is_host", false)) else "ESC  leave the lobby")


# ---------------------------------------------------------------- the draw

## The suggestions spin past and slow onto `chosen`, then the drawn song's title and level hold
## until the run starts. `seconds` is how long it all has.
func play_reveal(titles: Array, chosen: int, title: String, subtitle: String, seconds: float) -> void:
	if _reveal:
		_reveal.queue_free()
	_reveal = Control.new()
	_reveal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_reveal.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_reveal)
	_reveal.add_child(Ui.dim_panel(0.92))
	var caption := Ui.caption("THE DRAW", 24, Ui.MUTED, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(caption, 0.0, 0.5, 1.0, 0.5, 0, -170, 0, -136, HORIZONTAL_ALIGNMENT_CENTER)
	_reveal.add_child(caption)
	var window := Ui.card(true)
	Ui.anchor(window, 0.5, 0.5, 0.5, 0.5, -520, -110, 520, 10)
	window.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_reveal.add_child(window)
	var spin := Ui.heading("", 64, Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	spin.clip_text = true
	spin.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	Ui.anchor(spin, 0.0, 0.0, 1.0, 1.0, 20, 12, -20, -12, HORIZONTAL_ALIGNMENT_CENTER)
	window.add_child(spin)
	var level := Ui.heading("", 34, Ui.ACCENT, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(level, 0.0, 0.5, 1.0, 0.5, 0, 30, 0, 80, HORIZONTAL_ALIGNMENT_CENTER)
	_reveal.add_child(level)
	var ready := Ui.label("Hands on the home row. Get ready to race.", 30, Ui.WARM, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.shrink_to_fit(ready, Ui.DESIGN_WIDTH - 80.0)
	ready.text = ""
	Ui.anchor(ready, 0.0, 0.5, 1.0, 0.5, 0, 96, 0, 140, HORIZONTAL_ALIGNMENT_CENTER)
	_reveal.add_child(ready)
	# One title per tick, the ticks stretching out, so the spin lands on the drawn song when its
	# time is up. With one suggestion there is nothing to spin: it shows at once.
	var spin_time: float = minf(seconds * 0.6, 2.2) if titles.size() > 1 else 0.0
	var ticks: int = 14 if titles.size() > 1 else 0
	var start: int = wrapi(chosen - ticks, 0, titles.size())
	var elapsed: float = 0.0
	for i: int in ticks + 1:
		var shown: String = str(titles[wrapi(start + i, 0, titles.size())]).to_upper()
		get_tree().create_timer(elapsed).timeout.connect(func() -> void:
			if is_instance_valid(spin):
				spin.text = shown)
		# The gaps grow so the spin settles: ease-out over the ticks.
		var t0: float = float(i) / maxf(ticks, 1)
		var t1: float = float(i + 1) / maxf(ticks, 1)
		elapsed += spin_time * ((1.0 - pow(1.0 - t1, 2.4)) - (1.0 - pow(1.0 - t0, 2.4))) if ticks > 0 else 0.0
	get_tree().create_timer(spin_time + 0.05).timeout.connect(func() -> void:
		if not is_instance_valid(spin):
			return
		spin.text = title.to_upper()
		spin.add_theme_color_override("font_color", Ui.WARM)
		level.text = subtitle
		ready.text = "Hands on the home row. Get ready to race.")


# ---------------------------------------------------------------- pieces

func _title(text: String, sub: String) -> void:
	var heading := Ui.heading(text, 110, Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	Ui.anchor(heading, 0.0, 0.0, 1.0, 0.0, 0, 58, 0, 188, HORIZONTAL_ALIGNMENT_CENTER)
	_content.add_child(heading)
	_line(sub, 194.0, 28, Ui.TEXT)


## How a battle goes, in three steps across the screen under the title.
func _steps(top: float) -> void:
	var steps: Array[String] = ["Host, or join a friend", "Everyone picks a song", "One is drawn: race it together"]
	var step_w: float = 340.0
	var gap: float = 40.0
	var left: float = -(steps.size() * step_w + (steps.size() - 1) * gap) * 0.5
	# One band behind all three, so the steps read as a set and not as more lines of text.
	var band := Ui.card(false)
	Ui.anchor(band, 0.5, 0.0, 0.5, 0.0, left - 26, top - 8, -left + 26, top + 62)
	band.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_content.add_child(band)
	# One size for all three, the size the longest fits at, so the band reads evenly.
	var step_size: int = 24
	for step: String in steps:
		step_size = mini(step_size, Ui.shrink_to_fit(Ui.label(step, 24, Ui.TEXT), step_w - 56.0, 15).get_theme_font_size("font_size"))
	for i: int in steps.size():
		var x: float = left + i * (step_w + gap)
		var number := Ui.heading(str(i + 1), 40, Ui.ACCENT, HORIZONTAL_ALIGNMENT_CENTER)
		Ui.anchor(number, 0.5, 0.0, 0.5, 0.0, x, top, x + 44, top + 54, HORIZONTAL_ALIGNMENT_CENTER)
		_content.add_child(number)
		var text := Ui.label(steps[i], step_size, Ui.TEXT)
		text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		Ui.anchor(text, 0.5, 0.0, 0.5, 0.0, x + 52, top + 6, x + step_w, top + 50)
		_content.add_child(text)
		if i < steps.size() - 1:
			var arrow := Ui.caption("›", 34, Ui.MUTED, HORIZONTAL_ALIGNMENT_CENTER)
			Ui.anchor(arrow, 0.5, 0.0, 0.5, 0.0, x + step_w, top + 4, x + step_w + gap, top + 50, HORIZONTAL_ALIGNMENT_CENTER)
			_content.add_child(arrow)


## Copies the lobby's code (or the host's address) to the clipboard, for pasting into a message to
## friends: the Copy button beside it, or C (main.gd). The button reads "Copied" for a moment.
func copy_code() -> void:
	if _code.is_empty():
		return
	DisplayServer.clipboard_set(_code)
	_copied_until = Time.get_ticks_msec() + 1600
	if is_instance_valid(_copy_label):
		_copy_label.text = "Copied"
	get_tree().create_timer(1.65).timeout.connect(func() -> void:
		if is_instance_valid(_copy_label) and Time.get_ticks_msec() >= _copied_until:
			_copy_label.text = "Copy")


## The Copy button right of the code card, its top-left at `at` from the screen's top centre.
func _copy_button(at: Vector2) -> void:
	var button := Ui.card(false)
	Ui.anchor(button, 0.5, 0.0, 0.5, 0.0, at.x, at.y, at.x + 150, at.y + 50)
	button.mouse_filter = Control.MOUSE_FILTER_STOP
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and e.pressed and (e as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			copy_code()
			acted.emit("copied", null))
	_content.add_child(button)
	var key := Ui.caption("C", 20, Ui.MUTED)
	key.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(key, 0.0, 0.0, 0.0, 1.0, 16, 0, 40, 0)
	button.add_child(key)
	# Sized for "Copied", the longer of its two words, so it doesn't jump when it changes.
	_copy_label = Ui.label("Copied", 24, Ui.TEXT, HORIZONTAL_ALIGNMENT_RIGHT)
	Ui.shrink_to_fit(_copy_label, 92.0, 16)
	_copy_label.text = "Copied" if Time.get_ticks_msec() < _copied_until else "Copy"
	_copy_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(_copy_label, 0.0, 0.0, 1.0, 1.0, 40, 0, -18, 0, HORIZONTAL_ALIGNMENT_RIGHT)
	button.add_child(_copy_label)


## The Paste button right of the code box, its top-left at `at` from the screen's top centre.
func _paste_button(at: Vector2) -> void:
	var button := Ui.card(false)
	Ui.anchor(button, 0.5, 0.0, 0.5, 0.0, at.x, at.y, at.x + 150, at.y + 50)
	button.mouse_filter = Control.MOUSE_FILTER_STOP
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and e.pressed and (e as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			paste_from_clipboard())
	_content.add_child(button)
	var label := Ui.label("Paste", 24, Ui.TEXT, HORIZONTAL_ALIGNMENT_CENTER)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(label, 0.0, 0.0, 1.0, 1.0, 0, 0, 0, 0, HORIZONTAL_ALIGNMENT_CENTER)
	button.add_child(label)


## The host's End the song, under the standings while others still drive (X does the same).
func _end_song_button() -> void:
	var button := Ui.card(false)
	Ui.anchor(button, 0.5, 1.0, 0.5, 1.0, -170, -136, 170, -80)
	_clickable(button, "end_song")
	_content.add_child(button)
	var key := Ui.caption("X", 22, Ui.ACCENT)
	key.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(key, 0.0, 0.0, 0.0, 1.0, 20, 0, 60, 0)
	button.add_child(key)
	var label := Ui.label("End the song", 26, Ui.TEXT, HORIZONTAL_ALIGNMENT_RIGHT)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(label, 0.0, 0.0, 1.0, 1.0, 60, 0, -22, 0, HORIZONTAL_ALIGNMENT_RIGHT)
	button.add_child(label)


## Back (or Leave) in the top-left corner, for the mouse: it does what Escape does. `width` grows it for
## a longer word ("Close lobby").
func _back_button(text: String, width: float = 220.0) -> void:
	var button := Ui.card(false)
	Ui.anchor(button, 0.0, 0.0, 0.0, 0.0, 32, 28, 32 + width, 82)
	_clickable(button, "back")
	_content.add_child(button)
	var key := Ui.caption(Ui.back_key(), 18, Ui.MUTED)
	key.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	Ui.anchor(key, 0.0, 0.0, 1.0, 1.0, 16, 0, -10, 0)
	button.add_child(key)
	var label := Ui.label(text, 26, Ui.TEXT, HORIZONTAL_ALIGNMENT_RIGHT)
	Ui.anchor(label, 0.0, 0.0, 1.0, 1.0, 0, 8, -20, -8, HORIZONTAL_ALIGNMENT_RIGHT)
	button.add_child(label)


func _line(text: String, top: float, size: int, color: Color) -> void:
	var label := Ui.shrink_to_fit(Ui.label(text, size, color, HORIZONTAL_ALIGNMENT_CENTER), Ui.DESIGN_WIDTH - 80.0, 16)
	Ui.anchor(label, 0.0, 0.0, 1.0, 0.0, 40, top, -40, top + size + 14, HORIZONTAL_ALIGNMENT_CENTER)
	_content.add_child(label)


func _hint(text: String) -> void:
	var hint := Ui.shrink_to_fit(Ui.caption(text.replace("ESC  ", Ui.back_key() + "  "), 24, Ui.ACCENT,
		HORIZONTAL_ALIGNMENT_CENTER), Ui.DESIGN_WIDTH - 80.0, 16)
	Ui.anchor(hint, 0.0, 1.0, 1.0, 1.0, 0, -60, 0, -26, HORIZONTAL_ALIGNMENT_CENTER)
	_content.add_child(hint)


func _clickable(control: Control, action: String, arg: Variant = null) -> void:
	control.mouse_filter = Control.MOUSE_FILTER_STOP
	control.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	control.gui_input.connect(func(e: InputEvent) -> void:
		if e is InputEventMouseButton and e.pressed and (e as InputEventMouseButton).button_index == MOUSE_BUTTON_LEFT:
			acted.emit(action, arg))
