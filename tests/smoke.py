#!/usr/bin/env python3
"""End-to-end check on synthetic audio. Needs a release build and the model; standard library only."""
import array
import json
import math
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import wave

ROOT = Path(__file__).resolve().parent.parent
MODEL = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "model/CompactStems.mlmodelc")
BUILD = Path(subprocess.run(["swift", "build", "-c", "release", "--show-bin-path"], cwd=ROOT, check=True,
                            capture_output=True, text=True).stdout.strip())
STEMS = ("vocals", "drums", "bass", "other")
WINDOW, RESULT = 264600, 220500


def song(frames):
    """A bass note, a held chord and noise hits, as interleaved floats."""
    noise = random.Random(1)
    out = array.array("f")
    for i in range(frames):
        t = i / 44100
        hit = math.exp(-30 * (t % .5)) * noise.uniform(-.3, .3)
        low = .2 * math.sin(2 * math.pi * 55 * t)
        chord = sum(.05 * math.sin(2 * math.pi * f * t) for f in (440, 554.4, 659.3))
        out.extend((low + hit + chord, low + hit + .5 * chord))
    return out


def write(path, samples, rate=44100, channels=2):
    with wave.open(str(path), "wb") as f:
        f.setnchannels(channels), f.setsampwidth(2), f.setframerate(rate)
        f.writeframes(array.array("h", (round(max(-1, min(1, s)) * 32767) for s in samples)).tobytes())


def read(path):
    with wave.open(str(path)) as f:
        assert (f.getframerate(), f.getnchannels(), f.getsampwidth()) == (44100, 2, 2), path
        return array.array("h", f.readframes(f.getnframes()))


def rms(samples):
    return math.sqrt(sum(s * s for s in samples) / max(1, len(samples)))


def cli(*args):
    return subprocess.run([BUILD / "compact-stems", "--model", MODEL, *args], capture_output=True, text=True)


def check_file(folder, name, mix):
    parts = [read(folder / f"{name}-{s}.wav") for s in STEMS]
    assert all(len(p) == len(mix) for p in parts), "stem length differs from the input"
    left_over = [sum(v) - m for *v, m in zip(*parts, mix)]
    assert rms(left_over) < .01 * rms(mix), "the stems do not add up to the mix"


def main():
    with tempfile.TemporaryDirectory() as temp:
        temp = Path(temp).resolve()
        samples = song(12 * 44100 + 123)
        write(temp / "mix.wav", samples)
        mix = read(temp / "mix.wav")

        done = cli(temp / "mix.wav", temp / "out")
        assert done.returncode == 0, done.stderr
        check_file(temp / "out", "mix", mix)
        assert cli(temp / "mix.wav", temp / "out").returncode == 1, "overwrote existing stems"
        check_file(temp / "out", "mix", mix)

        write(temp / "short.wav", samples[:2 * 1000])
        assert cli(temp / "short.wav", temp / "out").returncode == 0
        check_file(temp / "out", "short", read(temp / "short.wav"))

        write(temp / "mono.wav", samples[:1000], 48000, 1)
        bad = cli(temp / "mono.wav", temp / "out")
        assert bad.returncode == 1 and "44.1 kHz stereo" in bad.stderr
        assert not list((temp / "out").glob("mono-*"))
        (temp / "text.wav").write_text("not audio")
        for name in ("text.wav", "missing.wav"):
            bad = cli(temp / name, temp / "out")
            assert bad.returncode == 1 and "Cannot read" in bad.stderr, bad.stderr
        print("command line: ok")

        (temp / "window.f32le").write_bytes(samples[:2 * WINDOW].tobytes())
        helper = subprocess.Popen([BUILD / "compact-stemsd", MODEL, temp], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, text=True)
        answer = lambda: json.loads(helper.stdout.readline())

        def ask(id, operation, source, name, directory=temp):
            helper.stdin.write(json.dumps(dict(id=id, operation=operation, source=str(source), name=name,
                                               directory=str(directory))) + "\n")
            helper.stdin.flush()

        assert answer() == {"id": 0, "ok": True}
        ask(1, "separate", temp / "mix.wav", "song")
        ask(2, "window", temp / "window.f32le", "w")
        replies = {r["id"]: r for r in (answer(), answer())}
        assert replies[1]["ok"] and replies[2]["ok"], replies
        check_file(temp, "song", mix)
        pcm = array.array("f", Path(replies[2]["files"]["pcm"]).read_bytes())
        assert len(pcm) == 4 * 2 * RESULT and all(map(math.isfinite, pcm))
        ask(3, "separate", "/etc/hosts", "outside")
        assert not answer()["ok"], "read a file outside the root"
        ask(4, "window", temp / "window.f32le", "../w")
        assert not answer()["ok"], "accepted a name with a path"
        helper.stdin.write("nonsense\n")
        helper.stdin.close()
        assert answer()["id"] == -1
        assert helper.wait(20) == 0
        print("helper: ok")


main()
