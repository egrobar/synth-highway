"""Expert, and the sharps moved off Normal and Hard (playtest, 2026-12-07).

Evan, after v16: "add new difficulty. make expert. move most sharps to expert ... make hard mode just
lean more on more notes harder riffs less on sharps. most sharps should be expert. a few spliced in is
fine". Sharps (notes outside the song's key, played on the top row W E R T Y U I O P) were on Normal
and Hard, and they were what made Hard hard, more than its notes did.

From a chart's Hard (the whole line: every note, the fills, power chords on the big hits):

  expert  that line as it is, every sharp on the top row, plus a power chord on the strong downbeats
          Hard leaves single (EXPERT_CHORD_SPACING apart at least), so Expert is still a step up in a
          song with few or no sharps
  hard    the same notes, the same riffs and chords, with the sharps moved onto a home key (fold());
          a few stay (HARD_SHARP_SHARE of them, the easiest to read: alone, not in a chord, at least
          HARD_SHARP_SPACING apart), so a sharp still turns up now and then
  normal  every sharp moved onto a home key

A sharp sits between two home keys (lane i: between home lanes i and i+1); fold() takes the one of
the two that keeps the tune's shape against the notes before and after it, and never a key another
note needs at that moment (a press goes to the nearest note on its key: Judge). A sharp neither key
can take is left out of that level.

A song with no Hard (its full chart rates as Normal: split_hard.py) gets an Expert only if its Normal
has sharps: the Normal it had, sharps and all; its Normal loses them.

stem_chart.chart_song() and songlib.write_chart() call add_expert() as they write a chart; run this
file to apply it to the charts already written:
    .venv-pipeline/bin/python tools/song/split_expert.py [--force] [--dry] [id ...]
(--force rebuilds a song that already has Expert, from its Expert; --dry prints and writes nothing.)
"""
from __future__ import annotations

import json
import pathlib
import sys

import numpy as np

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/importer"))
sys.path.insert(0, str(ROOT / "tools/song"))
import difficulty  # noqa: E402

HARD_SHARP_SHARE = 0.2
HARD_SHARP_SPACING = 4.0  # seconds between the sharps Hard keeps
SHARP_ALONE = 0.3  # a kept sharp has no other note this close
EXPERT_CHORD_SPACING = 1.2  # seconds from any other chord, at least, and a bar
LANE_CLEAR = 0.3  # stem_chart.LANE_CLEAR: a chord's second key is free this long around it
SAME_KEY_GAP = 0.09  # a folded note never lands this close to another note on its key
TIGHT_KEY_GAP = 0.16  # ... and avoids landing this close when the other key is free
HOLD_MIN = 0.75  # Chart.HOLD_MIN_SECONDS
CHORD_GAP = 0.03  # Chart.CHORD_SECONDS


def level_of(notes: list[dict]) -> float:
    return difficulty.rate(notes)["level"] if len(notes) > 1 else 1.0


def _x(n: dict) -> float:
    """Where a note's key sits across the board: home lane l, or l + 0.5 for a sharp."""
    return float(n["l"]) + (0.5 if n.get("s") else 0.0)


def _plain(notes: list[dict]) -> list[dict]:
    keys = ("t", "d", "p", "l", "s", "pw")
    out = [{k: n[k] for k in keys if k in n and (k in ("t", "d", "p", "l") or n[k])} for n in notes]
    return sorted(out, key=lambda n: (n["t"], n["l"] + (10 if n.get("s") else 0)))


def _key_busy(notes: list[dict], skip: dict, lane: int, start: float, end: float, gap: float) -> bool:
    """Whether home key `lane` has another note within `gap` of [start, end], or a hold over it."""
    for m in notes:
        if m is skip or m.get("s") or m["l"] != lane:
            continue
        m_end = m["t"] + (m["d"] if m["d"] >= HOLD_MIN else 0.0)
        if m["t"] - gap < end and m_end + gap > start:
            return True
    return False


def _neighbour(notes: list[dict], i: int, step: int) -> dict | None:
    """The nearest note before (step -1) or after (+1) note i that is not struck with it."""
    t = notes[i]["t"]
    j = i + step
    while 0 <= j < len(notes):
        if abs(notes[j]["t"] - t) > CHORD_GAP:
            return notes[j]
        j += step
    return None


def fold(notes: list[dict], keep: set[int] | None = None) -> tuple[list[dict], int, int]:
    """The notes with every sharp (but those whose index is in `keep`) moved onto a home key.
    Returns (notes, folded, dropped)."""
    keep = keep or set()
    out = [dict(n) for n in sorted(notes, key=lambda n: (n["t"], _x(n)))]
    folded = dropped = 0
    drop: list[dict] = []
    for i, n in enumerate(out):
        if not n.get("s") or n.get("_id") in keep:
            continue
        start, end = n["t"], n["t"] + (n["d"] if n["d"] >= HOLD_MIN else 0.0)
        before, after = _neighbour(out, i, -1), _neighbour(out, i, 1)
        best, best_score = None, None
        for lane in (int(n["l"]), int(n["l"]) + 1):
            if lane > 9 or _key_busy(out, n, lane, start, end, SAME_KEY_GAP):
                continue
            score = 0.0
            # The tune's shape: up from the note before stays up, down stays down.
            for other in (before, after):
                if other is None:
                    continue
                pitch = np.sign(n["p"] - other["p"]) if other is before else np.sign(other["p"] - n["p"])
                move = np.sign(lane - _x(other)) if other is before else np.sign(_x(other) - lane)
                score += 1.0 if pitch == move else (0.4 if move == 0 or pitch == 0 else 0.0)
            # A key just struck (or about to be) makes a fast repeat the tune does not have.
            if _key_busy(out, n, lane, start, end, TIGHT_KEY_GAP):
                score -= 0.6
            for other in (before, after):
                if other is not None and not other.get("s") and other["l"] == lane:
                    score -= 0.3
            if best_score is None or score > best_score:
                best, best_score = lane, score
        if best is None:
            drop.append(n)
            dropped += 1
            continue
        n["l"] = best
        n.pop("s", None)
        folded += 1
    out = [n for n in out if not any(n is d for d in drop)]
    # A chord whose other notes all went keeps no "pw" on the one left.
    for n in out:
        if n.get("pw") and not any(m is not n and m.get("pw") and abs(m["t"] - n["t"]) <= CHORD_GAP for m in out):
            n.pop("pw", None)
    return out, folded, dropped


def _sharps_to_keep(notes: list[dict]) -> set[int]:
    """The ids of the sharps Hard keeps: HARD_SHARP_SHARE of them, alone, outside chords, spread out."""
    sharps = [n for n in notes if n.get("s")]
    want = int(len(sharps) * HARD_SHARP_SHARE)
    if want == 0:
        return set()
    times = np.array([n["t"] for n in notes])

    def alone(n: dict) -> bool:
        near = np.abs(times - n["t"])
        return int(np.sum(near < SHARP_ALONE)) <= 1

    ranked = sorted((n for n in sharps if not n.get("pw") and alone(n)), key=lambda n: -n["d"])
    kept: list[dict] = []
    for n in ranked:
        if len(kept) >= want:
            break
        if all(abs(n["t"] - k["t"]) >= HARD_SHARP_SPACING for k in kept):
            kept.append(n)
    return {k["_id"] for k in kept}


def _grid(chart: dict, until: float) -> tuple[np.ndarray, float]:
    beat = 60.0 / float(chart["bpm"])
    per_bar = int(chart.get("beats_per_bar", 4))
    offset = float(chart.get("beat_offset", 0.0))
    beats = offset + beat * np.arange(0, int(until / beat) + per_bar + 1)
    return beats[::per_bar], beat * per_bar


def _hand(n: dict) -> int:
    if n.get("s"):
        return difficulty.SHARP_HANDS[min(max(int(n["l"]), 0), len(difficulty.SHARP_HANDS) - 1)]
    return 0 if n["l"] < 5 else 1


def add_chords(chart: dict, notes: list[dict]) -> list[dict]:
    """Expert's extra power chords: on the notes that open a bar, where Hard has a single note, at least
    EXPERT_CHORD_SPACING (and a bar) from any other chord; the second key on the other hand, mirrored,
    free for LANE_CLEAR around it (stem_chart.with_power_chords)."""
    out = [dict(n) for n in notes]
    if len(out) < 8:
        return out
    downbeats, bar = _grid(chart, out[-1]["t"] + 1.0)
    spacing = max(EXPERT_CHORD_SPACING, bar * 0.98)
    chords = sorted({round(n["t"], 3) for n in out if n.get("pw")})
    candidates = []
    for n in out:
        if n.get("pw"):
            continue
        if any(m is not n and abs(m["t"] - n["t"]) <= CHORD_GAP for m in out):
            continue
        if len(downbeats) and float(np.min(np.abs(downbeats - n["t"]))) < 0.04:
            candidates.append(n)
    # Longest first: a held note on the bar is the biggest moment there.
    for n in sorted(candidates, key=lambda n: -n["d"]):
        if any(abs(n["t"] - c) < spacing for c in chords):
            continue
        hand, x = _hand(n), _x(n)
        start, end = n["t"] - LANE_CLEAR, n["t"] + n["d"] + LANE_CLEAR
        for lane in sorted(range(5, 10) if hand == 0 else range(0, 5), key=lambda l: abs(l - (9.0 - x))):
            busy = any(m is not n and m["l"] == lane and not m.get("s") and m["t"] < end and m["t"] + m["d"] > start
                       for m in out)
            if not busy:
                n["pw"] = 1
                out.append({"t": n["t"], "d": n["d"], "p": n["p"], "l": lane, "pw": 1})
                chords.append(round(n["t"], 3))
                break
    return sorted(out, key=lambda n: (n["t"], _x(n)))


def add_expert(chart: dict, force: bool = False) -> dict:
    """The chart with Expert added and the sharps moved off Normal and Hard (see the header)."""
    levels = dict(chart.get("difficulties", {}))
    if not levels or (levels.get("expert") and not force):
        return chart
    full = levels.get("expert") if force and levels.get("expert") else levels.get("hard")
    out = dict(chart)
    if full:
        line = [dict(n, _id=i) for i, n in enumerate(full)]
        if force and levels.get("expert"):
            # Rebuilt from an earlier Expert: its own extra chords come off first, so they are not doubled.
            line = _without_expert_chords(line, levels.get("hard", []))
        expert = add_chords(chart, line)
        hard, _, _ = fold(line, _sharps_to_keep(line))
        levels["expert"] = _plain(expert)
        levels["hard"] = _plain(hard)
    elif any(n.get("s") for n in levels.get("normal", [])):
        line = [dict(n, _id=i) for i, n in enumerate(levels["normal"])]
        levels["expert"] = _plain(add_chords(chart, line))
    if any(n.get("s") for n in levels.get("normal", [])):
        normal, _, _ = fold([dict(n, _id=i) for i, n in enumerate(levels["normal"])])
        levels["normal"] = _plain(normal)
    for name in ("easy", "normal", "hard", "expert"):
        if levels.get(name):
            levels[name] = _single([{k: v for k, v in n.items() if k != "_id"} for n in levels[name]])
    out["difficulties"] = levels
    out["notes"] = levels.get("normal", out.get("notes", []))
    return out


def _single(notes: list[dict]) -> list[dict]:
    """The notes with any note doubled on its own key at the same moment taken out (the longer kept).
    Three charts had one in every level (Flip and Burn II at 1:44, both Symphony No. 1 movements): the
    second could never be struck, so it counted as a miss."""
    out: list[dict] = []
    for n in sorted(notes, key=lambda n: (n["t"], -n["d"])):
        key = int(n["l"]) + (10 if n.get("s") else 0)
        if any(int(m["l"]) + (10 if m.get("s") else 0) == key and abs(m["t"] - n["t"]) <= CHORD_GAP for m in out[-6:]):
            continue
        out.append(n)
    return _plain(out)


def _without_expert_chords(line: list[dict], hard: list[dict]) -> list[dict]:
    """Expert's notes less the chord keys add_chords() put in: a chord note at a time where Hard had none."""
    hard_chords = {round(float(n["t"]), 3) for n in hard if n.get("pw")}
    out, seen = [], set()
    for n in line:
        t = round(float(n["t"]), 3)
        if n.get("pw") and t not in hard_chords:
            if t in seen:
                continue
            seen.add(t)
            n = {k: v for k, v in n.items() if k != "pw"}
        out.append(n)
    return out


def check(chart: dict) -> list[str]:
    """Problems a level would have in play: two notes on one key at once, or a note inside a hold."""
    problems = []
    for name, notes in chart.get("difficulties", {}).items():
        keyed: dict[int, list[dict]] = {}
        for n in notes:
            keyed.setdefault(int(n["l"]) + (10 if n.get("s") else 0), []).append(n)
        for key, on in keyed.items():
            on.sort(key=lambda n: n["t"])
            for a, b in zip(on, on[1:]):
                a_end = a["t"] + (a["d"] if a["d"] >= HOLD_MIN else 0.0)
                if b["t"] - a["t"] < 0.06 or b["t"] < a_end:
                    problems.append(f"{name}: key {key} at {a['t']:.2f} and {b['t']:.2f}")
    return problems


def main(argv: list[str]) -> None:
    force, dry = "--force" in argv, "--dry" in argv
    ids = [a for a in argv if not a.startswith("--")]
    paths = [ROOT / f"game/data/songs/{i}.json" for i in ids] if ids else sorted((ROOT / "game/data/songs").glob("*.json"))
    for path in paths:
        chart = json.loads(path.read_text())
        before = {k: (round(level_of(v), 1), sum(1 for n in v if n.get("s"))) for k, v in chart.get("difficulties", {}).items() if v}
        after_chart = add_expert(chart, force)
        if after_chart is chart:
            print(f"{path.stem}: unchanged")
            continue
        after = {k: (round(level_of(v), 1), sum(1 for n in v if n.get("s")), len(v)) for k, v in after_chart["difficulties"].items() if v}
        problems = check(after_chart)
        print(f"{path.stem}: before (level, sharps) {before}\n    after (level, sharps, notes) {after}"
              + (f"\n    PROBLEMS {problems[:4]}" if problems else ""))
        if not dry:
            path.write_text(json.dumps(after_chart, indent=1))


if __name__ == "__main__":
    main(sys.argv[1:])
