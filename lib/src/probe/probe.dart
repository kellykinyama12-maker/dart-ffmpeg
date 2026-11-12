/// `probe()` — an ffprobe-style container/stream inspector, pure Dart.
///
/// Detects the container by signature and reports its streams. New formats
/// register a [FormatProber]; v1 ships WAV, with MP4/Matroska/etc. to follow.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../io/byte_reader.dart';
import '../codec/flac.dart';
import '../format/elementary.dart';
import '../format/matroska.dart';
import '../format/mp3.dart';
import '../format/mp4.dart';
import '../format/media.dart';
import '../format/mpegts.dart';
import '../format/ogg.dart';

/// One elementary stream within a container.
class StreamInfo {
  final String type; // audio | video | subtitle | data
  final String codec; // ffmpeg-style, e.g. pcm_s16le, h264, opus
  final int? sampleRate;
  final int? channels;
  final int? bitsPerSample;
  final int? width;
  final int? height;
  final num? frameRate;
  final int? bitRate;
  final Duration? duration;

  const StreamInfo({
    required this.type,
    required this.codec,
    this.sampleRate,
    this.channels,
    this.bitsPerSample,
    this.width,
    this.height,
    this.frameRate,
    this.bitRate,
    this.duration,
  });

  Map<String, Object?> toJson() => {
        'type': type,
        'codec': codec,
        if (sampleRate != null) 'sampleRate': sampleRate,
        if (channels != null) 'channels': channels,
        if (bitsPerSample != null) 'bitsPerSample': bitsPerSample,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
        if (frameRate != null) 'frameRate': frameRate,
        if (bitRate != null) 'bitRate': bitRate,
        if (duration != null) 'durationMs': duration!.inMilliseconds,
      };
}

/// The result of probing a container.
class ProbeResult {
  final String format; // wav, mp4, matroska, ...
  final Duration? duration;
  final List<StreamInfo> streams;

  const ProbeResult({required this.format, this.duration, required this.streams});

  Map<String, Object?> toJson() => {
        'format': format,
        if (duration != null) 'durationMs': duration!.inMilliseconds,
        'streams': streams.map((s) => s.toJson()).toList(),
      };
}

/// A pluggable container prober: [detect] peeks at the leading bytes, [probe]
/// parses metadata when detection succeeds.
class FormatProber {
  final String name;
  final bool Function(Uint8List head) detect;
  final ProbeResult Function(Uint8List bytes) probe;
  const FormatProber(this.name, this.detect, this.probe);
}

final List<FormatProber> _probers = [
  FormatProber('wav', _detectWav, _probeWav),
  FormatProber('mp4', _detectMp4, _probeMp4),
  FormatProber('mpegts', _detectTs, _probeTs),
  FormatProber('matroska', _detectMkv, _probeMkv),
  FormatProber('flac', _detectFlac, _probeFlac),
  FormatProber('ogg', _detectOgg, _probeOgg),
  FormatProber('aac', _detectAdts, _probeAdts),
  FormatProber('mp3', _detectMp3, _probeMp3),
  FormatProber('h264', _detectAnnexb, _probeAnnexb),
];

/// Register an additional container prober (e.g. from a format module).
void registerProber(FormatProber prober) => _probers.add(prober);

/// Probe a buffer; throws [FormatException] if no registered prober matches.
ProbeResult probe(Uint8List bytes) {
  for (final p in _probers) {
    if (p.detect(bytes)) return p.probe(bytes);
  }
  throw const FormatException('probe: unrecognized container format');
}

/// Probe a file on disk.
ProbeResult probeFile(String path) => probe(File(path).readAsBytesSync());

/// Render a [ProbeResult] as pretty JSON.
String probeJson(ProbeResult result) =>
    const JsonEncoder.withIndent('  ').convert(result.toJson());

// ── WAV prober ──

bool _detectWav(Uint8List b) =>
    b.length >= 12 &&
    b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 && // RIFF
    b[8] == 0x57 && b[9] == 0x41 && b[10] == 0x56 && b[11] == 0x45; // WAVE

ProbeResult _probeWav(Uint8List bytes) {
  final r = ByteReader(bytes);
  r.skip(12); // RIFF + size + WAVE

  int channels = 0, sampleRate = 0, bits = 0, byteRate = 0, tag = 1, dataLen = 0;

  while (r.remaining >= 8) {
    final id = r.readFourCC();
    final size = r.readU32LE();
    final bodyStart = r.position;

    if (id == 'fmt ') {
      tag = r.readU16LE();
      channels = r.readU16LE();
      sampleRate = r.readU32LE();
      byteRate = r.readU32LE();
      r.readU16LE(); // block align
      bits = r.readU16LE();
      if (tag == 0xFFFE && size >= 40) {
        r.readU16LE();
        r.readU16LE();
        r.readU32LE();
        tag = r.readU16LE();
      }
    } else if (id == 'data') {
      dataLen = size;
    }

    var next = bodyStart + size;
    if (size.isOdd) next++;
    r.seek(next.clamp(0, bytes.length));
  }

  final frameSize = channels * (bits ~/ 8);
  final frames = frameSize == 0 ? 0 : dataLen ~/ frameSize;
  final duration = Duration(
      microseconds: sampleRate == 0 ? 0 : (frames * 1000000 / sampleRate).round());
  final codec = tag == 0x0003
      ? 'pcm_f${bits}le'
      : (bits == 8 ? 'pcm_u8' : 'pcm_s${bits}le');

  return ProbeResult(
    format: 'wav',
    duration: duration,
    streams: [
      StreamInfo(
        type: 'audio',
        codec: codec,
        sampleRate: sampleRate,
        channels: channels,
        bitsPerSample: bits,
        bitRate: byteRate * 8,
        duration: duration,
      ),
    ],
  );
}

// ── MP4 prober ──

bool _detectMp4(Uint8List b) =>
    b.length >= 8 &&
    b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70; // 'ftyp'

ProbeResult _probeMp4(Uint8List bytes) {
  final mp4 = readMp4(bytes);
  return ProbeResult(
    format: 'mp4',
    duration: mp4.duration,
    streams: [
      for (final t in mp4.tracks)
        StreamInfo(
          type: t.type == Mp4TrackType.video ? 'video' : 'audio',
          codec: t.codec,
          sampleRate: t.sampleRate,
          channels: t.channels,
          width: t.width,
          height: t.height,
          duration: t.duration,
        ),
    ],
  );
}

// ── MPEG-TS prober ──

const int _packetSizeTs = 188;

bool _detectTs(Uint8List b) =>
    b.length > _packetSizeTs && b[0] == 0x47 && b[_packetSizeTs] == 0x47;

ProbeResult _probeTs(Uint8List bytes) {
  final media = readTs(bytes);
  Duration? maxDur;
  final streams = <StreamInfo>[];
  for (final t in media.tracks) {
    final totalUs = t.samples.fold<int>(0, (a, s) => a + s.durationUs);
    final dur = Duration(microseconds: totalUs);
    if (maxDur == null || dur > maxDur) maxDur = dur;
    streams.add(StreamInfo(
      type: t.type == MediaType.video ? 'video' : 'audio',
      codec: t.codec,
      sampleRate: t.sampleRate,
      channels: t.channels,
      width: t.width,
      height: t.height,
      duration: dur,
    ));
  }
  return ProbeResult(format: 'mpegts', duration: maxDur, streams: streams);
}

// ── Matroska / WebM prober ──

bool _detectMkv(Uint8List b) =>
    b.length >= 4 && b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3;

ProbeResult _probeMkv(Uint8List bytes) {
  final media = readMatroska(bytes);
  Duration? maxDur;
  final streams = <StreamInfo>[];
  for (final t in media.tracks) {
    final totalUs = t.samples.fold<int>(0, (a, s) => a + s.durationUs);
    final dur = Duration(microseconds: totalUs);
    if (maxDur == null || dur > maxDur) maxDur = dur;
    streams.add(StreamInfo(
      type: t.type == MediaType.video ? 'video' : 'audio',
      codec: t.codec,
      sampleRate: t.sampleRate,
      channels: t.channels,
      width: t.width,
      height: t.height,
      duration: dur,
    ));
  }
  return ProbeResult(format: 'matroska', duration: maxDur, streams: streams);
}

// ── FLAC prober ──

bool _detectFlac(Uint8List b) =>
    b.length >= 4 && b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43; // fLaC

ProbeResult _probeFlac(Uint8List bytes) {
  final flac = decodeFlac(bytes);
  final dur = Duration(
      microseconds:
          flac.sampleRate == 0 ? 0 : (flac.totalSamples * 1000000 / flac.sampleRate).round());
  return ProbeResult(
    format: 'flac',
    duration: dur,
    streams: [
      StreamInfo(
        type: 'audio',
        codec: 'flac',
        sampleRate: flac.sampleRate,
        channels: flac.channels,
        bitsPerSample: flac.bitsPerSample,
        duration: dur,
      ),
    ],
  );
}

// ── Ogg (Opus) prober ──

bool _detectOgg(Uint8List b) =>
    b.length >= 4 && b[0] == 0x4F && b[1] == 0x67 && b[2] == 0x67 && b[3] == 0x53; // OggS

ProbeResult _probeOgg(Uint8List bytes) => _streamProbe('ogg', readOgg(bytes));

// ── Raw elementary-stream probers (ADTS / MP3 / Annex-B) ──

bool _detectAdts(Uint8List b) => b.length >= 2 && b[0] == 0xFF && (b[1] & 0xF6) == 0xF0;

ProbeResult _probeAdts(Uint8List bytes) {
  final media = readAdtsStream(bytes);
  return _streamProbe('aac', media);
}

bool _detectMp3(Uint8List b) =>
    b.length >= 2 && b[0] == 0xFF && (b[1] & 0xE0) == 0xE0 && (b[1] & 0x06) != 0x00;

ProbeResult _probeMp3(Uint8List bytes) => _streamProbe('mp3', readMp3Stream(bytes));

bool _detectAnnexb(Uint8List b) =>
    b.length >= 4 &&
    b[0] == 0 && b[1] == 0 && (b[2] == 1 || (b[2] == 0 && b[3] == 1));

ProbeResult _probeAnnexb(Uint8List bytes) {
  final media = readAnnexbStream(bytes);
  return _streamProbe('h264', media);
}

ProbeResult _streamProbe(String format, MediaFile media) {
  var maxUs = 0;
  final streams = <StreamInfo>[];
  for (final t in media.tracks) {
    final totalUs = t.samples.fold<int>(0, (a, s) => a + s.durationUs);
    if (totalUs > maxUs) maxUs = totalUs;
    streams.add(StreamInfo(
      type: t.type == MediaType.video ? 'video' : 'audio',
      codec: t.codec,
      sampleRate: t.sampleRate,
      channels: t.channels,
      width: t.width,
      height: t.height,
      duration: Duration(microseconds: totalUs),
    ));
  }
  return ProbeResult(format: format, duration: Duration(microseconds: maxUs), streams: streams);
}
