/// MP3 (MPEG-1/2/2.5 Layer III) frame parsing and elementary-stream demux/mux.
///
/// Parses frame headers and slices the stream into frames, exposing them as a
/// neutral [MediaFile] (frame = one sample). Full PCM decode (Huffman +
/// synthesis filterbank) is out of scope here; this is container/framing
/// support so `.mp3` can be probed and remuxed.
library;

import 'dart:typed_data';

import 'media.dart';

// Layer III bitrate tables (kbps), index 0 = free, 15 = invalid.
const List<int> _brMpeg1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0];
const List<int> _brMpeg2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0];

const List<int> _srMpeg1 = [44100, 48000, 32000, 0];
const List<int> _srMpeg2 = [22050, 24000, 16000, 0];
const List<int> _srMpeg25 = [11025, 12000, 8000, 0];

/// A parsed MP3 frame header.
class Mp3Header {
  final int version; // 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5
  final int bitrateKbps;
  final int sampleRate;
  final int channels;
  final int frameLength; // bytes, including the 4-byte header
  final int samplesPerFrame;
  const Mp3Header(this.version, this.bitrateKbps, this.sampleRate, this.channels,
      this.frameLength, this.samplesPerFrame);
}

/// Parse an MP3 Layer III header at [offset], or null if invalid.
Mp3Header? parseMp3Header(Uint8List d, int offset) {
  if (offset + 4 > d.length) return null;
  if (d[offset] != 0xFF || (d[offset + 1] & 0xE0) != 0xE0) return null;

  final version = (d[offset + 1] >> 3) & 0x03; // 00=2.5, 10=2, 11=1
  final layer = (d[offset + 1] >> 1) & 0x03; // 01 = Layer III
  if (version == 1 || layer != 0x01) return null; // reserved version / not L3

  final brIndex = (d[offset + 2] >> 4) & 0x0F;
  final srIndex = (d[offset + 2] >> 2) & 0x03;
  final padding = (d[offset + 2] >> 1) & 0x01;
  final channelMode = (d[offset + 3] >> 6) & 0x03;

  final isMpeg1 = version == 3;
  final bitrate = (isMpeg1 ? _brMpeg1 : _brMpeg2)[brIndex];
  final sampleRate = (version == 3 ? _srMpeg1 : version == 2 ? _srMpeg2 : _srMpeg25)[srIndex];
  if (bitrate == 0 || sampleRate == 0) return null;

  final samplesPerFrame = isMpeg1 ? 1152 : 576;
  final coef = isMpeg1 ? 144 : 72; // samplesPerFrame / 8
  final frameLength = (coef * bitrate * 1000) ~/ sampleRate + padding;
  if (frameLength < 4) return null;

  final channels = channelMode == 3 ? 1 : 2;
  return Mp3Header(version, bitrate, sampleRate, channels, frameLength, samplesPerFrame);
}

MediaFile readMp3Stream(Uint8List data) {
  int sampleRate = 0, channels = 0;
  final rows = <({int pts, Uint8List data})>[];
  var p = 0, samplePos = 0;

  // Skip an ID3v2 tag if present ("ID3" + flags + 4-byte synchsafe size).
  if (data.length > 10 && data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33) {
    final size = (data[6] << 21) | (data[7] << 14) | (data[8] << 7) | data[9];
    p = 10 + size;
  }

  while (p + 4 <= data.length) {
    final h = parseMp3Header(data, p);
    if (h == null) {
      p++; // resync
      continue;
    }
    if (p + h.frameLength > data.length) break;
    if (sampleRate == 0) {
      sampleRate = h.sampleRate;
      channels = h.channels;
    }
    final ptsUs = sampleRate == 0 ? 0 : (samplePos * 1000000 / sampleRate).round();
    rows.add((pts: ptsUs, data: Uint8List.sublistView(data, p, p + h.frameLength)));
    samplePos += h.samplesPerFrame;
    p += h.frameLength;
  }

  final samples = <MediaSample>[];
  for (var i = 0; i < rows.length; i++) {
    final dur = i + 1 < rows.length
        ? rows[i + 1].pts - rows[i].pts
        : (i > 0 ? rows[i].pts - rows[i - 1].pts : 0);
    samples.add(MediaSample(
        data: rows[i].data, ptsUs: rows[i].pts, dtsUs: rows[i].pts, durationUs: dur, sync: true));
  }
  return MediaFile([
    MediaTrack(
        type: MediaType.audio,
        codec: 'mp3',
        config: null,
        sampleRate: sampleRate,
        channels: channels,
        samples: samples),
  ]);
}

Uint8List writeMp3Stream(MediaFile media) {
  final t = media.tracks.firstWhere((t) => t.codec == 'mp3',
      orElse: () => throw ArgumentError('writeMp3Stream: no MP3 track'));
  final b = BytesBuilder();
  for (final s in t.samples) {
    b.add(s.data);
  }
  return b.toBytes();
}
