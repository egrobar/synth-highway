extends SceneTree
## Which address a same-network battle tells friends to join at, and what an online failure says in an
## installed copy. Run: godot --headless --path game -s res://tests/test_battle_net.gd

var _checks: int = 0
var _failures: int = 0


func _check(name: String, got: Variant, want: Variant) -> void:
	_checks += 1
	if got != want:
		_failures += 1
		print("  FAIL ", name, ": got ", got, ", want ", want)


func _init() -> void:
	var battle: GDScript = load("res://scripts/battle/battle.gd")
	# Windows, as Godot lists it: "name" is a GUID. The WSL switch came first and was the address shown.
	var windows: Array = [
		{"name": "{3A2F082E}", "friendly": "vEthernet (WSL (Hyper-V firewall))", "addresses": ["fe80:0:0:0:1:2:3:4", "172.20.0.1"]},
		{"name": "{F7F06DF5}", "friendly": "Loopback Pseudo-Interface 1", "addresses": ["127.0.0.1"]},
		{"name": "{17B67F53}", "friendly": "Wi-Fi 5", "addresses": ["169.254.191.105"]},
		{"name": "{9999AAAA}", "friendly": "VMware Network Adapter VMnet8", "addresses": ["192.168.80.1"]},
		{"name": "{4AC4C798}", "friendly": "Ethernet", "addresses": ["10.0.0.201"]}]
	_check("windows with WSL", battle.rank_addresses(windows), PackedStringArray(["10.0.0.201"]))
	_check("windows on Wi-Fi", battle.rank_addresses([
		{"name": "{1}", "friendly": "Some VPN", "addresses": ["10.8.0.2"]},
		{"name": "{2}", "friendly": "Wi-Fi", "addresses": ["192.168.1.20"]}]), PackedStringArray(["192.168.1.20", "10.8.0.2"]))
	_check("mac", battle.rank_addresses([
		{"name": "lo0", "friendly": "lo0", "addresses": ["127.0.0.1"]},
		{"name": "bridge100", "friendly": "bridge100", "addresses": ["192.168.64.1"]},
		{"name": "en0", "friendly": "en0", "addresses": ["192.168.1.7"]}]), PackedStringArray(["192.168.1.7"]))
	_check("no network", battle.rank_addresses([]), PackedStringArray())
	# An installed copy has no page to sign in on: its failures send the player to WASD Engine's app.
	for code: String in ["signed_out", "sign_in_unavailable", "sign_in_expired", "invalid_token", "no_game_id"]:
		var text: String = battle.player_message({"ok": false, "error": code, "message": "x"}, "H")
		_check(code + " names WASD Engine", text.contains("WASD Engine"), true)
		_check(code + " names no page", text.to_lower().contains("page"), false)
	_check("the service's own words", battle.player_message({"ok": false, "error": "lobby_not_found",
		"message": "No lobby has that code."}, "ENTER"), "No lobby has that code.")
	print("Battle network: %d checks, %d failures" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
