extends Node
## Free Mode's title entry, selection access and campaign isolation, with no player-save I/O.
## Run as a scene so project autoloads (including Battle) are available to main.gd.
##   tools/godot.sh --headless res://tests/test_free_mode.tscn

class TrackingSave:
	extends SaveData
	var recorded: int = 0
	var written: int = 0
	func record(_result: Dictionary) -> bool:
		recorded += 1
		return true
	func write() -> void:
		written += 1

class FlowHarness:
	extends "res://scripts/main.gd"
	var shown: String = ""
	var driven: Dictionary = {}
	func _click() -> void:
		pass
	func _show_world(_theme: String) -> void:
		pass
	func _play_ambience(_theme: String) -> void:
		pass
	func _clear_ui() -> void:
		for child in _ui.get_children():
			child.free()
		_title = null
	func _show_route(_message: String = "") -> void:
		shown = "route"
		_screen = Screen.ROUTE
		_songs = SongLibrary.in_region(_regions[_region_index]["id"])
	func _show_how_to_play() -> void:
		shown = "how"
	func _show_map(_back: Callable, _focus: int = -1) -> void:
		shown = "map"
	func _start_run(song: Dictionary, _battle: Dictionary = {}) -> void:
		driven = song

var _checks: int = 0
var _failures: int = 0

func _ready() -> void:
	var game := FlowHarness.new()
	var save := TrackingSave.new()
	save.settings["unlock_all"] = false
	game._save = save
	game._load_regions()
	game._ui = CanvasLayer.new()
	game.add_child(game._ui)
	game._ambient = AudioStreamPlayer.new()
	game.add_child(game._ambient)
	var settings_before := save.settings.duplicate(true)
	_check(game._regions.size() == 5, "all five regions are loaded")
	_check(not game._unlock_all(), "ordinary mode starts with locks")
	game._show_title()
	var menu := game._title
	menu.handle_key(KEY_DOWN)
	_check(menu.selected() == "free", "Down from Drive selects Free Mode")
	menu.handle_key(KEY_ENTER)
	_check(game._free_mode and game.shown == "route", "Enter on Free Mode skips first-drive setup")
	_check(save.route_start.is_empty(), "entering Free Mode does not pick a campaign start")
	for index in game._regions.size():
		_check(game._region_unlocked(index), "Free Mode opens region %d" % index)
	_check(not game._can_pick_start(), "Free Mode map cannot change campaign start")
	var map := game._map_model()
	_check(map.get("free_mode", false), "map identifies Free Mode")
	_check((map["regions"] as Array).all(func(stop: Dictionary) -> bool: return stop["open"]), "map draws every free road open")
	game._map_pick(4)
	_check(game._region_index == 4 and game.shown == "route", "map enters the selected free road")
	_check(save.route_start.is_empty() and save.written == 0, "free map writes no progress")
	var song := SongLibrary.find("ascension_of_light")
	game._difficulty = "expert"
	_check(game._level_for(song) == "expert", "Expert is selectable without campaign clears")
	game._drive_selected()
	_check(not game.driven.is_empty(), "Drive accepts a song from the last region")
	game._current_song = SongLibrary.in_region("aurora").back()
	game.driven = {}
	game._drive_next()
	_check(game._free_mode and game.driven.get("theme", "") == "backroads", "next song crosses the region boundary in Free Mode")
	_check(not game._record_solo_result({"practice": false}), "free scores do not record campaign clears")
	_check(save.recorded == 0, "free completion never calls the save recorder")
	var model := game._route_model("")
	_check(str(model["message"]).contains("FREE MODE"), "song selection identifies Free Mode")
	game._show_title()
	_check(not game._free_mode and game._region_index == 0, "title exit restores the previous region and ordinary mode")
	_check(not game._unlock_all() and not game._region_unlocked(4), "title exit restores campaign locks")
	game._drive_from_title(true)
	_check(game.shown == "how", "ordinary Drive still teaches a fresh player")
	game._screen = game.Screen.TITLE
	var key := InputEventKey.new()
	key.physical_keycode = KEY_F
	key.pressed = true
	game._unhandled_input(key)
	_check(game._free_mode and game.shown == "route", "F shortcut enters Free Mode")
	game._leave_free_mode()
	save.route_start = "coast"
	game._region_index = 2
	game._free_from_title()
	game._map_pick(4)
	game._show_title()
	_check(game._region_index == 2 and save.route_start == "coast", "existing campaign returns to its prior region")
	game._drive_from_title(true)
	_check(game.shown == "route" and not game._region_unlocked(4), "ordinary Drive keeps existing campaign locks")
	_check(game._record_solo_result({"practice": false}), "ordinary scored runs still record")
	_check(save.recorded == 1, "ordinary result reaches the save recorder once")
	_check(not game._record_solo_result({"practice": true}), "practice remains unsaved")
	_check(save.settings == settings_before and save.written == 0, "mode entry and exit never rewrite settings or progress")
	game.free()
	print("Free Mode: %d checks, %d failures" % [_checks, _failures])
	get_tree().quit(1 if _failures else 0)

func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		print("FAIL: ", what)
