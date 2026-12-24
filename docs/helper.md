# The resident helper

```sh
compact-stemsd MODEL ROOT_DIRECTORY
```

The helper loads the model once, then reads one JSON object per line from standard input and writes one
JSON reply per line to standard output. It exits when standard input closes, and cancels a song in progress.

After loading it writes `{"id":0,"ok":true}`. Use positive ids for your own requests.

## Requests

| Field | Meaning |
|---|---|
| `id` | integer, returned in the reply |
| `operation` | `separate` or `window` |
| `source` | input file |
| `directory` | existing output directory |
| `name` | prefix of the output files: letters, digits, `_` and `-` |

`source` and `directory` must be inside the root directory. Existing files are never overwritten.

### `separate`

Input: a 44.1 kHz stereo audio file. Output: four 16-bit WAV files.

```json
{"id":1,"operation":"separate","source":"/work/song.wav","directory":"/work","name":"song"}
{"id":1,"ok":true,"files":{"vocals":"/work/song-vocals.wav","drums":"/work/song-drums.wav","bass":"/work/song-bass.wav","other":"/work/song-other.wav"}}
```

### `window`

Input: 264,600 frames (6 s) of raw interleaved stereo little-endian Float32. Output: one raw file with the
middle 220,500 frames (5 s) of vocals, drums, bass and other, one after the other, in the same sample format.

```json
{"id":2,"operation":"window","source":"/work/cue.f32le","directory":"/work","name":"cue"}
{"id":2,"ok":true,"files":{"pcm":"/work/cue-stems.f32le"}}
```

Fill the extra half second on each side with the real neighbouring audio. Use silence only beyond the ends
of the song.

## Errors

A failed request returns `{"id":…,"ok":false,"error":"…"}`. A line that cannot be parsed returns id `-1`.

## Order and priority

A window is answered before waiting songs, and between the windows of a song in progress. Replies can
therefore arrive out of order.

The helper runs at background priority during a song and at normal priority for a window. Do not start it
with background as its upper limit (`taskpolicy -c`, `Process.qualityOfService`), because it could not leave it.
When every core is busy, the client can lift it just before it sends a window:
`setpriority(PRIO_DARWIN_PROCESS, pid, 0)`.
