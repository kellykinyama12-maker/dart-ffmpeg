/// dart_ffmpeg — a pure-Dart media toolkit for the FFmpeg-equivalent operations
/// that are practical without native code.
///
/// Scope (see `PLAN.md`): container mux/demux (MP4, Matroska/WebM, WAV, MP3,
/// MPEG-TS, …), `probe()`, transmux (`-c copy`), pixel/audio conversion, and
/// pure-Dart audio codecs (AAC-LC, MP3, FLAC, PCM family). Compute-heavy **video
/// codecs** are out of scope for pure Dart and are reached through a pluggable
/// native codec seam. No FFmpeg, ever.
///
/// Target: Dart VM / Flutter (not web — the container layer uses 64-bit integer
/// math).
library;

// ── io primitives ──
export 'src/io/byte_reader.dart';
export 'src/io/byte_writer.dart';
export 'src/io/bit_reader.dart';
export 'src/io/bit_writer.dart';
export 'src/io/box_reader.dart';
export 'src/io/ebml.dart';

// ── Containers ──
export 'src/format/wav.dart';
export 'src/format/mp4.dart';
export 'src/format/mpegts.dart';
export 'src/format/matroska.dart';
export 'src/format/elementary.dart';
export 'src/format/ogg.dart';
export 'src/format/mp3.dart';
export 'src/format/media.dart';

// ── Bitstream ──
export 'src/bitstream/nalu.dart';
export 'src/bitstream/adts.dart';

// ── Audio codecs ──
export 'src/codec/flac.dart';
export 'src/codec/mdct.dart';
export 'src/codec/video_seam.dart';

// ── Conversion (swscale / swresample subset) ──
export 'src/convert/pixel.dart';
export 'src/convert/audio.dart';

// ── Tools ──
export 'src/probe/probe.dart';
export 'src/tool/transmux.dart';
export 'src/tool/transcode.dart';

/// Package version.
const String dartFfmpegVersion = '0.0.1';
