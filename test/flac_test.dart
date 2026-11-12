import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Int32List _ramp(int n, int step) =>
    Int32List.fromList(List<int>.generate(n, (i) => ((i * step) % 40000) - 20000));

Int32List _sine(int n, double freq, int amp) => Int32List.fromList(
    List<int>.generate(n, (i) => (math.sin(2 * math.pi * freq * i / 48000) * amp).round()));

void main() {
  group('BitWriter ⇄ BitReader', () {
    test('round-trips bit fields', () {
      final bw = BitWriter()
        ..writeBits(0x3FFE, 14)
        ..writeBit(1)
        ..writeBits(0xABCD, 16)
        ..writeUnary(5);
      final br = BitReader(bw.toBytes());
      expect(br.readBits(14), 0x3FFE);
      expect(br.readBit(), 1);
      expect(br.readBits(16), 0xABCD);
      var q = 0;
      while (br.readBit() == 0) {
        q++;
      }
      expect(q, 5);
    });
  });

  group('FLAC encode → decode (lossless)', () {
    test('mono ramp is bit-exact', () {
      final signal = _ramp(1000, 37);
      final flac = encodeFlac(planes: [signal], sampleRate: 48000);
      expect(flac.sublist(0, 4), [0x66, 0x4C, 0x61, 0x43]); // fLaC

      final decoded = decodeFlac(flac);
      expect(decoded.sampleRate, 48000);
      expect(decoded.channels, 1);
      expect(decoded.bitsPerSample, 16);
      expect(decoded.totalSamples, 1000);
      expect(decoded.planes[0], orderedEquals(signal));
    });

    test('stereo sine survives multiple frames', () {
      final left = _sine(3000, 440, 15000);
      final right = _sine(3000, 660, 12000);
      final flac = encodeFlac(planes: [left, right], sampleRate: 48000, blockSize: 512);

      final decoded = decodeFlac(flac);
      expect(decoded.channels, 2);
      expect(decoded.planes[0], orderedEquals(left));
      expect(decoded.planes[1], orderedEquals(right));
    });

    test('silence uses CONSTANT subframes and round-trips', () {
      final silent = Int32List(500);
      final decoded = decodeFlac(encodeFlac(planes: [silent], sampleRate: 44100));
      expect(decoded.planes[0], orderedEquals(silent));
      expect(decoded.sampleRate, 44100);
    });

    test('full-scale values stay lossless (escape path)', () {
      final noise = Int32List.fromList(
          List<int>.generate(600, (i) => (i.isEven ? 32767 : -32768)));
      final decoded = decodeFlac(encodeFlac(planes: [noise], sampleRate: 48000));
      expect(decoded.planes[0], orderedEquals(noise));
    });

    test('many small frames exercise multi-byte frame numbers', () {
      final signal = _ramp(300, 11);
      final decoded = decodeFlac(encodeFlac(planes: [signal], sampleRate: 8000, blockSize: 2));
      expect(decoded.planes[0], orderedEquals(signal));
    });

    test('interleaved Int16 helper round-trips', () {
      final inter = Int16List.fromList(
          List<int>.generate(2000, (i) => (i.isEven ? 1 : -1) * (i % 9000)));
      final flac = encodeFlacInt16(interleaved: inter, sampleRate: 48000, channels: 2);
      final back = decodeFlac(flac).toInterleavedInt16();
      expect(back, orderedEquals(inter));
    });
  });
}
