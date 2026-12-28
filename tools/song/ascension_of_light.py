"""Ascension of Light's Expert arrangement: melody plus audible drum/bass attacks.

Rebuild the four baseline tiers with tools/importer/stem_chart.py ascension_of_light
--demucs, then run this script with .venv-pipeline/bin/python. The source is the liked
Suno version linked in the chart; its original WAV lives in sources/originals/suno/.
The stem charter caches measured drum/bass attacks in sources/pace_onsets/.

Expert adds a second-hand rhythm part after the opening, using those measured
attacks at their original times. Strongest attacks win when they are too close.
Keep at least 110 ms between added attacks and any onset, and 180 ms of clearance
on each physical finger, including held sharps. Quiet rests and the ending stay
clear. Easy, Normal, Hard, existing Expert notes and the difficulty model stay as
generated. Re-running replaces only this arrangement's added accents.
"""
from __future__ import annotations

import json
import pathlib
import statistics
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/song"))
import difficulty
import split_expert

SONG = "ascension_of_light"
MIN_STRENGTH = 0.35
ONSET_CLEAR = 0.11
FINGER_CLEAR = 0.18


def finger(note: dict) -> tuple[int, int]:
    key = difficulty._normalised([note])[0]
    return key["hand"], key["finger"]


def arrange(chart: dict, music: dict) -> dict:
    base = [dict(n) for n in chart["difficulties"]["expert"] if "ascension_accent" not in n]
    out = list(base)
    end = min(float(chart["duration"]) - 5.0, max(n["t"] for n in base))
    block = float(music["block"])
    rms = music["rms"]
    medians = {source: statistics.median(v for v in rms[source] if v > 1e-4)
               for source in ("drums", "bass")}
    hits = sorted(
        ((float(t), float(s), source) for source in ("drums", "bass")
         for t, s in music[source] if s >= MIN_STRENGTH),
        key=lambda h: (-h[1], h[0], h[2]),
    )
    for t, strength, source in hits:
        if not 22.0 < t < end:
            continue
        # Reject tiny attacks in quiet rests, using surrounding RMS blocks so an
        # attack at a block boundary is not mistaken for silence.
        around = rms[source][max(0, int((t - 0.125) / block)):int((t + 0.125) / block) + 1]
        if not around or statistics.mean(around) < 0.2 * medians[source]:
            continue
        lead = min(base, key=lambda n: abs(n["t"] - t))
        if abs(lead["t"] - t) > 0.8 or any(abs(n["t"] - t) < ONSET_CLEAR for n in out):
            continue
        # A stable three-key rhythm part on the hand opposite the nearby melody.
        lanes = (7, 8, 6) if split_expert._hand(lead) == 0 else (2, 1, 3)
        for lane in lanes:
            note = {"t": round(t, 4), "d": 0.1, "p": lead["p"], "l": lane,
                    "ascension_accent": source}
            target = finger(note)
            busy = any(
                finger(n) == target
                and n["t"] - FINGER_CLEAR < t
                < n["t"] + (n["d"] if n["d"] >= 0.75 else 0.0) + FINGER_CLEAR
                for n in out
            )
            if not busy:
                out.append(note)
                break
    chart["difficulties"]["expert"] = sorted(out, key=lambda n: (n["t"], n["l"] + 10 * n.get("s", 0)))
    chart["expert_arrangement"] = {
        "version": 1,
        "source": "measured Demucs drum and bass onsets",
        "added_accents": len(out) - len(base),
        "opening_seconds": 22.0,
        "accent_onset_clearance": ONSET_CLEAR,
        "accent_finger_clearance": FINGER_CLEAR,
    }
    return chart


def main() -> None:
    path = ROOT / "game/data/songs" / f"{SONG}.json"
    chart = json.loads(path.read_text())
    music = json.loads((ROOT / "sources/pace_onsets" / f"{SONG}.json").read_text())
    chart = arrange(chart, music)
    problems = split_expert.check(chart)
    if problems:
        raise SystemExit("Unplayable chart: " + "; ".join(problems[:8]))
    rating = difficulty.rate(chart["difficulties"]["expert"])
    others = [
        (difficulty.rate(notes)["score"], p.stem, name)
        for p in path.parent.glob("*.json") if p != path
        for name, notes in json.loads(p.read_text()).get("difficulties", {}).items()
    ]
    previous = max(others)
    if rating["score"] <= previous[0]:
        raise SystemExit(f"Expert is below {previous}; review the musical arrangement")
    path.write_text(json.dumps(chart, indent=1) + "\n")
    print(json.dumps({"rating": rating, "notes": len(chart["difficulties"]["expert"]),
                      "previous_hardest": previous, **chart["expert_arrangement"]}))


if __name__ == "__main__":
    main()
