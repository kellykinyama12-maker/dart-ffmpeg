# dart_ffmpeg — plan

Status: **proposal** · A standalone, pure-Dart media toolkit covering the
FFmpeg-equivalent operations that are practical without native code. Ground-up
package: it owns its container, conversion, probe, transmux and audio-codec
layers. Video codecs are reached through a **pluggable native seam**, never
reimplemented in Dart. **No FFmpeg.**

---

## 1. Goal & philosophy

Reproduce the *useful* half of FFmpeg — **probe, remux/transmux, container
read/write, audio (de)coding, and pixel/audio conversion** — as a clean,
self-contained Dart library. Keep the compute-heavy video codecs behind a thin,
swappable backend interface so the package stays pure Dart while still being
able to transcode when a native codec provider is supplied.

Two facts set the scope line:

- **Scale** — a single video decoder is tens of thousands of lines of C; an
  encoder far more.
- **Performance** — Dart has only coarse SIMD (`Float32x4`/`Int32x4`) and no
  inline assembly, so a pure-Dart video decoder runs ~10–100× slower than
  FFmpeg. Fine for a thumbnail; unusable for real-time 1080p.

| Capability | Pure Dart here? |
|---|---|
| Containers (mux/demux) | ✅ yes |
| Bitstream parsing | ✅ yes |
| Pixel/audio conversion (swscale/swresample subset) | ✅ yes |
| **Audio** codecs (AAC-LC, MP3, FLAC, PCM family) | ✅ yes |
| **Video** codecs (H.264/265, VP8/9, AV1) | ❌ via pluggable native seam |
| Network protocols (RTMP/RTSP/HLS-fetch) | ⚠️ later / separate |
| Full `libavfilter` graph | ⚠️ targeted filters only |

---

## 2. Architecture

A single package, layered so each tier is independently testable and the lower
tiers have **zero native dependencies**:

```
dart_ffmpeg
  io/          byte readers/writers, bit reader, EBML reader, box reader
  format/      demuxers + muxers (mp4, matroska/webm, wav, mp3, mpegts, …)
  bitstream/   NALU / avcC / ADTS / Opus-TOC / codec-strings parsers
  codec/
    audio/     aac_lc, mp3, flac, pcm, g711, g722   (pure Dart)
    seam/      VideoCodec / AudioCodec backend interface  (+ optional adapters)
  convert/     swscale subset (pixel) + swresample subset (audio)
  probe/       ffprobe-equivalent inspector  → ProbeResult / JSON
  tool/        transmux (-c copy), transcode graph, frame pacer
  dart_ffmpeg.dart   (public barrel)
```

### The codec seam (video — kept native, kept optional)

```dart
abstract interface class VideoDecoderBackend {
  void configure(VideoCodecParams params);
  List<RawFrame> decode(EncodedPacket packet); // I420 out
  void close();
}
abstract interface class VideoEncoderBackend { /* symmetric */ }
```

The package ships the pure-Dart layers with **no backend bound**. Transcoding
video requires the caller to supply a `VideoDecoderBackend`/`VideoEncoderBackend`
(e.g. an adapter over a native codec library). Demux, probe, transmux, audio
codecs and conversion all work with **no backend at all**.

---

## 3. Tracks & phases (each independently testable)

Difficulty **D1–D5** (trivial→very hard); Value **V1–V5** (nice→flagship).

### Track A — Containers (libavformat-equivalent)

| # | Item | D | V | Notes |
|---|---|---|---|---|
| A0 | **io primitives** | D1 | V4 | `ByteReader`/`ByteWriter` (BE/LE), `BitReader`, ISO-BMFF `BoxReader`, EBML reader. Foundation for the rest. |
| A1 | **WAV (RIFF)** read/write | D1 | V3 | PCM in/out; doubles as the universal test oracle. |
| A2 | **MP4/MOV demux** | D4 | V5 | `moov`→`stbl` (`stsd`/`stco`/`stsz`/`stts`/`ctts`/`stss`/`stsc`/`elst`); recover `avcC`/`esds`/`dOps`. Reads real `.mp4`. |
| A3 | MP4/MOV **mux** | D4 | V4 | Non-fragmented `moov` + sample tables; and fMP4 (`moof`) output. |
| A4 | **Matroska/WebM demux** | D4 | V5 | EBML + `Segment`/`Cluster`/`SimpleBlock`; `CodecPrivate`. Reads `.webm`/`.mkv`. |
| A5 | Matroska/WebM **mux** | D4 | V3 | WebM output for VP9+Opus. |
| A6 | **MPEG-TS** demux + mux | D3 | V4 | PAT/PMT/PES; the HLS workhorse. |
| A7 | **MP3 framing** (+ID3v2) read | D2 | V3 | Frame-sync parse; feeds the MP3 decoder. |
| A8 | Ogg / ADTS / Annex-B / IVF | D2 | V3 | Small framing formats, round out coverage. |
| A9 | FLV demux/mux | D3 | V2 | RTMP-adjacent; optional. |

### Track B — Audio codecs (pure Dart)

| # | Item | D | V | Notes |
|---|---|---|---|---|
| B0 | **PCM / G.711 / G.722** | D1 | V3 | L16, µ/A-law, G.722; trivial, always-on. |
| B1 | **AAC-LC encode** | D5 | V5 | **Flagship.** MDCT + quantization + Huffman + ADTS/raw framing. Baseline profile first (no TNS/PNS). |
| B2 | **AAC-LC decode** | D4 | V4 | Inverse of B1. |
| B3 | **FLAC decode + encode** | D3 | V3 | Lossless, integer-only → Dart-friendly and bit-exact. |
| B4 | **MP3 decode** | D4 | V3 | Huffman + IMDCT + synthesis filterbank. |
| B5 | Vorbis decode | D4 | V2 | For WebM/Ogg audio; optional. |

### Track C — Conversion (swscale / swresample subset)

| # | Item | D | V | Notes |
|---|---|---|---|---|
| C1 | **Pixel conversions** | D2 | V4 | I420↔RGBA, NV12↔I420, YUY2/UYVY→I420, RGB24↔I420. |
| C2 | **Video scaling** | D3 | V3 | Bilinear/area resize of I420 (ABR downscales). |
| C3 | **Audio resampling** | D3 | V4 | 44.1k↔48k etc. (linear + polyphase). |
| C4 | **Audio format/layout** | D2 | V3 | s16↔f32, interleave↔planar, mono↔stereo mix. |

### Track D — Tools

| # | Item | D | V | Notes |
|---|---|---|---|---|
| D1 | **`probe()`** (ffprobe-like) | D2 | V5 | Compose demuxers → container, streams, codecs, duration, resolution, bitrate; text + JSON. |
| D2 | **Transmux / remux** (`-c copy`) | D3 | V5 | Demux A → mux B, **no re-encode** (MP4→TS, WebM→fMP4, TS→fMP4, …). ~80% of real FFmpeg usage. |
| D3 | Frame pacer / PTS rescaler | D2 | V3 | Timebase conversion, timestamp generation, A/V sync. |

### Track E — Transcode graph (uses the video seam)

| # | Item | D | V | Notes |
|---|---|---|---|---|
| E1 | **`Transcoder`** | D3 | V4 | demux → decode → filter (C) → encode → mux. Audio via Track B; **video via the injected native seam**. Glue is pure Dart. |

---

## 4. Recommended order (value-first)

1. **A0 io + D1 `probe()` + A1 WAV** — foundation plus an immediately useful tool
   that also becomes the test oracle for everything else.
2. **A2 MP4 demux + A6 MPEG-TS + D2 transmux** — read real `.mp4` and remux to
   TS/fMP4 with no re-encode. Highest practical payoff.
3. **C1/C3/C4 conversions** — pixel + 48k audio normalization.
4. **B1 AAC-LC encode (+ B2 decode)** — the flagship codec; broad device
   compatibility for the muxers.
5. **A4 WebM demux + B3 FLAC** — round out container/codec coverage.
6. **E1 Transcoder** — ties it together once decode/encode/filter exist (video
   via an injected native backend).

---

## 5. Testing strategy

- **Round-trips**: `demux(mux(x)) == x`; `decode(encode(x)) ≈ x` (PSNR/PESQ for
  lossy, bit-exact for FLAC/PCM).
- **Conformance vectors**: reference AAC/MP3/FLAC bitstreams → known PCM.
- **Cross-check (test-only, optional)**: compare `probe()` / remux output against
  `ffprobe` (or a native decoder) when present; self-skip otherwise. A
  third-party oracle, never a runtime dependency.
- **Golden files**: byte-exact muxer output vs captured references where stable.

---

## 6. Non-goals

- **Video codecs** in pure Dart (stay on the injected native seam).
- **Network protocols** (RTMP/RTSP ingest, HLS/DASH fetch) — separate effort.
- **Full `libavfilter` graph** — only the targeted conversions in Track C.
- **Image codecs** (JPEG/PNG) — defer to `package:image`.
- **Web target / hardware acceleration.**

---

### One-line summary
A ground-up, pure-Dart FFmpeg toolkit for **probe, transmux, containers,
conversion, and audio codecs (flagship: AAC-LC)**, with video kept behind a
pluggable native seam. Start with io + `probe()` + MP4/TS demux + transmux for
the biggest, cheapest wins.
