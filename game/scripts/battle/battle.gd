extends Node
## Battle (autoload): head-to-head score races for up to four players (Evan, 2026-11-23: "a
## multiplayer function so people can battle each other"; he chose a pure score race, player-hosted,
## up to four, songs by vote).
##
## Everyone plays the same song at the same moment and the highest score wins. A battle goes:
##   1. LOBBY: one player hosts, the others join with the lobby code (online) or the host's address
##      (LAN). The host picks the difficulty everyone plays.
##   2. The vote: each player suggests a song from the regions they have open, built-in songs only (a
##      player's own imported songs are on nobody else's computer). The host starts the draw and one
##      suggestion is drawn at random, the same on every screen.
##   3. RACING: the host names a moment on its own clock (`race.zero`, song time 0); each player's
##      song starts then on theirs, through the clock offset measured by pings (_offset_usec). Each
##      player judges their own run and sends SEND_HZ times a second what the others show (score,
##      combo, gas, the keys they hit: rival_bar.gd). Running out of gas freezes your score.
##   4. RESULTS: the standings, once every racer has finished, run out of gas, or left. Every peer
##      gets every finish and sorts the same standings itself. The host can end the song early for
##      everyone (end_race; 2026-12-08, Evan: "needs an exit song for host"): each run stops where it
##      is and the standings come up, and the lobby stays open for the next race. The host leaving
##      closes the lobby for everyone; anyone else leaving only takes them out of it.
## Battle runs never touch the save (no bests, no clears), like practice runs.
## Practice battles (Evan, 2026-12-02: "you cant pick practice mode so you cant just play without someone
## dying. should have parity with main mode"): the host sets practice_speed in the lobby, as P sets it on
## the route (off, 100%, 85%, 70%). It goes with the race to everyone: nobody can run out of gas, and
## everyone's song plays at that speed, so the shared start moment still lines every racer up.
##
## Transports, as in No Refunds' net.gd:
##   "wasd": a WASD Engine player-hosted lobby (WebRTC): the Web build, a WASD test run, and since
##           2026-12-28 the installed game when WASD Engine's game library started it (online_available).
##   "lan":  ENet between desktop builds on one network, started any way at all.
## The host is peer 1 and decides the roster, the suggestions it accepts, the draw and the start.
## Nothing here is cheat-proof: each player scores their own run (a casual race among friends).

signal changed
## The draw is in: `zero_usec` is song time 0 on this computer's Time.get_ticks_usec() clock.
signal race_starting(song_id: String, level: String, suggestions: Array, zero_usec: int)
signal standings_changed
signal closed(reason: String)
## The host ended the song early (end_race): this player's run stops where it is (main.gd).
signal race_cut

enum Phase { NONE, LOBBY, RACING, RESULTS }

const PORT := 24690
const MAX_PLAYERS := 4
const SEND_HZ := 10.0
## The draw's reveal plays this long before the run starts; then the run's lead-in runs to song time 0.
const REVEAL_SECONDS := 3.4
const LEAD_SECONDS := 4.0
const PING_EVERY := 1.0
## The offset comes from the fastest of the latest pings: a slow reply's half-RTT guess is the worst.
const PING_KEEP := 10
const STATE_DRIVING := 0
const STATE_OUT := 1
const STATE_DONE := 2
const STATE_LEFT := 3
## After the host ends the song, a racer whose numbers haven't come in by then is filed by the host from
## its last live ones and sent to everyone (_file_cut), so the standings always arrive, the same on
## every screen. A racer's own numbers still win if they come in later.
const CUT_GRACE := 4.0

var phase: Phase = Phase.NONE
## "", "wasd" or "lan" (see the top).
var transport: String = ""
## The WASD lobby code, or on LAN the host's address for friends to type.
var lobby_code: String = ""
var difficulty: String = "normal"
## 0 for a scored race; else a practice race at this speed (1.0, 0.85, 0.7): the host's choice.
var practice_speed: float = 0.0
## peer id -> {"name", "suggestion"}: the host's, copied to every peer.
var roster: Dictionary = {}
## The race on: {"song", "level", "suggestions", "zero" (host usec), "racers" (peer ids)}.
var race: Dictionary = {}
## peer id -> {"name", "score", "combo", "fuel", "hits", "misses", "progress", "hit_lanes",
## "miss_lanes", "state", "at" (local usec of the update)}: every racer's latest, this player's too.
var live: Dictionary = {}
## peer id -> the finished run's numbers (see finish()).
var results: Dictionary = {}
## The name LAN players go by (WASD players use their WASD name).
var my_name: String = "Driver"
## A WASD test run, or main.gd's --battle-auto: suggest and draw without anyone pressing keys.
var auto: bool = false

var _offset_usec: int = 0
var _pings: Array = []
var _ping_left: float = 0.0
var _send_left: float = 0.0
var _hit_mask: int = 0
var _miss_mask: int = 0
var _leaving: bool = false


func _ready() -> void:
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected_to_host)
	multiplayer.connection_failed.connect(func() -> void: _close("Couldn't reach the host."))
	multiplayer.server_disconnected.connect(func() -> void: _close("The host closed the battle."))
	# WasdMultiplayer is the autoload before this one, so it is already in the tree. Hook it now: a
	# WASD test run opens its lobby from a call deferred in the add-on's _ready, which runs before
	# anything this script defers (the first test run's host never heard of its own lobby).
	_hook_wasd()
	auto = OS.get_environment("WASD_MULTIPLAYER_TEST") != ""
	_adopt_page_origin.call_deferred()
	if not OS.has_feature("web") and not OS.has_feature("editor"):
		# For a player's log: which battles this installed copy has.
		print("Battle: online %s" % ("on, signed in by WASD Engine" if online_available() else
			("off, not started from WASD Engine's library" if online_needs_library() else "off, no WebRTC in this build")))


func _process(delta: float) -> void:
	if phase == Phase.NONE or not _online():
		return
	if not is_host():
		_ping_left -= delta
		if _ping_left <= 0.0:
			_ping_left = PING_EVERY
			_ping.rpc_id(1, Time.get_ticks_usec())


# ---------------------------------------------------------------- connecting

## True when this copy can battle online with a code. In a browser WASD's game page signs the player in.
## An installed copy (2026-12-28; until v24 it had only the LAN battles) needs two things: WASD's WebRTC
## extension, which its desktop builds carry (addons/wasd_native), and a sign-in, which only WASD Engine's
## game library gives it: Play there starts the game with the player's token, which the add-on reads as it
## loads and renews for a week. Opening the game's file yourself signs nobody in (online_needs_library).
func online_available() -> bool:
	if _wasd() == null:
		return false
	if OS.has_feature("web") or OS.get_environment("WASD_MULTIPLAYER_TEST") != "":
		return true
	return _native_webrtc() and bool(_wasd().is_signed_in())


## An installed copy that could battle online but has no sign-in: its file was opened directly, or its
## week-long sign-in ended. The battle screen says to start it from WASD Engine.
func online_needs_library() -> bool:
	return _wasd() != null and not online_available() and _native_webrtc()


## Native builds have WebRTC only through an extension, which registers a subclass (the add-on's own test).
func _native_webrtc() -> bool:
	return not OS.has_feature("web") and not ClassDB.get_inheriters_from_class("WebRTCPeerConnectionExtension").is_empty()


## Browsers can't open UDP sockets; the Web build still has the ENet class, it just can't work.
func lan_available() -> bool:
	return ClassDB.class_exists("ENetMultiplayerPeer") and not OS.has_feature("web")


func is_host() -> bool:
	return multiplayer.is_server()


func me() -> int:
	return multiplayer.get_unique_id()


## Hosts a WASD lobby. Call from a key press or click: a browser opens WASD's sign-in only after one.
## What each of the add-on's failures means for a player, by its error code. Its own messages are
## written for the game's developer ("Sign in first: call sign_in() from a button press", shown raw
## to a player in v6's lobby; playtest 2026-11-23). %s is the key that tries again.
const PLAYER_MESSAGES := {
	"signed_out": "Sign in to WASD Engine to battle online: use Sign in on this page, then press %s again.",
	"sign_in_expired": "Your WASD sign-in ran out. Sign in again on this page, then press %s again.",
	"timeout": "The connection didn't open in time. A strict network or firewall may be blocking it. Press %s to try again.",
	"invalid_token": "WASD sign-in didn't work for this game. Reload the page, then press %s again.",
	"sign_in_unavailable": "Online battles are in the browser version on WASD Engine.",
	"no_game_id": "Online battles are in the browser version on WASD Engine.",
	"webrtc_unavailable": "Online battles are in the browser version on WASD Engine.",
	"busy": "Still connecting: give it a moment.",
	"signal_failed": "Can't reach WASD's lobby service right now. Press %s to try again in a moment.",
	"connection_failed": "Couldn't connect. A strict network or firewall may be blocking it. Press %s to try again.",
}
## The same failures in an installed copy, which has no page to sign in on or reload: WASD Engine's game
## library is what signs it in.
const _FROM_LIBRARY := "To battle online, start Synth Highway from your library in the WASD Engine app."
const INSTALLED_MESSAGES := {
	"signed_out": _FROM_LIBRARY,
	"sign_in_unavailable": _FROM_LIBRARY,
	"no_game_id": _FROM_LIBRARY,
	"sign_in_expired": "Your WASD sign-in ran out. Close the game and start it from WASD Engine again.",
	"invalid_token": "WASD sign-in didn't work. Close the game and start it from WASD Engine again.",
	"webrtc_unavailable": "Online battles don't work in this copy. Play them in the browser version on WASD Engine.",
}


## Signs the player in to WASD before an online battle, through the WASD game page that frames the
## game: the page hands over the sign-in of whoever is signed in there, and for a player who isn't,
## shows its own Sign in prompt over the game. This never opens anything (as No Refunds never does).
##
## Why not just WasdMultiplayer.sign_in(): when it doesn't find the WASD page it opens a WASD sign-in
## window, and WASD's site answers that window with "Online play outside this game's page isn't
## available on this site yet" (playtest of v7, 2026-11-23), and v7 itself opened the page's sign-in
## link in a new tab. And not host_lobby alone (v6): that signs in only once the page has answered
## the add-on, and otherwise fails with "Sign in first: call sign_in() from a button press".
## `again` is the key the failure message says to press.
func sign_in_online(again: String) -> Dictionary:
	if _wasd() == null:
		return {"ok": false, "message": "Online battles aren't set up in this build."}
	if OS.has_feature("web") and not await _on_wasd_page():
		return {"ok": false, "message": "Online battles run on Synth Highway's page on WASD Engine. Play it there to host or join."}
	var result: Dictionary = await _wasd().sign_in()
	if result.get("ok", false):
		return result
	# The add-on's "timeout" also means a connection that didn't open; here it is the sign-in's.
	return {"ok": false, "message": "WASD sign-in didn't answer. Press %s to try again." % again
		if str(result.get("error", "")) == "timeout" else player_message(result, again)}


## True when the game runs inside its WASD Engine game page. The page answers the add-on's hello at
## startup ("wasd:play:context", which sets the add-on's _parent_wasd); if that hasn't arrived yet,
## this says hello again and waits up to 1.5 s for the answer, as the add-on itself does.
func _on_wasd_page() -> bool:
	if not bool(JavaScriptBridge.eval("window.parent !== window", true)):
		return false
	_adopt_page_origin()
	if bool(_wasd().get("_parent_wasd")):
		return true
	var app_origin: String = str((_wasd().get("config") as Object).get("app_origin")) if _wasd().get("config") else ""
	if app_origin.is_empty():
		return false
	JavaScriptBridge.eval("try { window.parent.postMessage({type: 'wasd:play:hello', v: 1}, %s); } catch (e) {}"
		% JSON.stringify(app_origin), true)
	var deadline: int = Time.get_ticks_msec() + 1500
	while not bool(_wasd().get("_parent_wasd")) and Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.1, true, false, true).timeout
	return bool(_wasd().get("_parent_wasd"))


## The page that frames the game, as an origin ("https://wasdengine.com"), or "" when it can't be told:
## location.ancestorOrigins where the browser has it (Chrome, Safari), else the referrer's origin
## (Firefox; WASD's page sets no referrer policy, so the game's referrer is the page's origin).
const _PAGE_ORIGIN_JS := """(function () {
	try { var a = location.ancestorOrigins; if (a && a.length) { return a[0]; } } catch (e) {}
	try { return document.referrer ? new URL(document.referrer).origin : ''; } catch (e) { return ''; }
})()"""


## WASD serves its game pages on more than one hostname (wasdengine.com and app.wasdengine.com, the
## same site and sign-in API), and the multiplayer add-on talks only to the one in
## wasd_multiplayer.cfg, app.wasdengine.com. On a page at wasdengine.com the browser drops the
## add-on's hello (posted for app.wasdengine.com only), the page never answers, and every online
## Host or Join failed, signed in or not (No Refunds too; playtest of v8, 2026-11-23). So the game
## points the add-on at the page it is actually on, when that page is a WASD one, and says hello
## again. Only https wasdengine.com hostnames are trusted, as the add-on trusts only WASD's site; it
## still checks every message's origin, which the browser sets and no page can fake.
func _adopt_page_origin() -> void:
	if not OS.has_feature("web") or _wasd() == null or _wasd().get("config") == null:
		return
	var origin: String = str(JavaScriptBridge.eval(_PAGE_ORIGIN_JS, true)).strip_edges().to_lower()
	var config: Object = _wasd().get("config")
	if not is_wasd_site(origin) or origin == str(config.get("app_origin")).to_lower():
		return
	print("Battle: this WASD page is %s; signing in through it rather than %s" % [origin, config.get("app_origin")])
	config.set("app_origin", origin)
	JavaScriptBridge.eval("try { window.parent.postMessage({type: 'wasd:play:hello', v: 1}, %s); } catch (e) {}"
		% JSON.stringify(origin), true)


## True for an https origin on wasdengine.com or one of its subdomains.
static func is_wasd_site(origin: String) -> bool:
	return RegEx.create_from_string("^https://([a-z0-9-]+\\.)*wasdengine\\.com$").search(origin.to_lower()) != null


## A failure from the add-on as a sentence for a player (PLAYER_MESSAGES); a failure it doesn't know
## keeps the add-on's own text unless that text is talking to a developer.
static func player_message(result: Dictionary, again: String) -> String:
	var code: String = str(result.get("error", ""))
	if not OS.has_feature("web") and INSTALLED_MESSAGES.has(code):
		return INSTALLED_MESSAGES[code]
	if PLAYER_MESSAGES.has(code):
		var text: String = PLAYER_MESSAGES[code]
		return text % again if text.contains("%s") else text
	var raw: String = str(result.get("message", ""))
	if raw.is_empty() or raw.contains("()") or raw.contains("call "):
		return "Couldn't start the online battle (%s). Press %s to try again." % [code if not code.is_empty() else "error", again]
	return raw


func host_online() -> Dictionary:
	var signed: Dictionary = await sign_in_online("H")
	if not signed.get("ok", false):
		return signed
	var name: String = str(_wasd().player().get("name", "Driver"))
	var result: Dictionary = await _wasd().host_lobby({"max_players": MAX_PLAYERS, "public": false, "name": "%s's battle" % name})
	if not result.get("ok", false):
		result["message"] = player_message(result, "H")
	return result


func join_online(code: String) -> Dictionary:
	var signed: Dictionary = await sign_in_online("ENTER")
	if not signed.get("ok", false):
		return signed
	var result: Dictionary = await _wasd().join_lobby(code.strip_edges().to_upper())
	if not result.get("ok", false):
		result["message"] = player_message(result, "ENTER")
	return result


## LAN host (desktop). ENet is made by name: naming the class would stop this script loading on the web.
func host_lan(port: int = PORT) -> Error:
	if not lan_available():
		return ERR_UNAVAILABLE
	var peer: MultiplayerPeer = ClassDB.instantiate("ENetMultiplayerPeer")
	var err: Error = peer.call("create_server", port, MAX_PLAYERS - 1)
	if err != OK:
		return err
	_scene().server_relay = true
	multiplayer.multiplayer_peer = peer
	transport = "lan"
	var addresses: PackedStringArray = lan_addresses()
	lobby_code = addresses[0] if not addresses.is_empty() else "127.0.0.1"
	_open_lobby({1: {"name": my_name, "suggestion": ""}})
	return OK


func join_lan(address: String, port: int = PORT) -> Error:
	if not lan_available():
		return ERR_UNAVAILABLE
	var peer: MultiplayerPeer = ClassDB.instantiate("ENetMultiplayerPeer")
	var err: Error = peer.call("create_client", address.strip_edges(), port)
	if err != OK:
		return err
	_scene().server_relay = true
	multiplayer.multiplayer_peer = peer
	transport = "lan"
	lobby_code = address.strip_edges()
	return OK


## Leaves the battle; a host's leaving closes it for everyone.
func leave() -> void:
	_leaving = true
	if transport == "wasd" and _wasd():
		_wasd().leave()
	elif _online():
		multiplayer.multiplayer_peer.close()
	_leaving = false
	_reset()


## This machine's addresses a friend on the same network can join, Wi-Fi and Ethernet first
## (No Refunds' net.gd: virtual adapters and loopback can't be reached from another machine).
func lan_addresses() -> PackedStringArray:
	return rank_addresses(IP.get_local_interfaces())


## The adapter's "friendly" name is the one to go by: on Windows "name" is a GUID, so until 2026-12-28 no
## virtual adapter was ever skipped there, and a PC with WSL or Hyper-V told friends to join at its virtual
## switch's 172.x address, which no other machine can reach. (Elsewhere the two names are the same.)
static func rank_addresses(interfaces: Array) -> PackedStringArray:
	var ranked: Array = []
	for iface: Dictionary in interfaces:
		var n: String = str(iface.get("friendly", "")).to_lower()
		if n.is_empty():
			n = str(iface["name"]).to_lower()
		var skip: bool = false
		for start: String in ["lo", "bridge", "utun", "docker", "veth", "vmnet", "vbox", "virbr", "vmware", "virtualbox"]:
			skip = skip or n.begins_with(start)
		if skip:
			continue
		var rank: int = 0 if (n.begins_with("en") or n.begins_with("wl") or n.begins_with("eth") or n.begins_with("wi-fi")) else 1
		for a: String in iface["addresses"]:
			var p: PackedStringArray = a.split(".")
			if p.size() == 4 and a.is_valid_ip_address() and (int(p[0]) == 10 or (int(p[0]) == 192 and int(p[1]) == 168) \
					or (int(p[0]) == 172 and int(p[1]) >= 16 and int(p[1]) <= 31)):
				ranked.append([rank, a])
	ranked.sort_custom(func(x: Array, y: Array) -> bool: return int(x[0]) < int(y[0]))
	var out := PackedStringArray()
	for r: Array in ranked:
		if not out.has(str(r[1])):
			out.append(str(r[1]))
	return out


func _wasd() -> Node:
	return get_node_or_null("/root/WasdMultiplayer")


func _online() -> bool:
	return multiplayer.has_multiplayer_peer() and not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer)


func _scene() -> SceneMultiplayer:
	return multiplayer as SceneMultiplayer


## In a WASD lobby a joiner's messages reach the host only: the add-on turns Godot's relay between peers off
## (its _install_peer), which this game's any_peer RPCs counted on. So with three or four in a battle the
## joiners saw each other stand still at 0, items between them never landed, and their final standings
## never came (found 2026-12-28, in the browser too; with two players there is no other joiner). The host
## passes on what it has checked: `method` is an authority RPC whose first argument is the peer it came from.
func _pass_on(method: StringName, from: int, args: Array) -> void:
	if from == 1 or not is_host() or not _online() or _scene().server_relay:
		return
	for id: int in multiplayer.get_peers():
		if id != from:
			callv(&"rpc_id", [id, method, from] + args)


func _hook_wasd() -> void:
	var wm: Node = _wasd()
	if wm == null:
		return
	wm.lobby_joined.connect(_on_wasd_lobby)
	wm.lobby_closed.connect(func(reason: String) -> void:
		if _leaving or transport != "wasd":
			return
		var why := {"host_left": "The host closed the battle.", "kicked": "The host removed you from the battle.",
			"dropped": "Couldn't connect to the host in time. Try joining again.",
			"signal_lost": "Lost the connection to WASD Engine."}
		_close(str(why.get(reason, "The battle closed."))))
	# Already in a lobby (hosted or joined before this hooked in): take it up as if it had just opened.
	if not (wm.lobby() as Dictionary).is_empty():
		_on_wasd_lobby.call_deferred(wm.lobby())


## The add-on is in a lobby: hosted here, joined, or opened by a WASD test run on its own. The host
## starts the roster; a joiner introduces itself once Godot says it's connected (_on_connected_to_host).
func _on_wasd_lobby(lobby: Dictionary) -> void:
	transport = "wasd"
	lobby_code = str(lobby.get("code", ""))
	my_name = str(_wasd().player().get("name", my_name)).substr(0, 20)
	if is_host():
		_open_lobby({1: {"name": my_name, "suggestion": ""}})
	elif _online() and multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED:
		_register.rpc_id(1, my_name)


func _on_connected_to_host() -> void:
	phase = Phase.LOBBY
	_register.rpc_id(1, my_name)
	_ping_left = 0.0


func _open_lobby(first: Dictionary) -> void:
	roster = first
	phase = Phase.LOBBY
	changed.emit()


func _close(reason: String) -> void:
	if phase == Phase.NONE and transport.is_empty():
		return
	if _online():
		multiplayer.multiplayer_peer.close()
	_reset()
	closed.emit(reason)


func _reset() -> void:
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	phase = Phase.NONE
	transport = ""
	lobby_code = ""
	practice_speed = 0.0
	roster.clear()
	race.clear()
	live.clear()
	results.clear()
	_pings.clear()
	_offset_usec = 0


func _on_peer_disconnected(id: int) -> void:
	_pass_on(&"_left_from", id, [])
	_peer_left(id)


@rpc("authority", "call_remote", "reliable")
func _left_from(id: int) -> void:
	_peer_left(id)


func _peer_left(id: int) -> void:
	if is_host() and roster.has(id):
		roster.erase(id)
		_push_lobby()
	# A racer who leaves mid-race is out where they stood; every peer marks it for itself.
	if live.has(id):
		live[id]["state"] = STATE_LEFT
	if phase == Phase.RACING and (race.get("racers", []) as Array).has(id) and not results.has(id):
		results[id] = {"name": _name_of(id), "score": int(live.get(id, {}).get("score", 0)), "left": true}
		standings_changed.emit()
	changed.emit()


@rpc("any_peer", "call_remote", "reliable")
func _register(name: String) -> void:
	if not is_host():
		return
	var id: int = multiplayer.get_remote_sender_id()
	# A WASD joiner registers twice, once on connecting and again under its WASD name: keep its pick.
	var pick: String = str((roster.get(id, {}) as Dictionary).get("suggestion", ""))
	roster[id] = {"name": _unique_name(name, id), "suggestion": pick}
	_push_lobby()


## Two players called the same thing get told apart on every screen.
func _unique_name(name: String, id: int) -> String:
	var base: String = name.strip_edges().substr(0, 20)
	if base.is_empty():
		base = "Driver"
	var taken: Array = []
	for other: int in roster:
		if other != id:
			taken.append(str(roster[other]["name"]))
	var out: String = base
	var n: int = 2
	while taken.has(out):
		out = "%s %d" % [base, n]
		n += 1
	return out


func _push_lobby() -> void:
	_set_lobby.rpc(roster, difficulty, int(phase), practice_speed)


@rpc("authority", "call_local", "reliable")
func _set_lobby(new_roster: Dictionary, level: String, host_phase: int, speed: float = 0.0) -> void:
	roster = new_roster
	difficulty = level
	practice_speed = speed
	# A player who joins mid-race waits in the lobby for the next one.
	if not is_host() and host_phase == Phase.LOBBY and phase != Phase.RACING:
		phase = Phase.LOBBY
	changed.emit()


# ---------------------------------------------------------------- clock offset

@rpc("any_peer", "call_remote", "unreliable")
func _ping(sent_usec: int) -> void:
	if is_host():
		_pong.rpc_id(multiplayer.get_remote_sender_id(), sent_usec, Time.get_ticks_usec())


@rpc("authority", "call_remote", "unreliable")
func _pong(sent_usec: int, host_usec: int) -> void:
	var now: int = Time.get_ticks_usec()
	var rtt: int = now - sent_usec
	# The host read its clock about half a round trip before this arrived.
	_pings.append([rtt, host_usec + rtt / 2 - now])
	if _pings.size() > PING_KEEP:
		_pings.pop_front()
	var best: Array = _pings[0]
	for sample: Array in _pings:
		if int(sample[0]) < int(best[0]):
			best = sample
	_offset_usec = int(best[1])


## The host's clock reading now, on this computer.
func host_usec() -> int:
	return Time.get_ticks_usec() + (0 if is_host() else _offset_usec)


## The fastest recent round trip to the host in ms, or -1 before the first reply.
func ping_ms() -> int:
	if is_host() or _pings.is_empty():
		return 0 if is_host() else -1
	var best: int = int(_pings[0][0])
	for sample: Array in _pings:
		best = mini(best, int(sample[0]))
	return best / 1000


# ---------------------------------------------------------------- the vote

## Host: the level everyone plays (a song with no chart for it plays Normal, on every computer).
func set_difficulty(level: String) -> void:
	if is_host() and phase == Phase.LOBBY:
		difficulty = level
		_push_lobby()


## Host: a practice race at `speed` (0 turns practice off), for everyone.
func set_practice(speed: float) -> void:
	if is_host() and phase == Phase.LOBBY:
		practice_speed = speed
		_push_lobby()


func suggest(song_id: String) -> void:
	if phase != Phase.LOBBY:
		return
	if is_host():
		_take_suggestion(1, song_id)
	else:
		_suggest.rpc_id(1, song_id)


@rpc("any_peer", "call_remote", "reliable")
func _suggest(song_id: String) -> void:
	if is_host():
		_take_suggestion(multiplayer.get_remote_sender_id(), song_id)


func _take_suggestion(id: int, song_id: String) -> void:
	var song: Dictionary = SongLibrary.find(song_id)
	if not roster.has(id) or song.is_empty() or str(song.get("source", "")) == "imported":
		return
	roster[id]["suggestion"] = song_id
	_push_lobby()


func suggestions() -> Array:
	var out: Array = []
	for id: int in roster:
		var s: String = str(roster[id].get("suggestion", ""))
		if not s.is_empty():
			out.append(s)
	return out


func can_draw() -> bool:
	return is_host() and phase == Phase.LOBBY and roster.size() >= 2 and not suggestions().is_empty()


## Host: draws one of the suggestions and starts the race REVEAL_SECONDS + LEAD_SECONDS from now.
func draw() -> void:
	if not can_draw():
		return
	var pool: Array = suggestions()
	var song_id: String = str(pool[randi() % pool.size()])
	var song: Dictionary = SongLibrary.find(song_id)
	var level: String = SongLibrary.playing_level(song, difficulty)
	var zero: int = Time.get_ticks_usec() + int((REVEAL_SECONDS + LEAD_SECONDS) * 1000000.0)
	if transport == "wasd" and _wasd():
		_wasd().set_lobby({"locked": true})
	_begin.rpc(song_id, level, pool, zero, roster.keys(), practice_speed)


## `speed`: the race's practice speed, 0 for a scored race (practice_speed when it was drawn).
@rpc("authority", "call_local", "reliable")
func _begin(song_id: String, level: String, pool: Array, zero_host: int, racers: Array, speed: float = 0.0) -> void:
	if not racers.has(me()):
		return  # joined after the draw: the next race
	race = {"song": song_id, "level": level, "suggestions": pool, "zero": zero_host, "racers": racers, "speed": speed}
	live.clear()
	results.clear()
	for id: int in racers:
		live[id] = {"name": _name_of(id), "score": 0, "combo": 0, "fuel": 1.0, "hits": 0, "misses": 0, "progress": 0.0,
			"hit_lanes": 0, "miss_lanes": 0, "state": STATE_DRIVING, "at": Time.get_ticks_usec()}
	_hit_mask = 0
	_miss_mask = 0
	_send_left = 0.0
	phase = Phase.RACING
	changed.emit()
	race_starting.emit(song_id, level, pool, zero_host - (0 if is_host() else _offset_usec))


# ---------------------------------------------------------------- the race

## Every frame of this player's run: the numbers, and which lanes were hit or missed since the last call.
func report(score: int, combo: int, fuel: float, hits: int, misses: int, progress: float, hit_lanes: int,
		miss_lanes: int, out: bool, delta: float) -> void:
	if phase != Phase.RACING or not live.has(me()):
		return
	var mine: Dictionary = live[me()]
	mine.merge({"score": score, "combo": combo, "fuel": fuel, "hits": hits, "misses": misses, "progress": progress,
		"hit_lanes": hit_lanes, "miss_lanes": miss_lanes, "at": Time.get_ticks_usec()}, true)
	if out and int(mine["state"]) == STATE_DRIVING:
		mine["state"] = STATE_OUT
	_hit_mask |= hit_lanes
	_miss_mask |= miss_lanes
	_send_left -= delta
	if _send_left > 0.0 or not _online():
		return
	_send_left = 1.0 / SEND_HZ
	_state.rpc(PackedInt32Array([score, combo, int(fuel * 1000.0), hits, misses, int(progress * 1000.0), _hit_mask,
		_miss_mask, int(mine["state"])]))
	_hit_mask = 0
	_miss_mask = 0


@rpc("any_peer", "call_remote", "unreliable_ordered")
func _state(packed: PackedInt32Array) -> void:
	var id: int = multiplayer.get_remote_sender_id()
	_pass_on(&"_state_from", id, [packed])
	_take_state(id, packed)


@rpc("authority", "call_remote", "unreliable_ordered")
func _state_from(id: int, packed: PackedInt32Array) -> void:
	_take_state(id, packed)


func _take_state(id: int, packed: PackedInt32Array) -> void:
	if phase != Phase.RACING or not live.has(id) or packed.size() < 9:
		return
	var entry: Dictionary = live[id]
	if int(entry["state"]) == STATE_DONE or int(entry["state"]) == STATE_LEFT:
		return
	entry.merge({"score": packed[0], "combo": packed[1], "fuel": packed[2] / 1000.0, "hits": packed[3],
		"misses": packed[4], "progress": packed[5] / 1000.0, "hit_lanes": packed[6], "miss_lanes": packed[7],
		"state": packed[8], "at": Time.get_ticks_usec()}, true)


# ---------------------------------------------------------------- items

## Somebody used an item (BattleItems): an attack from `from` at `to`, or a boost on themself
## (to == from). Everyone hears it: the target applies it, the others show it in their feed.
signal item_sent(from: int, to: int, item: String)
## The target's Shield took an attack.
signal item_blocked(from: int, to: int, item: String)


## Sends an item from this player: an attack to the racer `to`, or a boost on yourself (to == me()).
func send_item(to: int, item: String) -> void:
	if phase != Phase.RACING or not BattleItems.ITEMS.has(item):
		return
	if _online():
		_item.rpc(me(), to, item)
	else:
		item_sent.emit(me(), to, item)


@rpc("any_peer", "call_local", "reliable")
func _item(from: int, to: int, item: String) -> void:
	var sender: int = multiplayer.get_remote_sender_id()
	if sender == 0:
		sender = me()
	# Only a racer's own game sends its items, at racers in this race.
	if sender != from or phase != Phase.RACING or not live.has(from) or not live.has(to) or not BattleItems.ITEMS.has(item):
		return
	_pass_on(&"_item_from", from, [to, item])
	item_sent.emit(from, to, item)


@rpc("authority", "call_remote", "reliable")
func _item_from(from: int, to: int, item: String) -> void:
	if phase == Phase.RACING and live.has(from) and live.has(to) and BattleItems.ITEMS.has(item):
		item_sent.emit(from, to, item)


## This player's Shield took `from`'s attack: everyone hears it was blocked.
func block_item(from: int, item: String) -> void:
	if _online():
		_blocked.rpc(from, me(), item)
	else:
		item_blocked.emit(from, me(), item)


@rpc("any_peer", "call_local", "reliable")
func _blocked(from: int, to: int, item: String) -> void:
	var sender: int = multiplayer.get_remote_sender_id()
	if sender == 0:
		sender = me()
	if sender != to or phase != Phase.RACING:
		return
	_pass_on(&"_blocked_from", to, [from, item])
	item_blocked.emit(from, to, item)


@rpc("authority", "call_remote", "reliable")
func _blocked_from(to: int, from: int, item: String) -> void:
	if phase == Phase.RACING:
		item_blocked.emit(from, to, item)


## Host: end the song for everyone now. Each racer's game stops its run and files its numbers as usual.
func end_race() -> void:
	if not is_host() or phase != Phase.RACING or bool(race.get("cut", false)):
		return
	if _online():
		_end_race.rpc()
	else:
		_end_race()


@rpc("authority", "call_local", "reliable")
func _end_race() -> void:
	if phase != Phase.RACING or bool(race.get("cut", false)):
		return
	race["cut"] = true
	race_cut.emit()
	if not is_host():
		return
	var zero: int = int(race.get("zero", 0))
	get_tree().create_timer(CUT_GRACE).timeout.connect(func() -> void:
		if phase != Phase.RACING or int(race.get("zero", -1)) != zero:
			return
		for id: int in race.get("racers", []):
			if not results.has(id):
				var entry: Dictionary = live.get(id, {})
				var numbers := {"name": _name_of(id), "score": int(entry.get("score", 0)), "accuracy": 0.0,
					"grade": "", "failed": false, "ended": true, "max_combo": int(entry.get("combo", 0)),
					"perfects": 0, "goods": 0, "misses": int(entry.get("misses", 0)),
					"progress": float(entry.get("progress", 0.0))}
				if _online():
					_file_cut.rpc(id, numbers)
				else:
					_file_result(id, numbers))


## The host's stand-in numbers for a racer who never sent theirs after the song was ended. Never over a
## racer's own: if theirs got here first, they stand (and theirs coming later replace these).
@rpc("authority", "call_local", "reliable")
func _file_cut(id: int, numbers: Dictionary) -> void:
	if results.has(id):
		return
	_file_result(id, numbers)


## This player's run ended (finished, out of gas, or the host ended the song): every peer files the numbers.
func finish(result: Dictionary) -> void:
	if phase != Phase.RACING:
		return
	var numbers := {"name": my_name if not roster.has(me()) else str(roster[me()]["name"]),
		"score": int(result.get("score", 0)), "accuracy": float(result.get("accuracy", 0.0)),
		"grade": str(result.get("grade", "")), "failed": bool(result.get("failed", false)),
		"max_combo": int(result.get("max_combo", 0)), "perfects": int(result.get("perfects", 0)),
		"goods": int(result.get("goods", 0)), "misses": int(result.get("misses", 0)),
		"progress": float(result.get("progress", 1.0)), "ended": bool(result.get("ended", false))}
	if _online():
		_finished.rpc(numbers)
	else:
		_file_result(me(), numbers)


@rpc("any_peer", "call_local", "reliable")
func _finished(numbers: Dictionary) -> void:
	var id: int = multiplayer.get_remote_sender_id()
	if id == 0:
		id = me()
	_pass_on(&"_finished_from", id, [numbers])
	_file_result(id, numbers)


@rpc("authority", "call_remote", "reliable")
func _finished_from(id: int, numbers: Dictionary) -> void:
	_file_result(id, numbers)


func _file_result(id: int, numbers: Dictionary) -> void:
	if phase != Phase.RACING and phase != Phase.RESULTS:
		return
	results[id] = numbers
	if live.has(id):
		live[id]["score"] = int(numbers["score"])
		live[id]["state"] = STATE_OUT if bool(numbers["failed"]) else STATE_DONE
	if race_over():
		phase = Phase.RESULTS
	standings_changed.emit()


## Every racer has a result (finished, out of gas, or left).
func race_over() -> bool:
	for id: int in race.get("racers", []):
		if not results.has(id):
			return false
	return not race.is_empty()


## Racers by score, best first: [{"peer", "name", "score", "state", "result"}]. During the race the
## live numbers, then each result as it comes in.
func standings() -> Array:
	var rows: Array = []
	for id: int in live:
		var entry: Dictionary = live[id]
		rows.append({"peer": id, "name": _name_of(id), "score": int(results.get(id, entry).get("score", 0)),
			"state": int(entry["state"]), "result": results.get(id, {}), "me": id == me()})
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		# Someone who left goes last; otherwise the higher score, and on a tie the lower peer id.
		var a_left: bool = int(a["state"]) == STATE_LEFT
		var b_left: bool = int(b["state"]) == STATE_LEFT
		if a_left != b_left:
			return b_left
		if int(a["score"]) != int(b["score"]):
			return int(a["score"]) > int(b["score"])
		return int(a["peer"]) < int(b["peer"]))
	return rows


## Host: everyone back to the lobby, suggestions cleared, for the next race.
func back_to_lobby() -> void:
	if not is_host():
		return
	for id: int in roster:
		roster[id]["suggestion"] = ""
	if transport == "wasd" and _wasd():
		_wasd().set_lobby({"locked": false})
	_to_lobby.rpc()


@rpc("authority", "call_local", "reliable")
func _to_lobby() -> void:
	race.clear()
	live.clear()
	results.clear()
	phase = Phase.LOBBY
	if is_host():
		_push_lobby()
	changed.emit()


## A racer's name, as the battle shows it.
func name_of(id: int) -> String:
	return _name_of(id)


func _name_of(id: int) -> String:
	if roster.has(id):
		return str(roster[id]["name"])
	if live.has(id):
		return str(live[id].get("name", "Driver"))
	return "Driver"
