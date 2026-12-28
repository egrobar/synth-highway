"""Makes a song singable: its vocal chart and the two stems the Sing mode plays.

Writes, for song SONG_ID:
  game/data/vocals/SONG_ID.json             the vocal chart (VocalChart): phrases of pitched notes,
                                            each word on the note it starts, the lyric lines
  game/assets/songs/SONG_ID/sing_backing.ogg   the band without the voice
  game/assets/songs/SONG_ID/sing_vocal.ogg     the voice alone (the guide, off by default)

From either Demucs stems already made (--stems DIR holding vocals.wav, drums.wav, bass.wav,
other.wav) or the song's audio (--audio FILE, separated here with Demucs htdemucs). The stems must
be on the same timeline as the game's own audio for the song (the station songs' original files:
space-mmo/assets/radio/<station>/<title>.ogg).

Notes: librosa pyin on the vocal stem (the tracker pipeline/refine_melody.py trusts), median
smoothed, then cut into notes with hysteresis: a note holds its pitch until the voice sits more
than SPLIT semitones away for SPLIT_FRAMES frames in a row, so vibrato stays one note and a step or
a slide becomes new notes. Pitches are whole semitones, as on a Rock Band vocal lane. Then octave
slips are folded back (fold_octaves): a note the tracker heard an octave off, or bass bleeding into
the vocal stem, moves by octaves to sit within FOLD semitones of its line (the game never scores the
octave, so this only keeps the lane drawing the tune as sung).

Lyrics (--lyrics, optional): the word-timed JSON that pipeline/align_lyrics.py writes (a list of
lines, each a list of {"start", "end", "word"}). Each line is a phrase. A word goes on the first
note that starts inside it; the notes after it inside the word are its held syllables ("-" on
screen). A word with no note under it becomes a spoken note (scored on being heard, not on pitch).
Notes outside every word (ad-libs, effects, other voices left in the stem) are dropped. Without
lyrics, phrases are cut at gaps of PHRASE_GAP seconds and carry no words.

Usage:
  python tools/vocal/make_vocal_chart.py SONG_ID (--stems DIR | --audio FILE) [--lyrics LYRICS.json]
         [--work DIR]
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile

import librosa
import numpy as np
import soundfile as sf

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.normpath(os.path.join(HERE, "..", ".."))
GAME = os.path.join(ROOT, "game")
RATE = 44100
PYIN_RATE = 22050
HOP = 256
SPLIT = 0.8
SPLIT_FRAMES = 4
GAP_FRAMES = 3
MIN_NOTE = 0.08
MERGE_GAP = 0.06
PHRASE_GAP = 0.6
# How far outside a word a note may start and still belong to it (alignment slop).
WORD_SLOP = 0.12


def stems_from(args, work):
    if args.stems:
        return args.stems
    out = os.path.join(work, "demucs")
    subprocess.run([sys.executable, "-m", "demucs", "-n", "htdemucs", "-o", out, args.audio], check=True)
    name = os.path.splitext(os.path.basename(args.audio))[0]
    return os.path.join(out, "htdemucs", name)


def load(path):
    audio, rate = sf.read(path, dtype="float32", always_2d=True)
    if audio.shape[1] == 1:
        audio = np.repeat(audio, 2, axis=1)
    if rate != RATE:
        audio = np.stack([librosa.resample(audio[:, c], orig_sr=rate, target_sr=RATE) for c in range(2)], axis=1)
    return audio


def write_ogg(path, audio):
    peak = float(np.max(np.abs(audio))) if audio.size else 0.0
    if peak > 0.99:
        audio = audio * (0.99 / peak)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    # In blocks: libsndfile's Vorbis encoder overflows the stack on a whole song in one write
    # (Windows, libsndfile 1.2.2).
    with sf.SoundFile(path, "w", RATE, audio.shape[1], format="OGG", subtype="VORBIS") as f:
        for start in range(0, len(audio), 16384):
            f.write(np.ascontiguousarray(audio[start: start + 16384]))


def pitch_track(vocals):
    mono = librosa.resample(vocals.mean(axis=1), orig_sr=RATE, target_sr=PYIN_RATE)
    f0, voiced, _ = librosa.pyin(mono, fmin=65.0, fmax=1050.0, sr=PYIN_RATE, frame_length=2048, hop_length=HOP)
    times = librosa.times_like(f0, sr=PYIN_RATE, hop_length=HOP)
    midi = np.where(voiced, librosa.hz_to_midi(np.nan_to_num(f0, nan=1.0)), np.nan)
    # Median over 5 frames inside each voiced run (never across a gap).
    smooth = midi.copy()
    for i in range(len(midi)):
        if np.isnan(midi[i]):
            continue
        window = midi[max(0, i - 2): i + 3]
        smooth[i] = np.nanmedian(window)
    return times, smooth


def cut_notes(times, midi):
    """[t, d, pitch] notes from a smoothed pitch track."""
    frame = HOP / PYIN_RATE
    notes = []
    current = None  # [first frame, last frame, list of values]
    gap = 0
    away = 0

    def close():
        if current is None:
            return
        first, last, values = current
        start = times[first]
        length = times[last] + frame - start
        if length >= MIN_NOTE:
            notes.append([float(start), float(length), int(round(float(np.median(values))))])

    for i, m in enumerate(midi):
        if np.isnan(m):
            gap += 1
            if gap > GAP_FRAMES and current is not None:
                close()
                current = None
            continue
        gap = 0
        if current is None:
            current = [i, i, [m]]
            away = 0
            continue
        reference = float(np.median(current[2][-12:]))
        if abs(m - reference) > SPLIT:
            away += 1
            if away >= SPLIT_FRAMES:
                # The voice moved: end the note where it left, start the new one there.
                current[1] = i - away
                current[2] = current[2][:-(away - 1)] if away > 1 else current[2]
                close()
                current = [i - away + 1, i, [v for v in midi[i - away + 1: i + 1] if not np.isnan(v)]]
                away = 0
                continue
        else:
            away = 0
        current[1] = i
        current[2].append(m)
    close()
    # Merge a note into the one before when they are the same pitch and barely apart.
    merged = []
    for n in notes:
        if merged and merged[-1][2] == n[2] and n[0] - (merged[-1][0] + merged[-1][1]) < MERGE_GAP:
            merged[-1][1] = n[0] + n[1] - merged[-1][0]
        else:
            merged.append(n)
    return merged


def split_at_words(notes, lines):
    """Syllables sung on one pitch without a breath come out of the pitch track as one long note;
    cut it where each word inside it starts, so every word gets a note of its own."""
    starts = sorted(float(w["start"]) for line in lines for w in line if w.get("word", "").strip())
    out = []
    for t, d, p in notes:
        cuts = [s for s in starts if t + MIN_NOTE < s < t + d - MIN_NOTE]
        edges = [t] + cuts + [t + d]
        for a, b in zip(edges, edges[1:]):
            out.append([a, b - a, p])
    return out


def phrases_with_lyrics(notes, lines):
    notes = split_at_words(notes, lines)
    phrases = []
    used = set()
    for line in lines:
        words = [w for w in line if w.get("word", "").strip()]
        if not words:
            continue
        out = []
        for wi, w in enumerate(words):
            ws, we = float(w["start"]), float(w["end"])
            next_start = float(words[wi + 1]["start"]) if wi + 1 < len(words) else we + WORD_SLOP
            inside = [k for k, n in enumerate(notes)
                      if k not in used and ws - WORD_SLOP <= n[0] < max(we, min(next_start, we + WORD_SLOP))]
            text = w["word"].strip()
            if not inside:
                out.append({"t": round(ws, 4), "d": round(max(0.12, we - ws), 4), "p": 0, "w": text, "talk": 1})
                continue
            for j, k in enumerate(inside):
                used.add(k)
                n = notes[k]
                out.append({"t": round(n[0], 4), "d": round(n[1], 4), "p": n[2], "w": text if j == 0 else "-"})
        out.sort(key=lambda n: n["t"])
        phrases.append({"t": out[0]["t"], "e": round(max(n["t"] + n["d"] for n in out), 4), "notes": out,
                        "text": " ".join(w["word"].strip() for w in words)})
    return phrases, len(notes) - len(used)


FOLD = 9


def fold_octaves(phrases):
    """A phrase whose middle sits more than FOLD semitones from the song's moves by octaves toward it,
    then each of its notes more than FOLD from the phrase's middle does. Returns the notes moved."""
    sung = [n["p"] for p in phrases for n in p["notes"] if not n.get("talk")]
    if not sung:
        return 0
    song_mid = float(np.median(sung))
    moved = 0
    for phrase in phrases:
        pitched = [n for n in phrase["notes"] if not n.get("talk")]
        if not pitched:
            continue
        mid = float(np.median([n["p"] for n in pitched]))
        shift = 0
        while mid + shift - song_mid > FOLD:
            shift -= 12
        while song_mid - (mid + shift) > FOLD:
            shift += 12
        mid += shift
        for n in pitched:
            p = n["p"] + shift
            while p - mid > FOLD:
                p -= 12
            while mid - p > FOLD:
                p += 12
            if p != n["p"]:
                moved += 1
            n["p"] = int(p)
    return moved


def phrases_without_lyrics(notes):
    phrases = []
    current = []
    for n in notes:
        if current and n[0] - (current[-1][0] + current[-1][1]) > PHRASE_GAP:
            phrases.append(current)
            current = []
        current.append(n)
    if current:
        phrases.append(current)
    return [{"t": round(p[0][0], 4), "e": round(p[-1][0] + p[-1][1], 4), "text": "",
             "notes": [{"t": round(n[0], 4), "d": round(n[1], 4), "p": n[2], "w": ""} for n in p]} for p in phrases]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("song_id")
    source = ap.add_mutually_exclusive_group(required=True)
    source.add_argument("--stems")
    source.add_argument("--audio")
    ap.add_argument("--lyrics")
    ap.add_argument("--work", default=os.path.join(tempfile.gettempdir(), "synth_highway_vocals"))
    args = ap.parse_args()
    os.makedirs(args.work, exist_ok=True)

    chart_path = os.path.join(GAME, "data", "songs", args.song_id + ".json")
    if not os.path.exists(chart_path):
        sys.exit("no such song: " + chart_path)
    song = json.load(open(chart_path, encoding="utf-8"))

    stems = stems_from(args, args.work)
    vocals = load(os.path.join(stems, "vocals.wav"))
    band = None
    for name in ("drums", "bass", "other", "guitar", "piano"):
        path = os.path.join(stems, name + ".wav")
        if os.path.exists(path):
            part = load(path)[: len(vocals)]
            band = part if band is None else band[: len(part)] + part[: len(band)]
    songs_dir = os.path.join(GAME, "assets", "songs", args.song_id)
    write_ogg(os.path.join(songs_dir, "sing_backing.ogg"), band)
    write_ogg(os.path.join(songs_dir, "sing_vocal.ogg"), vocals)
    print("audio: %.1f s (the game's chart says %.2f s)" % (len(vocals) / RATE, float(song.get("duration", 0))))

    times, midi = pitch_track(vocals)
    notes = cut_notes(times, midi)
    if args.lyrics:
        lines = json.load(open(args.lyrics, encoding="utf-8"))
        phrases, dropped = phrases_with_lyrics(notes, lines)
    else:
        phrases, dropped = phrases_without_lyrics(notes), 0
    folded = fold_octaves(phrases)

    sung = [n for p in phrases for n in p["notes"] if not n.get("talk")]
    talk = [n for p in phrases for n in p["notes"] if n.get("talk")]
    pitches = [n["p"] for n in sung]
    chart = {
        "id": args.song_id,
        "title": song.get("title", args.song_id),
        "version": 1,
        "duration": round(len(vocals) / RATE, 3),
        "bpm": float(song.get("bpm", 0.0)),
        "beat_offset": float(song.get("beat_offset", 0.0)),
        "backing": "res://assets/songs/%s/sing_backing.ogg" % args.song_id,
        "vocal": "res://assets/songs/%s/sing_vocal.ogg" % args.song_id,
        "range": [min(pitches), max(pitches)] if pitches else [57, 72],
        "lyrics": bool(args.lyrics),
        "phrases": phrases,
    }
    out = os.path.join(GAME, "data", "vocals", args.song_id + ".json")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(chart, f, ensure_ascii=False, indent=1)
    print("chart: %s" % out)
    print("  %d phrases, %d sung notes (%d folded by octaves), %d spoken, %d pitched notes outside the words dropped; "
          "range %s-%s" % (len(phrases), len(sung), folded, len(talk), dropped,
             librosa.midi_to_note(chart["range"][0], unicode=False),
             librosa.midi_to_note(chart["range"][1], unicode=False)))


if __name__ == "__main__":
    main()
