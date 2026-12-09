class_name BattleItems
extends RefCounted
## The battle's items (Evan, 2026-11-24: "if you hit big streak or hard note combo you get spinning
## block above like a mario kart item ... press 1 2 or 3 to send to respective opponent").
##
## A racer earns an item box every COMBO_STEP in a streak (50, 100, 150...) and for each power chord
## struck whole (Hard). One item is held at a time: the box spins for ROLL_SECONDS (ItemSlot) and lands
## on one of ITEMS. Space sends it (2026-12-08, Evan: "make items just go on space. and random target";
## 1, 2 and 3 used to pick the rival) to a rival still driving, picked at random (RivalBar.random_target).
## Effects play on the receiving racer's own road (ItemEffects).
##
## Every item is an attack since 2026-12-09 (Evan: "shield is lame and id remove it. i think buffs just
## arent that fun"): Shield and Nitro are gone. That playtest also brought the second wave: Rollercoaster,
## Pinball, Yo-Yo, Hailstorm and Mines, and more of the purely visual kind ("more visual stuff like disco
## is good route"): Laser Show, Fireworks and Confetti.
##
## Catch-up (Evan's choice): the further behind you are, the stronger the box. Items come in three
## tiers, mild to strong; the leader mostly rolls mild ones, last place mostly strong ones (roll()).
## On top of that each item carries an estimated difficulty, 1 (only a show) to 5 (hard to play through),
## and harder ones turn up a little less often (DIFFICULTY_WEIGHT; Evan, 2026-12-09: "score each on
## estimated difficulty and give slight weighting"; Yo-Yo "rough but yes. make it rarer").
## Icons: res://assets/textures/items/<id>.png (tools/items/slice_icons.gd, from Nano Banana sheets).

const COMBO_STEP := 50
const ROLL_SECONDS := 1.6

## id -> name (as shown), kind (all "attack" now), seconds it lasts (0: at once), tier (0 mild,
## 1 middling, 2 strong), difficulty (1-5, see DIFFICULTY_WEIGHT) and what it does, in a line.
## Made stronger on 2026-12-02 (Evan: "items can be more impactful generally"): every timed item lasts
## longer, the shakes, sways, fog and blackout are heavier (ItemEffects, Stage), a Gas Leak takes a third,
## and a hit announces itself across the middle of the screen (ItemEffects.announce).
## Playtest 2026-12-09: wobble and earthquake fun, paint "annoying but in a good way", turbo "hard and
## fun", disco "fun but low impact", fog and blackout "annoying in a less good way" (difficulty 4, so
## rarer).
const ITEMS := {
	"paint": {"name": "PAINT BOMB", "kind": "attack", "seconds": 11.0, "tier": 0, "difficulty": 3, "line": "Their notes take random colours"},
	"quake": {"name": "EARTHQUAKE", "kind": "attack", "seconds": 8.0, "tier": 1, "difficulty": 3, "line": "Their road shakes and bumps"},
	"disco": {"name": "DISCO BALL", "kind": "attack", "seconds": 11.0, "tier": 0, "difficulty": 1, "line": "A disco ball lights up their road"},
	"fog": {"name": "FOG BANK", "kind": "attack", "seconds": 10.0, "tier": 1, "difficulty": 4, "line": "Their notes come out of the fog late"},
	"turbo": {"name": "TURBO", "kind": "attack", "seconds": 10.0, "tier": 2, "difficulty": 4, "line": "Their notes come twice as fast"},
	"blackout": {"name": "BLACKOUT", "kind": "attack", "seconds": 8.0, "tier": 2, "difficulty": 4, "line": "Their lights go out"},
	"wobble": {"name": "WOBBLE", "kind": "attack", "seconds": 11.0, "tier": 0, "difficulty": 3, "line": "Their road sways like a ship"},
	"leak": {"name": "GAS LEAK", "kind": "attack", "seconds": 0.0, "tier": 2, "difficulty": 2, "line": "Drains a third of their gas"},
	"coaster": {"name": "ROLLERCOASTER", "kind": "attack", "seconds": 11.0, "tier": 1, "difficulty": 3, "line": "Their track rises into hills"},
	"pinball": {"name": "PINBALL", "kind": "attack", "seconds": 10.0, "tier": 1, "difficulty": 3, "line": "Their notes bounce off the walls"},
	"yoyo": {"name": "YO-YO", "kind": "attack", "seconds": 10.0, "tier": 2, "difficulty": 5, "line": "Their notes surge and stall"},
	"hail": {"name": "HAILSTORM", "kind": "attack", "seconds": 10.0, "tier": 2, "difficulty": 4, "line": "Extra notes rain on their road"},
	"mines": {"name": "MINEFIELD", "kind": "attack", "seconds": 10.0, "tier": 1, "difficulty": 3, "line": "Mines roll down their lanes"},
	"lasers": {"name": "LASER SHOW", "kind": "attack", "seconds": 11.0, "tier": 0, "difficulty": 1, "line": "Lasers sweep across their road"},
	"fireworks": {"name": "FIREWORKS", "kind": "attack", "seconds": 11.0, "tier": 0, "difficulty": 1, "line": "Fireworks burst over their road"},
	"confetti": {"name": "CONFETTI", "kind": "attack", "seconds": 10.0, "tier": 0, "difficulty": 2, "line": "Confetti rains over their road"},
}

## How often an item turns up for its difficulty, times its tier's weight: slight on purpose, so a hard
## item is rarer but never a rarity (Yo-Yo, the only 5, comes about 60% as often as a 1).
const DIFFICULTY_WEIGHT := {1: 1.2, 2: 1.1, 3: 1.0, 4: 0.85, 5: 0.7}

static var _icons: Dictionary = {}


static func is_attack(id: String) -> bool:
	return str((ITEMS.get(id, {}) as Dictionary).get("kind", "")) == "attack"


static func item_name(id: String) -> String:
	return str((ITEMS.get(id, {}) as Dictionary).get("name", id.to_upper()))


static func seconds(id: String) -> float:
	return float((ITEMS.get(id, {}) as Dictionary).get("seconds", 0.0))


## The item's icon, or the mystery "?" or the empty slot ("mystery", "empty").
static func icon(id: String) -> Texture2D:
	if not _icons.has(id):
		var path: String = "res://assets/textures/items/%s.png" % id
		_icons[id] = load(path) if ResourceLoader.exists(path) else null
	return _icons[id]


## The item a box lands on for a racer in `place` (0 = leading) of `racers`: mild items weigh most
## for the leader, strong ones for last place, middling ones the same for all; each weighed again by
## its difficulty (DIFFICULTY_WEIGHT).
static func roll(place: int, racers: int, rng: RandomNumberGenerator) -> String:
	var total: float = 0.0
	for id: String in ITEMS:
		total += weight(id, place, racers)
	var pick: float = rng.randf() * total
	for id: String in ITEMS:
		pick -= weight(id, place, racers)
		if pick <= 0.0:
			return id
	return ITEMS.keys()[0]


## How likely `id` is for a racer in `place` of `racers`, relative to the others (roll()).
static func weight(id: String, place: int, racers: int) -> float:
	var behind: float = clampf(float(place) / maxf(float(racers - 1), 1.0), 0.0, 1.0)
	var tier_weight: Array[float] = [3.0 - 2.0 * behind, 2.0, 0.5 + 2.5 * behind]
	var item: Dictionary = ITEMS[id]
	return tier_weight[int(item["tier"])] * float(DIFFICULTY_WEIGHT.get(int(item.get("difficulty", 3)), 1.0))
