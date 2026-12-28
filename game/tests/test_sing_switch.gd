extends Node
## The singing switch (V): it ticks and is kept where there can be a microphone; on a web page that keeps
## the microphone from the game (MicInput.blocked) it does nothing and no screen shows it.
##   tools/godot.sh --headless res://tests/test_sing_switch.tscn

class TrackingSave:
	extends SaveData
	var written: int = 0
	func write() -> void:
		written += 1

class FlowHarness:
	extends "res://scripts/main.gd"
	var said: String = ""
	var battle_drawn: int = 0
	func _click() -> void:
		pass
	func _show_route(message: String = "") -> void:
		said = message
		_screen = Screen.ROUTE
	func _present_battle() -> void:
		battle_drawn += 1

var _checks: int = 0
var _failures: int = 0


func _ready() -> void:
	_check(not MicInput.blocked(), "a desktop game is never blocked")
	var game := FlowHarness.new()
	var save := TrackingSave.new()
	save.settings["sing"] = false
	game._save = save
	game._screen = FlowHarness.Screen.ROUTE
	game._mic_blocked = false
	game._toggle_sing()
	_check(game._sing_on() and save.written == 1, "V turns singing on and saves it")
	game._mic_blocked = true
	_check(not game._sing_on(), "a save with singing on doesn't sing on a blocked page")
	game._toggle_sing()
	_check(game.said.is_empty(), "V on a blocked page says nothing")
	_check(save.written == 1 and save.settings["sing"], "and leaves the player's choice alone")
	game._screen = FlowHarness.Screen.BATTLE
	game._toggle_sing()
	_check(game._battle_message.is_empty() and game.battle_drawn == 0, "nor in the battle lobby")
	for offered: bool in [true, false]:
		var hints: Array = RouteSkin.hint_items({"sing": {"on": false, "offered": offered}})
		_check(hints.any(func(item: Array) -> bool: return item[0] == "V") == offered,
			"the route %s the V hint" % ("shows" if offered else "leaves out"))
	for host: bool in [true, false]:
		for offered: bool in [true, false]:
			_check(_lobby_mentions_singing(host, offered) == offered, "the lobby (%s) %s singing"
				% ["host" if host else "guest", "shows" if offered else "leaves out"])
	game._mic_blocked = false
	game._toggle_sing()
	_check(not game._sing_on() and save.written == 2, "V turns singing off again")
	_check(not VocalChart.available("no_such_song"), "a song with no vocal chart isn't singable")
	var found: PackedStringArray = DirAccess.get_files_at(VocalChart.DIR)
	for file: String in found:
		var id: String = file.get_basename()
		var chart: VocalChart = VocalChart.load_file(VocalChart.path_for(id))
		_check(VocalChart.available(id) and chart != null and not chart.notes.is_empty()
			and not SongLibrary.find(id).is_empty(), "%s: a vocal chart that loads, for a song in the game" % id)
	print("Singing switch: %d checks, %d failures (%d vocal charts here)" % [_checks, _failures, found.size()])
	game.free()
	get_tree().quit(1 if _failures else 0)


func _lobby_mentions_singing(host: bool, offered: bool) -> bool:
	var screen := BattleScreen.new()
	add_child(screen)
	screen.present({"kind": "lobby", "code": "TEST", "transport": "lan", "slots": [], "difficulty": "normal",
		"is_host": host, "sing": false, "sing_offered": offered, "ping": 0, "message": ""})
	var found: bool = false
	for label: Node in screen.find_children("*", "Label", true, false):
		found = found or (label as Label).text.to_lower().contains("singing")
	screen.free()
	return found


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL ", what)
