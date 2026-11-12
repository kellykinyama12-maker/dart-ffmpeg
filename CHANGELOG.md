# Changelog

## 0.0.1

- Scaffold the package: `pubspec.yaml`, lints, public barrel, README, and the
  phased roadmap in `PLAN.md`.
- **io primitives**: `ByteReader` / `ByteWriter` (BE/LE, FourCC, size patching)
  and MSB-first `BitReader`.
- **WAV (RIFF)** container read/write — PCM (8/16/24/32-bit) and IEEE float,
  including WAVE_FORMAT_EXTENSIBLE.
- **`probe()`** — ffprobe-style inspector with a pluggable format registry;
  WAV and MP4 probers included. JSON output via `probeJson`.
- **ISO-BMFF** box iterator (`isoBoxes` / `findBox`).
- **MP4/MOV** demux (`readMp4`) — `moov`→`trak`→`stbl` sample tables
  (stsd/stts/stsc/stsz/stco/co64/stss/ctts), codec config
  (`avcC`/`hvcC`/`vpcC`/`dOps`/AAC-ASC-via-`esds`) — and a progressive mux
  (`writeMp4`): `ftyp`+`moov`+`mdat`, one chunk per track.
- **Bitstream**: H.264 NALU Annex-B ⇄ AVCC reframing + `avcC` build/parse
  (`nalu`), and AAC ADTS ⇄ ASC (`adts`).
- **Neutral media model** (`MediaFile`/`MediaTrack`/`MediaSample`) with MP4
  adapters (`mp4ToMedia` / `mediaToMp4`).
- **MPEG-TS** demux + mux (`readTs` / `writeTs`) — single program, PAT/PMT/PES,
  PCR, continuity, H.264 (Annex-B) + AAC (ADTS).
- **Transmux** (`transmux` / `demux` / `mux` / `transmuxFile`) — MP4 ⇄ TS with
  no re-encode. `probe()` now covers WAV, MP4 and MPEG-TS.
- **Conversion** (swscale/swresample subset): pixel I420 ⇄ RGBA and I420 ⇄ NV12
  (`pixel`); audio resample, channel up/down-mix, s16 ⇄ f32, and
  interleaved ⇄ planar (`audio`).
- **FLAC** codec (`codec/flac`): full decoder (CONSTANT/VERBATIM/FIXED/LPC, Rice
  residuals, stereo decorrelation) and a FIXED-predictor + Rice encoder —
  bit-exact lossless. Plus an MSB-first `BitWriter`.
- **EBML** primitives (`io/ebml`) and **Matroska/WebM** demux + mux
  (`readMatroska`/`writeMatroska`) over the neutral model.
- Transmux now covers **MP4 ⇄ TS ⇄ WebM** (`mux` adds `webm`, `demux`
  auto-detects Matroska). `probe()` now covers WAV, MP4, MPEG-TS, Matroska/WebM
  and FLAC.
- **VP9/AV1/Opus in MP4** (`vp09`/`av01`/`Opus` sample entries, `vpcC`/`av1C`/
  `dOps`) — closes the WebM ⇄ MP4 transmux gap for VP9/Opus.
- **Raw elementary streams**: ADTS (`.aac`) and Annex-B (`.h264`) demux/mux
  (`format/elementary`) with synthesized timestamps, plus probers. Transmux and
  `probe()` now also handle `aac` and `h264` raw streams (7 formats total).
- **Ogg/Opus** container (`format/ogg`): page + lacing demux/mux with Ogg
  CRC-32. Transmux and `probe()` now cover `ogg` (8 formats total).
- **MDCT/IMDCT DSP core** (`codec/mdct`) — forward/inverse MDCT, sine and KBD
  analysis windows (Princen–Bradley / TDAC verified), and AAC inverse-quant
  (`aacDequant`) / scalefactor-gain (`aacScaleGain`) helpers. The transform
  foundation for AAC-LC (and MP3) decoding.
- **Audio transcode** (`tool/transcode`): decode → resample / channel-mix →
  encode, pure Dart, between WAV and FLAC (`transcodeAudio` / `decodeAudio` /
  `encodeAudio`). The re-encoding counterpart to transmux.
- **Video transcode seam** (`codec/video_seam`): `VideoDecoderBackend` /
  `VideoEncoderBackend` interfaces for a pluggable native codec provider, plus
  `transcodeVideoTrack` piping a track decode → encode through the neutral model.
- **MP3 framing** (`format/mp3`): MPEG-1/2/2.5 Layer III header parse + frame
  demux/mux (`readMp3Stream`/`writeMp3Stream`), ID3v2 skip. Transmux and
  `probe()` now cover `mp3` (9 formats total). (PCM decode is out of scope.)
