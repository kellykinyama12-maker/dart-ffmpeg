import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

/// One MPEG-1 Layer III frame: 128 kbps, 44.1 kHz, stereo (417 bytes).
Uint8List _mp3Frame(int fill) {
  final f = Uint8List(417);
  f[0] = 0xFF;
  f[1] = 0xFB; // MPEG1, Layer III, no CRC
  f[2] = 0x90; // bitrate idx 9 (128k), samplerate idx 0 (44.1k), no padding
  f[3] = 0x00; // stereo
  for (var i = 4; i < f.length; i++) {
    f[i] = (fill + i) & 0xFF;
  }
  return f;
}

Uint8List _concat(List<Uint8List> parts) {
  final b = BytesBuilder();
  for (final p in parts) {
    b.add(p);
  }
  return b.toBytes();
}

void main() {
  group('MP3 framing', () {
    test('parseMp3Header decodes the frame header', () {
      final h = parseMp3Header(_mp3Frame(0), 0)!;
      expect(h.version, 3); // MPEG1
      expect(h.bitrateKbps, 128);
      expect(h.sampleRate, 44100);
      expect(h.channels, 2);
      expect(h.frameLength, 417);
      expect(h.samplesPerFrame, 1152);
    });

    test('readMp3Stream slices frames into samples', () {
      final stream = _concat([_mp3Frame(1), _mp3Frame(2), _mp3Frame(3)]);
      final media = readMp3Stream(stream);
      final t = media.tracks.single;
      expect(t.codec, 'mp3');
      expect(t.sampleRate, 44100);
      expect(t.channels, 2);
      expect(t.samples, hasLength(3));
      expect(t.samples[1].data, orderedEquals(_mp3Frame(2)));
      // 1152 samples @ 44.1 kHz ≈ 26122 µs between frames.
      expect(t.samples[1].ptsUs, closeTo(26122, 2));
    });

    test('skips an ID3v2 tag', () {
      final id3 = Uint8List(10 + 50);
      id3[0] = 0x49; id3[1] = 0x44; id3[2] = 0x33; // "ID3"
      id3[9] = 50; // synchsafe size = 50
      final media = readMp3Stream(_concat([id3, _mp3Frame(5)]));
      expect(media.tracks.single.samples, hasLength(1));
    });

    test('write → read round trip', () {
      final stream = _concat([_mp3Frame(1), _mp3Frame(2)]);
      final back = writeMp3Stream(readMp3Stream(stream));
      expect(back, orderedEquals(stream));
    });

    test('probe reports mp3', () {
      final result = probe(_concat([_mp3Frame(1), _mp3Frame(2)]));
      expect(result.format, 'mp3');
      expect(result.streams.single.codec, 'mp3');
      expect(result.streams.single.sampleRate, 44100);
    });
  });
}
