# CompactStems model card

| | |
|---|---|
| Task | Separate stereo music into vocals, drums, bass and other |
| Format | Core ML (ML Program), macOS 15, iOS 18 or later |
| Size | 8,962,547 bytes |
| Weights | 12.84 M |
| Compute | 17.5 GMAC per second of audio |
| License | MIT, with the notices in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) |

## How it was made

1. **Start:** the published SC-Former Small (20.0 M weights), in the version trained on MUSDB18-HQ and MoisesDB.
2. **Shrink:** units inside the layers were removed. The remaining ones were refitted by least squares on
   the signals that real songs produce, which left 12.84 M weights.
3. **Distill:** 1,700 training steps towards the output of SubRoformer (Perceptual), the only teacher.
4. **Quantize:** attention and linear weights to 4 bits, convolutions to 6 bits.

The model predicts masks for vocals, drums and bass. "Other" is what remains of the mix.

## Training data

- **The starting weights** were trained by their author on MUSDB18-HQ (for academic use) and MoisesDB
  (CC BY-NC-SA 4.0).
- **The teacher** was trained by its authors on MUSDB18-HQ and undisclosed internal tracks.
- **The distillation** used a private set of songs, which is not distributed.

The authors of both models released their weights under MIT. Whether the terms of the datasets reach
models trained on them is not settled, and this project makes no claim about it. If that matters for
your use, especially commercial use, get your own advice.

## Evaluation

There are no MUSDB18-HQ results. The figures below are SDR in dB **against the teacher's output**, not
against true stems. They show how closely the model imitates SubRoformer, not how well it separates.

Median over five songs that were used neither for training nor for selection:

| Vocals | Drums | Bass | Other | Mean |
|---:|---:|---:|---:|---:|
| 15.8 | 15.9 | 14.2 | 11.9 | 14.5 |

## Speed

M5 Pro, measured with a pre-release build of the same runtime. A new process each time, including model load and writing four WAV files. Medians of the runs
in which other work left the GPU almost idle:

| Song length | Time |
|---:|---:|
| 2:41 | 1.51 s |
| 3:06 | 1.73 s |
| 4:09 | 2.19 s |

The times grow several-fold when other programs keep the GPU busy.

On an iPhone 18 Pro Max, the 2:41 song took 2.5–2.8 s with the model loaded, plus 0.35 s to load it.

On the Mac, peak resident memory was 204–210 MB. The total footprint that macOS reports, which also counts GPU
memory, peaked at 670–720 MB. On the iPhone it peaked at 675 MB.

## Limits

- 44.1 kHz stereo only.
- Four fixed stems. Guitars, keys, strings and everything else share "other".
- The model needs context: the first half second after a cut is separated less well, and windows that
  are mostly silence separate badly. The library handles this for whole songs.
- The set of songs used for tuning was small, so some styles are covered poorly.
