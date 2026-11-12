# dart_ffmpeg

A **pure-Dart media toolkit** for the FFmpeg-equivalent operations that are
practical without native code — **no FFmpeg, no process-spawning**.

It does the things people usually reach for FFmpeg to do, in pure Dart:
**probe**, **transmux/remux**, **container mux/demux**, **pixel/audio
conversion**, and **lossless audio coding**.

## What works today

**69 tests green**, `dart analyze` clean.

### `probe()` — an `ffprobe`-style inspector (8 formats)

```dart
import 'package:dart_ffmpeg/dart_ffmpeg.dart';

final result = probe(bytes); // or probeFile('movie.mp4')
print(probeJson(result));    // { "format": "mp4", "streams": [ ... ] }
```

Detects WAV, MP4/MOV, MPEG-TS, Matroska/WebM, Ogg/Opus, FLAC, raw ADTS (`.aac`)
and raw Annex-B (`.h264`) and reports container, streams, codecs, duration,
resolution and sample rate.

### Transmux (`ffmpeg -c copy`) — no re-encode

```dart
final ts  = transmux(mp4Bytes, to: 'ts');   // MP4 → MPEG-TS
final mp4 = transmux(webmBytes, to: 'mp4');  // WebM(VP9/Opus) → MP4
transmuxFile('in.mp4', 'out.webm');          // infer formats from extensions
```

Remuxes freely among **MP4 ⇄ TS ⇄ WebM ⇄ Ogg ⇄ `.aac` ⇄ `.h264`**, doing the
required elementary-stream reframing (H.264 Annex-B ⇄ AVCC, AAC ADTS ⇄ ASC)
via a container-neutral `MediaFile` model.

### Containers (demux **and** mux)

| Format | Read | Write | Notes |
|---|---|---|---|
| WAV (RIFF) | ✅ | ✅ | PCM 8/16/24/32-bit + IEEE float |
| MP4/MOV | ✅ | ✅ | progressive; H.264/HEVC/VP9/AV1 + AAC/Opus |
| MPEG-TS | ✅ | ✅ | PAT/PMT/PES/PCR; H.264 + AAC |
| Matroska/WebM | ✅ | ✅ | SimpleBlock; VP8/VP9/H.264 + Opus/AAC |
| Ogg | ✅ | ✅ | Opus |
| raw ADTS (`.aac`) | ✅ | ✅ | elementary stream |
| raw Annex-B (`.h264`) | ✅ | ✅ | elementary stream |

### Conversion (a focused `swscale` / `swresample` subset)

- Pixel: `rgbaToI420`, `i420ToRgba`, `nv12ToI420`, `i420ToNv12`.
- Audio: `resampleLinear`, `mixChannels`, `s16ToF32`/`f32ToS16`,
  `interleavedToPlanar`/`planarToInterleaved`.

### Codecs (pure Dart)

- **FLAC** — full decoder (CONSTANT/VERBATIM/FIXED/LPC, Rice, stereo
  decorrelation) and a FIXED-predictor encoder; **bit-exact lossless**.
- **AAC-LC decode** — the MDCT/IMDCT + windowing DSP core is in place
  (`codec/mdct`); the bitstream/Huffman layer is next (see [PLAN.md](PLAN.md)).

### Low-level building blocks (exported)

`ByteReader`/`ByteWriter`, `BitReader`/`BitWriter`, ISO-BMFF box iteration,
EBML primitives, H.264 NALU helpers, AAC ADTS helpers, MDCT/IMDCT + windows.

## What it deliberately does **not** do

Real-time **video codecs** (H.264/H.265, VP8/VP9, AV1) are not viable in pure
Dart (tens of thousands of lines each, no SIMD/assembly → ~10–100× slower), so
they are reached through a **pluggable native codec seam** instead of being
reimplemented. Also out of scope: network protocols (RTMP/RTSP/HLS-fetch), the
full `libavfilter` graph, and hardware acceleration.

Target: Dart VM / Flutter (not web — the container layer uses 64-bit integer
math). See [PLAN.md](PLAN.md) for the roadmap and [CHANGELOG.md](CHANGELOG.md)
for the increment history.

## Develop

```powershell
cd dart-ffmpeg
dart pub get
dart analyze
dart test
```

## License

Apache-2.0.
