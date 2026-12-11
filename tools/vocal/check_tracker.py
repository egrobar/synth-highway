"""Checks the game's PitchTracker (game/scripts/vocal/pitch_tracker.gd) on a real vocal stem.

Runs the stem through the tracker in Godot (game/tests/pitch_file.gd, fed the way the microphone
feeds it) and compares every estimate with librosa's pyin on the same audio, the careful offline
tracker the song pipeline already trusts (pipeline/refine_melody.py).

With --bleed STEM [STEM ...] it also mixes the band back under the voice at a few levels, a rough
stand-in for the band leaking from speakers into a microphone, to see how much bleed the tracker
can sing through.

Usage:
  python tools/vocal/check_tracker.py VOCALS.wav [--bleed drums.wav bass.wav other.wav]
         [--godot PATH] [--seconds N] [--work DIR]

Prints, per mix: how often each tracker calls a frame sung, how often they agree on that, and of
the frames both call sung, the share within 50 cents (exact octave and octave-free) and the median
error.
"""

import argparse
import os
import subprocess
import sys
import tempfile

import librosa
import numpy as np
import soundfile as sf

RATE = 44100
HERE = os.path.dirname(os.path.abspath(__file__))
GAME = os.path.normpath(os.path.join(HERE, "..", "..", "game"))


def load_mono(path, seconds):
    audio, rate = sf.read(path, dtype="float32", always_2d=True)
    audio = audio.mean(axis=1)
    if rate != RATE:
        audio = librosa.resample(audio, orig_sr=rate, target_sr=RATE)
    if seconds:
        audio = audio[: int(seconds * RATE)]
    return audio.astype(np.float32)


def run_tracker(godot, audio, work, name):
    raw = os.path.join(work, name + ".f32")
    csv = os.path.join(work, name + ".csv")
    audio.astype("<f4").tofile(raw)
    result = subprocess.run(
        [godot, "--headless", "--path", GAME, "-s", "res://tests/pitch_file.gd", "--",
         "--raw=" + raw, "--rate=%d" % RATE, "--out=" + csv],
        capture_output=True, text=True)
    for line in result.stdout.splitlines():
        if line.startswith("PITCH_FILE"):
            print("   ", line)
    if result.returncode != 0:
        sys.exit("tracker failed:\n" + result.stdout + result.stderr)
    data = np.genfromtxt(csv, delimiter=",", names=True)
    return data["t"], data["midi"], data["voiced"].astype(bool)


def run_pyin(audio, work, name):
    cache = os.path.join(work, name + ".pyin.npz")
    if os.path.exists(cache):
        z = np.load(cache)
        return z["t"], z["midi"], z["voiced"]
    sr = 22050
    y = librosa.resample(audio, orig_sr=RATE, target_sr=sr)
    hop = 256
    f0, voiced, _ = librosa.pyin(y, fmin=65.0, fmax=1050.0, sr=sr, frame_length=2048, hop_length=hop)
    t = librosa.times_like(f0, sr=sr, hop_length=hop)
    midi = np.where(voiced, librosa.hz_to_midi(np.nan_to_num(f0, nan=1.0)), -1.0)
    np.savez(cache, t=t, midi=midi, voiced=voiced)
    return t, midi, voiced


def compare(label, tracker, reference):
    tt, tm, tv = tracker
    rt, rm, rv = reference
    # The reference at each tracker time (nearest frame).
    idx = np.clip(np.searchsorted(rt, tt), 0, len(rt) - 1)
    rv_at, rm_at = rv[idx], rm[idx]
    both = tv & rv_at
    err = tm[both] - rm_at[both]
    free = (err + 6.0) % 12.0 - 6.0
    agree = np.mean(tv == rv_at)
    print("  %-22s sung: tracker %4.1f%%  pyin %4.1f%%   agree on sung/not %4.1f%%   "
          "both sung %5d frames: within 50 c %4.1f%% (octave-free %4.1f%%), median |err| %4.1f c"
          % (label, 100 * tv.mean(), 100 * rv_at.mean(), 100 * agree, both.sum(),
             100 * np.mean(np.abs(err) < 0.5), 100 * np.mean(np.abs(free) < 0.5),
             100 * np.median(np.abs(free)) if both.any() else float("nan")))
    if both.any():
        octave = np.mean((np.abs(np.abs(err) - 12.0) < 0.5))
        print("  %-22s octave errors (exactly 12 semitones off): %.1f%%" % ("", 100 * octave))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("vocals")
    ap.add_argument("--bleed", nargs="*", default=[])
    ap.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    ap.add_argument("--seconds", type=float, default=0.0)
    ap.add_argument("--work", default=os.path.join(tempfile.gettempdir(), "synth_highway_tracker"))
    args = ap.parse_args()
    os.makedirs(args.work, exist_ok=True)

    vocals = load_mono(args.vocals, args.seconds)
    print("vocal stem: %.1f s" % (len(vocals) / RATE))
    reference = run_pyin(vocals, args.work, "vocals")
    print("clean vocal:")
    compare("clean", run_tracker(args.godot, vocals, args.work, "clean"), reference)
    if args.bleed:
        band = sum(load_mono(p, args.seconds)[: len(vocals)] for p in args.bleed)
        voice_rms = np.sqrt(np.mean(vocals[np.abs(vocals) > 1e-3] ** 2))
        band_rms = np.sqrt(np.mean(band ** 2))
        for db in (-20, -12, -6, 0):
            gain = voice_rms / band_rms * 10 ** (db / 20.0)
            mix = vocals + gain * band
            peak = np.max(np.abs(mix))
            if peak > 0.99:
                mix = mix * (0.99 / peak)
            label = "band %+d dB vs voice" % db
            print(label + ":")
            compare(label, run_tracker(args.godot, mix.astype(np.float32), args.work, "bleed%d" % -db), reference)


if __name__ == "__main__":
    main()
