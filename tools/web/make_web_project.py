"""Makes the web copy of the game that WASD Engine releases: build/web_project/.

WASD Engine takes a release of at most 512 MB zipped (found 2026-11-12), and the full game's web
build is ~940 MB, nearly all of it song audio: two stereo Ogg Vorbis stems a song at ~200 kbps
(import_song.write_stem's compression 0.3), and the authored songs' stems as WAV. This copies
game/ to build/web_project/ with every song stem re-encoded as Ogg Vorbis at compression LEVEL
(including the authored songs' WAVs, with their charts pointed at the .ogg), keeping the 92-song
release within the size limit. game/ is untouched and keeps its full-quality audio.

A re-run copies what changed in game/ and re-encodes only the stems whose source is newer than
their web copy, or all stems when the padding or compression level changes; the copy's own
.godot import cache and .wasdengine folder are kept. Release from
build/web_project/ every time, never from game/ (game/ is too big to release).

Every web stem also starts with AUDIO_PAD seconds of silence, and every chart in the copy says so
("audio_pad"), so SongClock starts the stems during a drive's lead-in rather than at its end. In a
browser Godot copies a stem's whole decoded buffer each time it starts one (44-185 ms for a song's two
stems), and at song time 0 that froze the road as the first notes came (2026-12-07, after v16); now it
happens in the first frame after PlaySession's hold, with the road at rest.

It also writes the copy's .wasdengine/credits.json, the "made with" list a release puts on the game's
WASD Engine page (CREDIT_TOOLS, CREDIT_MODELS below).

Usage: .venv-pipeline/bin/python tools/web/make_web_project.py
Then:  WASD Engine's wasd_release_game with project = <repo>/build/web_project, model = "Claude Opus 5.5"
"""
from __future__ import annotations

import fnmatch
import json
import os
import pathlib
import shutil
from concurrent.futures import ProcessPoolExecutor

import numpy as np
import soundfile as sf

ROOT = pathlib.Path(__file__).resolve().parents[2]
GAME = ROOT / "game"
OUT = ROOT / "build/web_project"
# libsndfile's Vorbis compression level: 0.3 (the game's) is about quality 7, 0.8 about quality 2.
# The 92-song release needs this small reduction to stay below WASD's archive limit.
LEVEL = 0.8
STEMS = ("lead", "backing")
# Silence before song time 0 in every web stem: PlaySession.LEAD_IN, so a drive's audio starts as its
# lead-in does. Changing it re-encodes every stem (PAD_MARK).
AUDIO_PAD = 3.0
PAD_MARK = OUT / "assets/songs/.audio_pad"
COMPRESSION_MARK = OUT / "assets/songs/.compression_level"
WORKERS = 3  # this Mac runs one heavy job at a time; three encoders stay well under a GB

# What the game's WASD Engine page credits. WASD Engine only records a tool when one of its own MCP tools
# works on the project, and this game's assets come from the repo's scripts (tools/build_assets.sh), so
# the first two releases credited Godot alone. Blender builds the region props (tools/themes/*/props.py),
# GIMP paints the textures and UI art (tools/gimp/, tools/themes/*/textures.py), and SuperCollider renders
# the authored songs, ambience and sound effects (tools/song/, tools/themes/*/*.scd). A release keeps only
# the tool ids WASD Engine knows: godot, blender, gimp, supercollider, elevenlabs, nano-banana, polyhaven.
CREDIT_TOOLS = ("godot", "blender", "gimp", "supercollider")
# The AI models: Claude wrote the game, Suno made the station songs, and Demucs (htdemucs) split their
# mixes into the stems the charts are built from (tools/importer/demucs_stems.py). A release keeps the last six.
CREDIT_MODELS = ("Claude Opus 5.5", "Suno", "Demucs")


# What the sync leaves alone on both sides, by path from the project: the copy's own caches and release
# link, and every song's audio, which includes Sing mode's sing_*.ogg (too big to release, and not needed
# to sing over a drive: VocalChart.available).
KEEP_OUT = (".godot/*", ".wasdengine/*", "assets/songs/*/*.ogg", "assets/songs/*/*.wav", "assets/songs/*/*.import",
            "assets/songs/.audio_pad", "assets/songs/.compression_level", "*.part")


def files_to_sync(root: pathlib.Path) -> dict[str, pathlib.Path]:
    found = {}
    for folder, _, names in os.walk(root):
        for name in names:
            path = pathlib.Path(folder, name)
            rel = path.relative_to(root).as_posix()
            if not any(fnmatch.fnmatchcase(rel, pattern) for pattern in KEEP_OUT):
                found[rel] = path
    return found


def sync() -> None:
    """game/ -> build/web_project/, except the song stems (encoded below) and their .import files
    (the copy's own Godot writes those: a WAV song's stem is an .ogg here, with no source to copy).
    Done here rather than by rsync, which Windows lacks."""
    OUT.mkdir(parents=True, exist_ok=True)
    here, there = files_to_sync(GAME), files_to_sync(OUT)
    for rel in there.keys() - here.keys():
        there[rel].unlink()
    for rel, src in here.items():
        new, old = src.stat(), there[rel].stat() if rel in there else None
        if old is None or old.st_size != new.st_size or abs(old.st_mtime - new.st_mtime) > 1:
            dst = OUT / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)
    # The stems aren't synced, so a song removed from the game would keep its own here. Its chart tells:
    # a computer can hold the web stems without the full-quality ones they were made from.
    keep = {p.stem for p in (GAME / "data/songs").glob("*.json")}
    (OUT / "assets/songs").mkdir(parents=True, exist_ok=True)
    for song in (OUT / "assets/songs").iterdir():
        if song.is_dir() and song.name not in keep:
            shutil.rmtree(song)


def encode(src: pathlib.Path, dst: pathlib.Path) -> str:
    audio, rate = sf.read(str(src), dtype="float32", always_2d=True)
    audio = np.concatenate([np.zeros((int(round(AUDIO_PAD * rate)), audio.shape[1]), dtype=np.float32), audio])
    dst.parent.mkdir(parents=True, exist_ok=True)
    part = dst.with_name(dst.name + ".part")  # Godot doesn't import a .part, if a run dies midway
    with sf.SoundFile(str(part), "w", rate, audio.shape[1], format="OGG", subtype="VORBIS",
                      compression_level=LEVEL) as f:
        # Small blocks: libsndfile's Vorbis encoder crashed on one big write (import_song.write_stem).
        for i in range(0, len(audio), 65536):
            f.write(audio[i:i + 65536])
    part.replace(dst)
    return f"{dst.parent.name}/{dst.name}"


def stale_stems() -> list[tuple[pathlib.Path, pathlib.Path]]:
    padded = PAD_MARK.exists() and PAD_MARK.read_text().strip() == str(AUDIO_PAD)
    compressed = COMPRESSION_MARK.exists() and COMPRESSION_MARK.read_text().strip() == str(LEVEL)
    jobs = []
    for song in sorted(p for p in (GAME / "assets/songs").iterdir() if p.is_dir()):
        for stem in STEMS:
            src = next((song / f"{stem}{ext}" for ext in (".ogg", ".wav") if (song / f"{stem}{ext}").exists()), None)
            if src is None:
                continue
            dst = OUT / "assets/songs" / song.name / f"{stem}.ogg"
            if not padded or not compressed or not dst.exists() or dst.stat().st_mtime < src.stat().st_mtime:
                jobs.append((src, dst))
    return jobs


def point_charts_at_ogg() -> int:
    """The authored songs' charts name lead.wav / backing.wav; here those stems are .ogg."""
    changed = 0
    for path in (OUT / "data/songs").glob("*.json"):
        text = path.read_text(encoding="utf-8")
        new = text.replace('/lead.wav"', '/lead.ogg"').replace('/backing.wav"', '/backing.ogg"')
        if new != text:
            path.write_text(new, encoding="utf-8")
            changed += 1
    return changed


def mark_charts_padded() -> int:
    """Every chart in the copy names its stems' silence (Chart.audio_pad), which the sync just reset."""
    changed = 0
    for path in (OUT / "data/songs").glob("*.json"):
        chart = json.loads(path.read_text(encoding="utf-8"))
        if chart.get("audio_pad") != AUDIO_PAD:
            chart["audio_pad"] = AUDIO_PAD
            path.write_text(json.dumps(chart, separators=(",", ":")), encoding="utf-8")
            changed += 1
    return changed


def credit() -> list[str]:
    """Adds CREDIT_TOOLS and CREDIT_MODELS to the copy's credits file, keeping what WASD Engine recorded there
    itself (its tools' calls, and the model a release names). The sync never touches .wasdengine/."""
    path = OUT / ".wasdengine/credits.json"
    try:
        current = json.loads(path.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError):
        current = {}
    models = [m for m in current.get("models", []) if isinstance(m, dict)]
    for name in CREDIT_MODELS:
        if not any(str(m.get("name", "")).lower() == name.lower() for m in models):
            models.append({"name": name})
    tools = [t for t in current.get("tools", []) if isinstance(t, str)]
    tools += [t for t in CREDIT_TOOLS if t not in tools]
    path.parent.mkdir(parents=True, exist_ok=True)
    # Format 1 is the only one WASD Engine reads; a file in any other format credits nothing.
    path.write_text(json.dumps({"format": 1, "models": models[-6:], "tools": tools}, indent=2) + "\n")
    return [str(m.get("name", "WASD Engine's built-in AI")) for m in models[-6:]] + tools


def main() -> None:
    sync()
    print("credits: " + ", ".join(credit()), flush=True)
    jobs = stale_stems()
    print(f"encoding {len(jobs)} stems at compression {LEVEL}", flush=True)
    with ProcessPoolExecutor(WORKERS) as pool:
        for i, name in enumerate(pool.map(encode, *zip(*jobs)) if jobs else [], 1):
            print(f"  {i}/{len(jobs)} {name}", flush=True)
    PAD_MARK.parent.mkdir(parents=True, exist_ok=True)
    PAD_MARK.write_text(str(AUDIO_PAD))
    COMPRESSION_MARK.write_text(str(LEVEL))
    charts = point_charts_at_ogg()
    padded = mark_charts_padded()
    print(f"{padded} charts marked with {AUDIO_PAD} s of leading silence")
    size = sum(f.stat().st_size for f in (OUT / "assets/songs").rglob("*.ogg"))
    print(f"DONE: {len(jobs)} stems encoded, {charts} charts pointed at .ogg, "
          f"song audio {size / 1e6:.0f} MB in {OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
