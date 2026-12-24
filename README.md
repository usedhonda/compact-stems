# compact-stems

Four-stem music separation for Mac and iPhone, with a 9 MB model.

It splits a song into **vocals, drums, bass and other**. Everything runs locally on the GPU
through Core ML. There is no Python at runtime.

| | |
|---|---|
| Model size | 8.96 MB (12.84 M weights, 4-bit and 6-bit) |
| Mac | Apple silicon, macOS 15 or later: command line, resident helper and Swift library |
| iPhone | iOS 18 or later: Swift library |
| To build | Xcode with Swift 6 (built with 6.4) |

**[Listen to a sample](sample/README.md)**: a short excerpt of a song and its four stems.

## Results

The same 2:41 song, separated into four WAV files:

| | MacBook Pro, M5 Pro | iPhone 18 Pro Max |
|---|---:|---:|
| Time, including model load | **1.5 s** | **2.9 s** |
| Peak memory footprint, including the GPU | 697 MB | 675 MB |

- **Mac:** the time is for an otherwise idle GPU. With other programs using the GPU it took 2.5–3.8 s.
- **iPhone:** loading takes 0.35 s. After that, the first 5 seconds of all four stems are ready in 0.1 s and the
  whole song in 2.5–2.8 s. That held for ten runs over two launches, with no thermal warning from iOS.
- **Same sound:** the iPhone's stems differ from the Mac's by 60–69 dB below the signal.
- **First launch:** the system prepares the model once, which took 9 s on the iPhone and 11 s on an M6 Mac.

All tests ran on version 27 of macOS and iOS. Older systems, iPads and iPhones with less memory have not been tested.

## Install

```sh
git clone https://github.com/usedhonda/compact-stems.git
cd compact-stems
scripts/download-model.sh
swift build -c release
```

## Use

```sh
.build/release/compact-stems song.wav stems/
```

This writes `song-vocals.wav`, `song-drums.wav`, `song-bass.wav` and `song-other.wav` as 16-bit WAV.
Existing files are never overwritten. The first run takes
longer while macOS prepares the model.

The input must be 44.1 kHz stereo. Convert anything else first:

```sh
ffmpeg -i song.m4a -ar 44100 -ac 2 song.wav
```

`--background` lowers the process to background priority once the first seconds are written.
`--model PATH` uses a model from another place.

### In an app

- **Swift, on Mac or iPhone:** add this package, put the model in your app and use
  `StemSeparator` from the `CompactStems` library.
  `separateFile` handles a whole song. `separateWindow` returns 5 seconds of all four stems.
- **Any language:** run `compact-stemsd`, a resident process that keeps the model loaded and answers
  JSON lines. Short windows overtake a song in progress. See [docs/helper.md](docs/helper.md).

## Quality

The model was tuned to imitate a much larger separator, SubRoformer. It has **not** been scored on
MUSDB18-HQ, so do not compare the figures in the [model card](MODEL_CARD.md) with published
benchmarks. Expect some bleed between stems; larger models are the better choice when quality
matters more than size and speed.

## Test

```sh
tests/smoke.py
```

## License

The code and the model are released under the [MIT License](LICENSE). The audio in [`sample/`](sample/README.md) is not:
it is for listening only. The model is derived from
SC-Former Small and distilled from SubRoformer, both MIT; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Both were trained on datasets with academic or non-commercial terms. Read
[Training data](MODEL_CARD.md#training-data) before you use the model commercially.
