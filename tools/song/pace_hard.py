"""A gentler start on Normal, Hard and Expert, and steadier pacing on Hard and Expert (playtest, 2026-12-09).

Evan, 2026-12-09: "generally the songs seem much harder in the first 20 seconds than the rest of the
song" and "hard still has lots of slow parts ... some slow and long held is still good i just want it
a bit more paced". Charts follow the lead stem, and songs tend to open on a busy synth riff before the
vocals come in, so on Hard the first 10 s were the busiest stretch of the song on average; and Hard
spent ~16% of the song in gaps of over 1.5 s between presses and ~29% inside holds.

Two steps, run on a chart after split_expert.add_expert():

  warm-up  (Normal, Hard, Expert) where the opening is busier than the song's median 10 s window, the
           first WARM_FULL seconds after the first note are thinned to WARM_LOW of that rate, ramping
           back to the full chart by WARM_END: a power chord's extra keys go first, then the weaker
           (off-beat, short) note of a fast run, then other off-beat notes. Downbeats, holds and the
           first note stay, and no drop opens a hole longer than HOLE_BEATS beats, so it still plays
           the tune. Easy is left alone.
  pacing   (Hard, Expert) about FILL_SHARE of the empty stretches longer than GAP_MIN seconds get a
           short rhythm leading into the next phrase: the drum / bass hits on the beat, at most
           FILL_BEATS beats of them, on three neighbouring home keys around the next note's key. The
           stretches picked are those where the drums and bass play loudest; quiet intros, breakdowns
           and outros stay empty. About TAP_SHARE of the holds of HOLD_TAP_MIN seconds or more (with
           nothing else in them) get 1-3 taps on the other hand, on drum hits on the beat. A fill or a
           tap is never a sharp, never on a key that is held or struck nearby, and never closer than
           songlib.clean_notes' spacing to any other note. Nothing goes in the warm-up's 20 s.

The fills are planned once on Hard and placed on Hard and Expert (each against its own notes: Expert
keeps its sharps and chords, and a hold that is a chord on Expert gets no taps there), so Expert stays
Hard's notes plus its own. Drum and bass onsets and the beat come from the song's stems
(sources/suno_stems, sources/demucs_stems, like stem_chart.py), else the backing audio an authored song
renders, else the chart's own beat grid; they are cached in sources/pace_onsets/<id>.json.

Re-running is safe: a paced chart carries "paced": {"v": VERSION, "opening": {level: [the notes the
warm-up started from]}, "until": {level: seconds}}, and the notes the pass adds carry "f" (1 a fill,
2 a hold tap; Chart.load_file reads only t, d, p, l, s and pw). unpace() takes a chart back to what it
was before the pass, and pace() returns a chart already paced at VERSION untouched, or unpaces and
re-paces one paced by an older version. (split_hard.py / split_expert.py --force on a paced chart
would rebuild from the paced notes: run unpace first; songlib.write_chart and stem_chart.chart_song
build charts fresh and pace them last.)

    .venv-pipeline/bin/python tools/song/pace_hard.py [--force] [--dry] [--unpace] [id ...]
(--force re-paces from the pre-pass notes; --dry prints the before/after table and writes nothing.)
"""
from __future__ import annotations

import json
import math
import pathlib
import statistics
import sys

import numpy as np

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/importer"))
sys.path.insert(0, str(ROOT / "tools/song"))
import difficulty  # noqa: E402

VERSION = 1
CACHE = ROOT / "sources/pace_onsets"
CACHE_VERSION = 1

HOLD_MIN = 0.75  # Chart.HOLD_MIN_SECONDS
CHORD_GAP = 0.03  # Chart.CHORD_SECONDS
MIN_SPACING = 0.11  # songlib.clean_notes: onsets at least this far apart
SAME_KEY_GAP = 0.16  # split_expert.TIGHT_KEY_GAP: an added note keeps this far from another on its key

# Warm-up.
WARM_LEVELS = ("normal", "hard", "expert")
WARM_FULL = 12.0  # seconds after the first note thinned fully
WARM_END = 20.0  # ... back to the full chart by here
WARM_LOW = 1.0  # the first WARM_FULL seconds at most at this share of the song's median 10 s rate
WARM_HIGH = 1.15  # ... ramping to this share at WARM_END (whole drops land under it: ~0.9 in all)
WARM_WINDOW = 4.0  # seconds: the density is checked in windows this long, a second apart
MEDIAN_WINDOW = 10.0
MAX_DROP_FULL = 0.4  # at most this share of the notes in the first WARM_FULL seconds goes
MAX_DROP_RAMP = 0.25  # ... and of those in the ramp
HOLE_BEATS = 2.0  # no drop leaves a gap with nothing to do longer than this many beats (or 1 s) ...
HOLE_ONSETS = 1.5  # ... or more than this many seconds between two presses

# Pacing.
PACE_LEVELS = ("hard", "expert")
GAP_MIN = 1.6  # seconds between two presses: a stretch a fill can go in ...
EMPTY_MIN = 0.8  # ... if this much of it has nothing to press or hold (a hold may fill the rest)
FILL_SHARE = 0.6
FILL_BEATS = 8  # a fill is at most this many beats long, ending just before the next note
BREATH_BEATS = 0.75  # a fill starts at least this many beats (and BREATH_MIN s) after the note or
BREATH_MIN = 0.45    # hold before it ends ...
LEAD_BEATS = 0.75  # ... and ends at least this much before the next note
LEAD_MIN = 0.35
FILL_STEP_MIN = 0.4  # a fill note every beat, or every other beat when beats come faster than this
HOLD_TAP_MIN = 2.0
TAP_SHARE = 0.6
TAP_INSET = 0.5  # seconds after a hold starts before its first tap
TAP_TAIL = 0.35  # ... and before it ends after its last
TAP_SPACING = 0.6
ON_BEAT = 0.06  # a hit within this of a beat is on it
ONSET_FLOOR = 0.15  # onsets weaker than this (of the stem's 95th percentile) are ignored
ACTIVE_LEVEL = 0.5  # drums or bass at least this share of their median loudness ...
ACTIVE_RATE = 1.0  # ... and at least this many hits a second: a stretch where they play


# ---------------------------------------------------------------- the music: beats and hits

def _audio(chart: dict) -> tuple[str, dict[str, pathlib.Path]]:
    """("stems" | "backing" | "", {role: path}): the drums and bass (plus the chordal stems the beat
    grid's downbeats use) from the stems, else the authored song's backing, else nothing."""
    import stem_chart
    sid = chart.get("id", "")
    order = [chart["stem_source"]] if chart.get("stem_source") in stem_chart.STEM_DIRS else []
    for source in order + [s for s in ("suno", "demucs") if s not in order]:
        files = stem_chart.stem_files(sid, source) if (ROOT / stem_chart.STEM_DIRS[source] / sid).is_dir() else {}
        if "drums" in files:
            return "stems", files
    backing = str(chart.get("backing", ""))
    if backing.startswith("res://"):
        path = ROOT / "game" / backing[len("res://"):]
        for candidate in (path, path.with_suffix(".ogg"), path.with_suffix(".wav")):
            if candidate.exists():
                return "backing", {"drums": candidate}
    return "", {}


def _block_rms(audio: np.ndarray, sr: int, block: float) -> list[float]:
    n = int(sr * block)
    count = len(audio) // n
    if count == 0:
        return []
    frames = audio[: count * n].reshape(count, n)
    return [round(float(x), 5) for x in np.sqrt(np.mean(frames * frames, axis=1))]


def _onsets(audio: np.ndarray, sr: int) -> list[list[float]]:
    import librosa
    hop = 256
    env = librosa.onset.onset_strength(y=audio, sr=sr, hop_length=hop)
    frames = librosa.onset.onset_detect(onset_envelope=env, sr=sr, hop_length=hop, backtrack=False)
    if len(frames) == 0:
        return []
    scale = float(np.percentile(env[frames], 95)) + 1e-9
    times = librosa.frames_to_time(frames, sr=sr, hop_length=hop)
    return [[round(float(t), 4), round(min(float(env[f]) / scale, 2.0), 3)] for t, f in zip(times, frames)]


def analyse(chart: dict) -> dict:
    """{"kind", "beats", "downbeats", "drums": [[t, strength]], "bass": [...], "rms": {"drums", "bass"},
    "block"} for a chart, from the cache when its audio has not changed."""
    kind, files = _audio(chart)
    stamp = {k: [str(p.relative_to(ROOT)), p.stat().st_size, int(p.stat().st_mtime)] for k, p in sorted(files.items())}
    path = CACHE / f"{chart.get('id', 'song')}.json"
    if kind and path.exists():
        cached = json.loads(path.read_text())
        if cached.get("v") == CACHE_VERSION and cached.get("stamp") == stamp:
            return cached
    if not kind:
        return _grid_only(chart)
    import stem_chart
    sr = stem_chart.SR
    audio = {name: stem_chart.decode(p, sr, 1) for name, p in files.items()}
    length = max(len(a) for a in audio.values())
    for name in audio:
        audio[name] = np.pad(audio[name], (0, length - len(audio[name])))
    drums = audio["drums"]
    bass = audio.get("bass")
    if kind == "stems":
        # The same harmony stem_chart.chart_song tracked the downbeats on, so the bars agree.
        chordal = [s for s in ("keyboard", "synth", "strings", "guitar") if s in audio] or [s for s in ("other",) if s in audio]
        harmony = sum(audio[s] for s in ["bass", *chordal] if s in audio)
        if not isinstance(harmony, np.ndarray):
            harmony = drums
        _, beats, downbeats = stem_chart.beat_grid(drums, harmony, float(chart.get("bpm", 120.0)))
    else:
        # An authored song is played to its own grid exactly.
        beats, downbeats = _grid(chart, length / sr)
    out = {"v": CACHE_VERSION, "stamp": stamp, "kind": kind,
           "beats": [round(float(b), 4) for b in beats], "downbeats": [round(float(b), 4) for b in downbeats],
           "drums": _onsets(drums, sr), "bass": _onsets(bass, sr) if bass is not None else [],
           "block": 0.25, "rms": {"drums": _block_rms(drums, sr, 0.25),
                                  "bass": _block_rms(bass, sr, 0.25) if bass is not None else []}}
    CACHE.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(out))
    return out


def _grid(chart: dict, until: float) -> tuple[np.ndarray, np.ndarray]:
    beat = 60.0 / float(chart.get("bpm", 120.0))
    per_bar = int(chart.get("beats_per_bar", 4))
    offset = float(chart.get("beat_offset", 0.0))
    beats = offset + beat * np.arange(0, int(until / beat) + per_bar + 1)
    return beats, beats[::per_bar]


def _grid_only(chart: dict) -> dict:
    """No audio to listen to: the chart's own beat, every beat a hit, everywhere as loud."""
    beats, downbeats = _grid(chart, float(chart.get("duration", 0.0)) + 4.0)
    return {"v": CACHE_VERSION, "kind": "grid", "beats": [float(b) for b in beats], "downbeats": [float(b) for b in downbeats],
            "drums": [[float(b), 0.5] for b in beats], "bass": [], "block": 0.25, "rms": {"drums": [], "bass": []}}


class Music:
    """The analysis, ready to query: the beat, metric weight, hits and how much the drums and bass play."""

    def __init__(self, info: dict, span: tuple[float, float]) -> None:
        self.kind = info.get("kind", "grid")
        self.beats = np.asarray(info["beats"], dtype=float)
        self.downbeats = np.asarray(info["downbeats"], dtype=float)
        self.beat = float(np.median(np.diff(self.beats))) if len(self.beats) > 2 else 0.5
        hits = [(t, s, "drums") for t, s in info.get("drums", [])] + [(t, s, "bass") for t, s in info.get("bass", [])]
        hits = [h for h in hits if h[1] >= ONSET_FLOOR]
        hits.sort()
        self.hit_t = np.array([h[0] for h in hits], dtype=float)
        self.hit_s = np.array([h[1] for h in hits], dtype=float)
        self.hit_drum = np.array([h[2] == "drums" for h in hits], dtype=bool)
        self.block = float(info.get("block", 0.25))
        self.rms = {}
        self.median = {}
        a, b = int(span[0] / self.block), int(span[1] / self.block) + 1
        for name in ("drums", "bass"):
            r = np.asarray(info.get("rms", {}).get(name, []), dtype=float)
            inside = r[a:b]
            inside = inside[inside > 1e-4]
            if len(inside) > 8:
                self.rms[name] = r
                self.median[name] = float(np.median(inside))

    def metric(self, t: float) -> float:
        import stem_chart
        return stem_chart.metric_weight(t, self.beats, self.downbeats)

    def activity(self, a: float, b: float) -> tuple[float, float]:
        """(loudness of the louder of drums and bass against its median, hits a second) over [a, b]."""
        level = 1.0
        if self.rms:
            level = 0.0
            for name, r in self.rms.items():
                seg = r[int(a / self.block): max(int(b / self.block), int(a / self.block) + 1)]
                if len(seg):
                    level = max(level, float(np.mean(seg)) / self.median[name])
        inside = (self.hit_t >= a) & (self.hit_t < b)
        # Drums and bass striking together count once.
        times = np.round(self.hit_t[inside] / 0.05)
        rate = len(np.unique(times)) / max(b - a, 1e-6)
        return level, rate

    def hit_near(self, t: float, tol: float = ON_BEAT, drums_only: bool = False) -> tuple[float, float] | None:
        """(time, strength) of the strongest hit within `tol` of t."""
        i0, i1 = np.searchsorted(self.hit_t, [t - tol, t + tol])
        best = None
        for i in range(i0, i1):
            if drums_only and not self.hit_drum[i]:
                continue
            if best is None or self.hit_s[i] > best[1]:
                best = (float(self.hit_t[i]), float(self.hit_s[i]))
        return best


# ---------------------------------------------------------------- notes

def _x(n: dict) -> float:
    return float(n["l"]) + (0.5 if n.get("s") else 0.0)


def _hand(n: dict) -> int:
    if n.get("s"):
        return difficulty.SHARP_HANDS[min(max(int(n["l"]), 0), len(difficulty.SHARP_HANDS) - 1)]
    return 0 if n["l"] < 5 else 1


def _key(n: dict) -> int:
    return int(n["l"]) + (10 if n.get("s") else 0)


def _end(n: dict) -> float:
    return n["t"] + (n["d"] if n["d"] >= HOLD_MIN else 0.0)


def _sorted(notes: list[dict]) -> list[dict]:
    return sorted(notes, key=lambda n: (n["t"], _key(n)))


def _onsets_of(notes: list[dict]) -> list[float]:
    out: list[float] = []
    start = -1e9
    for n in sorted(notes, key=lambda n: n["t"]):
        if n["t"] - start > CHORD_GAP:
            out.append(n["t"])
            start = n["t"]
    return out


def _chord_extras(notes: list[dict]) -> set[int]:
    """ids of the extra keys of each chord: all but the note that best continues the line around it."""
    extras: set[int] = set()
    groups: list[list[dict]] = []
    for n in _sorted(notes):
        if groups and n["t"] - groups[-1][0]["t"] <= CHORD_GAP:
            groups[-1].append(n)
        else:
            groups.append([n])
    for i, g in enumerate(groups):
        if len(g) < 2:
            continue
        around = [groups[j][0] for j in (i - 1, i + 1) if 0 <= j < len(groups) and len(groups[j]) == 1]
        centre = sum(_x(m) for m in around) / len(around) if around else sum(_x(m) for m in g) / len(g)
        main = min(g, key=lambda m: (abs(_x(m) - centre), _x(m)))
        extras.update(id(m) for m in g if m is not main)
    return extras


# ---------------------------------------------------------------- A: warm-up

def median_rate(notes: list[dict]) -> float:
    """Presses a second in the song's median MEDIAN_WINDOW-second window (windows a second apart)."""
    times = np.array(sorted(n["t"] for n in notes))
    if len(times) < 4:
        return 0.0
    starts = np.arange(times[0], max(times[-1] - MEDIAN_WINDOW, times[0]) + 1e-6, 1.0)
    counts = [int(np.sum((times >= s) & (times < s + MEDIAN_WINDOW))) for s in starts]
    return float(np.median(counts)) / MEDIAN_WINDOW


def _target_share(t: float, t0: float) -> float:
    u = t - t0
    if u < WARM_FULL:
        return WARM_LOW
    return WARM_LOW + (WARM_HIGH - WARM_LOW) * min((u - WARM_FULL) / (WARM_END - WARM_FULL), 1.0)


def warm_up(notes: list[dict], music: Music) -> tuple[list[dict], int]:
    """The notes with the opening thinned (see the header). Returns (notes, dropped)."""
    notes = [dict(n) for n in _sorted(notes)]
    if len(notes) < 24:
        return notes, 0
    t0 = notes[0]["t"]
    rate = median_rate(notes)
    first20 = sum(1 for n in notes if n["t"] < t0 + WARM_END) / WARM_END
    first12 = sum(1 for n in notes if n["t"] < t0 + WARM_FULL) / WARM_FULL
    if rate <= 0 or (first20 <= rate and first12 <= rate * WARM_HIGH):
        return notes, 0
    extras = _chord_extras(notes)
    hole = max(1.0, HOLE_BEATS * music.beat)
    region_total = {0: sum(1 for n in notes if n["t"] < t0 + WARM_FULL),
                    1: sum(1 for n in notes if t0 + WARM_FULL <= n["t"] < t0 + WARM_END)}
    region_cap = {0: int(region_total[0] * MAX_DROP_FULL), 1: int(region_total[1] * MAX_DROP_RAMP)}
    dropped_in = {0: 0, 1: 0}
    alive = notes[:]
    metric = {id(n): music.metric(n["t"]) for n in notes}
    fast = max(0.2, min(0.3, music.beat * 0.55))

    def neighbours(n: dict) -> tuple[float | None, float | None, float | None]:
        """Where the player is free before n, the onset before it and the one after it, among the
        live notes (not n's own chord)."""
        before = onset = after = None
        for m in alive:
            if abs(m["t"] - n["t"]) <= CHORD_GAP:
                continue
            if m["t"] < n["t"]:
                # Where the player is free again: the note's onset, or the end of a hold.
                free = max(m["t"], min(_end(m), n["t"]))
                before = free if before is None else max(before, free)
                onset = m["t"] if onset is None else max(onset, m["t"])
            elif after is None:
                after = m["t"]
        return before, onset, after

    def priority(n: dict) -> float | None:
        """Lower goes first; None: keep."""
        if n is alive[0] or n["t"] >= t0 + WARM_END:
            return None
        region = 0 if n["t"] < t0 + WARM_FULL else 1
        if dropped_in[region] >= region_cap[region]:
            return None
        ramp = 0.5 * max(0.0, n["t"] - t0 - WARM_FULL) / (WARM_END - WARM_FULL)
        if id(n) in extras:
            return 0.1 * metric[id(n)] + ramp
        if n["d"] >= HOLD_MIN or metric[id(n)] >= 1.0:
            return None
        if any(m is not n and abs(m["t"] - n["t"]) <= CHORD_GAP for m in alive):
            return None  # the main note of a chord: its extras go instead
        before, onset, after = neighbours(n)
        if before is None or onset is None or after is None:
            return None
        if after - before > hole or after - onset > HOLE_ONSETS:
            return None
        run = min(n["t"] - onset, after - n["t"]) < fast
        return 1.0 + metric[id(n)] + 0.5 * min(n["d"] / music.beat, 1.0) - (0.6 if run else 0.0) + ramp

    dropped = 0
    start = t0
    while start + WARM_WINDOW <= t0 + WARM_END + 1e-6:
        while True:
            window = [n for n in alive if start <= n["t"] < start + WARM_WINDOW]
            share = float(np.mean([_target_share(start + k * 0.5, t0) for k in range(int(WARM_WINDOW * 2))]))
            if len(window) <= rate * share * WARM_WINDOW:
                break
            ranked = [(p, n["t"], _key(n), n) for n in window if (p := priority(n)) is not None]
            if not ranked:
                break
            _, _, _, drop = min(ranked, key=lambda r: r[:3])
            alive = [n for n in alive if n is not drop]
            dropped_in[0 if drop["t"] < t0 + WARM_FULL else 1] += 1
            dropped += 1
        start += 1.0
    # A chord left with one key is a single note again.
    for n in alive:
        if n.get("pw") and not any(m is not n and abs(m["t"] - n["t"]) <= CHORD_GAP for m in alive):
            n.pop("pw", None)
    return alive, dropped


def follow_warm_up(notes: list[dict], hard_before: list[dict], hard_after: list[dict], until: float) -> tuple[list[dict], int]:
    """Expert's opening thinned the way Hard's was: a moment Hard dropped goes, and where Hard's power
    chord became a single note Expert's chord does too; Expert's own extra chords stay. Returns
    (notes, dropped)."""
    def at(group: list[dict], t: float) -> list[dict]:
        return [m for m in group if abs(m["t"] - t) <= CHORD_GAP]

    kept_hard = [m for m in hard_after if m["t"] < until]
    out, dropped = [], 0
    ordered = _sorted(notes)
    extras = _chord_extras(ordered)
    for n in ordered:
        if n["t"] >= until:
            out.append(dict(n))
            continue
        after = at(kept_hard, n["t"])
        if not after:
            dropped += 1
            continue
        if id(n) in extras and len(at(hard_before, n["t"])) > 1 and len(after) == 1:
            dropped += 1
            continue
        out.append(dict(n))
    for n in out:
        if n.get("pw") and len(at(out, n["t"])) < 2:
            n.pop("pw", None)
    return out, dropped


# ---------------------------------------------------------------- B: pacing

def _key_free(notes: list[dict], lane: int, t: float, gap: float = SAME_KEY_GAP) -> bool:
    """Whether home key `lane` has no note within `gap` of t and is not held at t."""
    for m in notes:
        if m.get("s") or m["l"] != lane:
            continue
        if m["t"] - gap < t < _end(m) + gap:
            return False
    return True


def _spaced(notes: list[dict], t: float) -> bool:
    return all(abs(m["t"] - t) >= MIN_SPACING for m in notes)


def _held_at(notes: list[dict], t: float) -> list[dict]:
    return [m for m in notes if m["d"] >= HOLD_MIN and m["t"] < t < m["t"] + m["d"]]


def empty_stretches(notes: list[dict], after: float) -> list[tuple[float, float, dict, dict]]:
    """(free from, to, note before, note after) for each wait of more than GAP_MIN between two presses
    of which at least EMPTY_MIN has nothing to press or hold (the rest may be a hold), from `after` on.
    (The playtest's "slow parts" are long waits between presses: a short hold and then a rest reads
    as one, so the wait is counted from the press, not from the hold's end.)"""
    out = []
    ordered = _sorted(notes)
    free, last = -1e9, None
    for n in ordered:
        if last is not None and n["t"] - last["t"] > CHORD_GAP:
            if n["t"] - last["t"] > GAP_MIN and n["t"] - free >= EMPTY_MIN and last["t"] >= after:
                out.append((free, n["t"], last, n))
        if last is None or n["t"] - last["t"] > CHORD_GAP:
            last = n
        free = max(free, _end(n), n["t"])
    return out


def _fill_lanes(before: dict, after: dict, count: int) -> list[list[int]]:
    """For each fill note, its keys in order of preference: a figure over three neighbouring home
    keys on the next note's hand, around its key, moving the way the tune moves into it."""
    hand = _hand(after)
    lo, hi = (0, 4) if hand == 0 else (5, 9)
    centre = min(max(int(round(_x(after) - (0.5 if after.get("s") else 0.0))), lo), hi)
    mid = min(max(centre, lo + 1), hi - 1)
    trio = [mid - 1, mid, mid + 1]
    if after["p"] < before["p"]:
        trio.reverse()  # the tune comes down into the next phrase: so does the fill
    cycle = [trio[0], trio[1], trio[2], trio[1]]
    # The figure ends on the key beside the next note's, never on it.
    phase = 0
    for p in range(4):
        if cycle[(count - 1 + p) % 4] != centre:
            phase = p
            break
    lanes = [cycle[(i + phase) % 4] for i in range(count)]
    return [[lane] + [k for k in trio if k != lane] for lane in lanes]


def plan_fills(notes: list[dict], music: Music, t0: float) -> list[dict]:
    """The fills for a level's notes: [{t, d, p, l, f: 1, choices: [lanes]}]."""
    stretches = empty_stretches(notes, t0 + WARM_END)
    if not stretches:
        return []
    want = int(round(len(stretches) * FILL_SHARE))
    beat = music.beat
    ranked = []
    for a, b, before, after in stretches:
        level, rate = music.activity(a, b)
        if level >= ACTIVE_LEVEL and rate >= ACTIVE_RATE:
            ranked.append((-min(level, 2.0) - 0.05 * min(rate, 8.0), -(b - a), a, b, before, after))
    ranked.sort(key=lambda r: r[:3])
    step = beat if beat >= FILL_STEP_MIN else 2.0 * beat
    out: list[dict] = []
    done = 0
    for _, _, a, b, before, after in ranked:
        if done >= want:
            break
        start = a + max(BREATH_MIN, BREATH_BEATS * beat)
        end = b - max(LEAD_MIN, LEAD_BEATS * beat)
        start = max(start, end - FILL_BEATS * beat)
        if end - start < 0:
            continue
        times: list[float] = []
        grid = [x for x in music.beats if start - ON_BEAT <= x <= end + ON_BEAT]
        if step > beat and len(music.downbeats):
            # Every other beat, counted from the bar line.
            db = float(music.downbeats[np.argmin(np.abs(music.downbeats - start))])
            grid = [x for x in grid if int(round((x - db) / beat)) % 2 == 0]
        for x in grid:
            hit = music.hit_near(float(x))
            if hit is None:
                continue
            t = hit[0]
            if start <= t <= end and (not times or t - times[-1] >= 0.75 * step):
                times.append(t)
        if not times:
            continue
        choices = _fill_lanes(before, after, len(times))
        p = int(after["p"])
        for t, lanes in zip(times, choices):
            out.append({"t": round(t, 4), "d": round(min(0.2, 0.5 * step), 4), "p": p, "l": lanes[0], "f": 1,
                        "choices": lanes, "hand": _hand(after)})
        done += 1
    return out


def plan_taps(notes: list[dict], music: Music, t0: float) -> list[dict]:
    """The hold taps for a level's notes: [{t, d, p, l, f: 2, choices, hold_t, hold_l}]."""
    ordered = _sorted(notes)
    holds = []
    for n in ordered:
        if n["d"] < HOLD_TAP_MIN or n["t"] < t0 + WARM_END:
            continue
        # Only a hold with nothing else to play while it lasts (a chord's other key held with it is fine).
        busy = any(m is not n and n["t"] + CHORD_GAP < m["t"] < n["t"] + n["d"] - 0.05 for m in ordered)
        if not busy:
            holds.append(n)
    want = int(round(len(holds) * TAP_SHARE))
    ranked = []
    for n in holds:
        level, rate = music.activity(n["t"], n["t"] + n["d"])
        if level >= ACTIVE_LEVEL and rate >= ACTIVE_RATE:
            ranked.append((-min(level, 2.0) - 0.05 * min(rate, 8.0), n["t"], n))
    ranked.sort(key=lambda r: r[:2])
    beat = music.beat
    out: list[dict] = []
    done = 0
    for _, _, hold in ranked:
        if done >= want:
            break
        count = 1 if hold["d"] < 3.0 else (2 if hold["d"] < 4.5 else 3)
        a = hold["t"] + max(TAP_INSET, beat)
        b = hold["t"] + hold["d"] - TAP_TAIL
        cands = []
        for x in music.beats:
            if a <= x <= b:
                hit = music.hit_near(float(x), drums_only=music.kind == "stems")
                if hit is not None and a <= hit[0] <= b:
                    cands.append((hit[0], music.metric(float(x)) + hit[1]))
        # The taps split the hold evenly: for each, the strongest drum hit on a beat near its share
        # of the hold (a downbeat counts for more), so the hold never runs long between presses.
        picked: list[float] = []
        for i in range(count):
            aim = hold["t"] + hold["d"] * (i + 1) / (count + 1)
            near = [(w - abs(t - aim) / max(beat, 0.25), t) for t, w in cands
                    if abs(t - aim) <= 1.5 * beat and all(abs(t - q) >= max(TAP_SPACING, beat) for q in picked)]
            if near:
                picked.append(max(near)[1])
        if not picked:
            continue
        picked.sort()
        hand = _hand(hold)
        lo, hi = (5, 9) if hand == 0 else (0, 4)
        mirror = min(max(int(round(9.0 - _x(hold))), lo), hi)
        step_in = 1 if mirror < (lo + hi) / 2 else -1
        for i, t in enumerate(picked):
            lane = mirror + (step_in if i % 2 else 0)
            choices = [lane] + sorted((k for k in range(lo, hi + 1) if k != lane), key=lambda k: (abs(k - lane), k))
            out.append({"t": round(t, 4), "d": round(min(0.2, 0.5 * beat), 4), "p": int(hold["p"]), "l": lane, "f": 2,
                        "choices": choices, "hold_t": hold["t"], "hold_x": _x(hold)})
        done += 1
    return out


def place(notes: list[dict], plan: list[dict]) -> tuple[list[dict], int, int]:
    """The notes with the planned fills and taps added where this level's keys allow.
    Returns (notes, fills, taps)."""
    out = [dict(n) for n in notes]
    fills = taps = 0
    for item in sorted(plan, key=lambda q: q["t"]):
        t = item["t"]
        if not _spaced(out, t):
            continue
        if item["f"] == 2:
            # The hold must be this level's too, alone and not a chord (Expert makes some held notes chords).
            hold = [m for m in out if abs(m["t"] - item["hold_t"]) < 0.005 and m["d"] >= HOLD_TAP_MIN
                    and abs(_x(m) - item["hold_x"]) < 0.01]
            if not hold or hold[0].get("pw") or len(_held_at(out, t)) != 1:
                continue
        elif _held_at(out, t):
            continue
        lane = next((k for k in item["choices"] if _key_free(out, k, t)), None)
        if lane is None:
            continue
        out.append({"t": t, "d": item["d"], "p": item["p"], "l": lane, "f": item["f"]})
        if item["f"] == 1:
            fills += 1
        else:
            taps += 1
    return _sorted(out), fills, taps


# ---------------------------------------------------------------- the pass

def unpace(chart: dict) -> dict:
    """The chart as it was before pace() ran on it (itself if it was never paced)."""
    paced = chart.get("paced")
    if not paced:
        return chart
    levels = dict(chart.get("difficulties", {}))
    opening = paced.get("opening", {})
    until = paced.get("until", {})
    for name, notes in levels.items():
        kept = [n for n in notes if not n.get("f")]
        if name in opening:
            kept = [dict(n) for n in opening[name]] + [n for n in kept if n["t"] >= float(until[name])]
        levels[name] = _sorted(kept)
    out = {k: v for k, v in chart.items() if k != "paced"}
    out["difficulties"] = levels
    if "normal" in levels:
        out["notes"] = levels["normal"]
    return out


def pace(chart: dict, force: bool = False, report: dict | None = None) -> dict:
    """The chart with the warm-up and the pacing applied (see the header). `report`, if given, gets
    {"dropped": {level: n}, "fills": {level: n}, "taps": {level: n}}."""
    paced = chart.get("paced")
    if paced and paced.get("v") == VERSION and not force:
        return chart
    base = unpace(chart)
    levels = dict(base.get("difficulties", {}))
    if not levels or not any(levels.get(k) for k in WARM_LEVELS):
        return base
    every = [n for v in levels.values() for n in v]
    span = (min(n["t"] for n in every), max(_end(n) for n in every))
    music = Music(analyse(base), span)
    rep = {"dropped": {}, "fills": {}, "taps": {}}
    opening: dict[str, list[dict]] = {}
    until: dict[str, float] = {}
    for name in WARM_LEVELS:
        notes = levels.get(name)
        if not notes:
            continue
        if name == "expert" and levels.get("hard"):
            # Expert follows Hard's warm-up (none if Hard had none), so it stays Hard's notes plus its
            # own sharps and chords: on its own, its extra chords made it thin openings Hard kept.
            if "hard" not in opening:
                continue
            thinned, dropped = follow_warm_up(notes, opening["hard"], levels["hard"], until["hard"])
        else:
            thinned, dropped = warm_up(notes, music)
        rep["dropped"][name] = dropped
        if dropped:
            t0 = min(n["t"] for n in notes)
            until[name] = round(t0 + WARM_END, 4)
            opening[name] = [dict(n) for n in _sorted(notes) if n["t"] < until[name]]
            levels[name] = thinned
    # The fills are planned on Hard (Expert's line less its sharps and extra chords) and placed on both.
    source = levels.get("hard") or levels.get("expert")
    if source:
        t0 = min(n["t"] for n in source)
        plan = plan_fills(source, music, t0) + plan_taps(source, music, t0)
        for name in PACE_LEVELS:
            if levels.get(name):
                levels[name], rep["fills"][name], rep["taps"][name] = place(levels[name], plan)
    out = dict(base)
    out["difficulties"] = {k: [_public(n) for n in v] for k, v in levels.items()}
    if "normal" in levels:
        out["notes"] = out["difficulties"]["normal"]
    out["paced"] = {"v": VERSION, "opening": {k: [_public(n) for n in v] for k, v in opening.items()}, "until": until}
    if report is not None:
        report.update(rep)
    return out


def _public(n: dict) -> dict:
    keys = ("t", "d", "p", "l", "s", "pw", "f")
    return {k: n[k] for k in keys if k in n and (k in ("t", "d", "p", "l") or n[k])}


# ---------------------------------------------------------------- stats and the command line

def stats(notes: list[dict], duration: float) -> dict:
    """Presses a second in the first 20 s after the first note and in the rest; the share of the
    song in gaps of over 1.5 s between presses (holds included: what the playtest measured) and in
    stretches of over 1.5 s with nothing to press or hold; the share inside holds of 0.5 s or more;
    the median 10 s rate; and the game's rating."""
    if len(notes) < 2:
        return {}
    ordered = _sorted(notes)
    t0 = ordered[0]["t"]
    last = max(n["t"] + n["d"] for n in ordered)
    duration = max(duration, last)
    first = sum(1 for n in ordered if n["t"] < t0 + WARM_END) / WARM_END
    rest = sum(1 for n in ordered if n["t"] >= t0 + WARM_END) / max(last - t0 - WARM_END, 1.0)
    ons = _onsets_of(ordered)
    gaps = sum(b - a for a, b in zip(ons, ons[1:]) if b - a > 1.5)
    empty, free = 0.0, t0
    for n in ordered:
        if n["t"] - free > 1.5:
            empty += n["t"] - free
        free = max(free, _end(n), n["t"])
    held, reach = 0.0, -1e9
    for n in sorted(ordered, key=lambda n: n["t"]):
        if n["d"] >= 0.5:
            a, b = max(n["t"], reach), n["t"] + n["d"]
            if b > a:
                held += b - a
                reach = b
    return {"first20": first, "rest": rest, "median10": median_rate(ordered), "gaps": gaps / duration,
            "empty": empty / duration, "held": held / duration, "level": difficulty.rate(ordered)["level"]}


def main(argv: list[str]) -> None:
    force, dry, undo = "--force" in argv, "--dry" in argv, "--unpace" in argv
    ids = [a for a in argv if not a.startswith("--")]
    paths = [ROOT / f"game/data/songs/{i}.json" for i in ids] if ids else sorted((ROOT / "game/data/songs").glob("*.json"))
    table: dict[str, dict[str, list]] = {}
    for path in paths:
        chart = json.loads(path.read_text())
        if undo:
            if chart.get("paced") and not dry:
                path.write_text(json.dumps(unpace(chart), indent=1))
            print(f"{path.stem}: unpaced")
            continue
        before_chart = unpace(chart)
        report: dict = {}
        after_chart = pace(chart, force=force, report=report)
        duration = float(chart.get("duration", 0.0))
        line = [path.stem[:30].ljust(30)]
        for name in ("easy", "normal", "hard", "expert"):
            a, b = before_chart["difficulties"].get(name), after_chart["difficulties"].get(name)
            if not a:
                continue
            sa, sb = stats(a, duration), stats(b, duration)
            table.setdefault(name, {"before": [], "after": []})
            table[name]["before"].append(sa)
            table[name]["after"].append(sb)
            extra = sum(1 for n in b if n.get("f") == 1), sum(1 for n in b if n.get("f") == 2)
            line.append(f"{name[0].upper()} {sa['first20']:.1f}/{sa['rest']:.1f}->{sb['first20']:.1f}/{sb['rest']:.1f}"
                        f" gap {100 * sa['gaps']:.0f}->{100 * sb['gaps']:.0f}% Lv {sa['level']:.1f}->{sb['level']:.1f}"
                        + (f" +{extra[0]}f{extra[1]}t" if any(extra) else ""))
        print("  ".join(line))
        if not dry and after_chart is not chart:
            path.write_text(json.dumps(after_chart, indent=1))
    if undo:
        return
    print()
    for name, rows in table.items():
        for when in ("before", "after"):
            r = rows[when]
            mean = lambda k: statistics.mean(x[k] for x in r)  # noqa: E731
            busy = sum(1 for x in r if x["first20"] > 1.2 * x["rest"])
            over = sum(1 for x in r if x["first20"] > x["median10"])
            print(f"{name:6s} {when:6s} first20 {mean('first20'):.2f}/s rest {mean('rest'):.2f}/s"
                  f" (>1.2x rest: {busy}, >median 10 s: {over} of {len(r)})  gaps>1.5s {100 * mean('gaps'):.1f}%"
                  f"  empty>1.5s {100 * mean('empty'):.1f}%  in holds {100 * mean('held'):.1f}%  Lv {mean('level'):.2f}")


if __name__ == "__main__":
    main(sys.argv[1:])
