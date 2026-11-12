import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Int16List _tone(int frames, int channels) {
  final d = Int16List(frames * channels);
  for (var i = 0; i < frames; i++) {
    final s = ((i % 100) - 50) * 200;
    for (var c = 0; c < channels; c++) {
      d[i * channels + c] = s;
    }
  }
  return d;
}

void main() {
  group('WAV', () {
    test('write → read round trip (16-bit stereo)', () {
      final samples = _tone(480, 2);
      final bytes = writeWavPcm16(sampleRate: 48000, channels: 2, samples: samples);

      final wav = readWav(bytes);
      expect(wav.sampleRate, 48000);
      expect(wav.channels, 2);
      expect(wav.bitsPerSample, 16);
      expect(wav.format, WavFormat.pcmInt);
      expect(wav.frameCount, 480);
      expect(wav.codecString, 'pcm_s16le');
      expect(wav.duration.inMilliseconds, 10);
      expect(wav.asInt16(), orderedEquals(samples));
    });

    test('header is the canonical 44 bytes + data', () {
      final bytes = writeWavPcm16(
          sampleRate: 8000, channels: 1, samples: Int16List.fromList([1, 2, 3, 4]));
      expect(bytes.length, 44 + 8);
      expect(ByteReader(bytes).readFourCC(), 'RIFF');
    });

    test('rejects non-RIFF input', () {
      expect(() => readWav(Uint8List.fromList([0, 1, 2, 3])), throwsFormatException);
    });

    test('reads a float32 fmt tag', () {
      // Minimal float WAV: fmt tag 3, 1ch, 8kHz, 32-bit, 1 sample (4 bytes).
      final w = ByteWriter()
        ..writeFourCC('RIFF')
        ..writeU32LE(36 + 4)
        ..writeFourCC('WAVE')
        ..writeFourCC('fmt ')
        ..writeU32LE(16)
        ..writeU16LE(3) // IEEE float
        ..writeU16LE(1)
        ..writeU32LE(8000)
        ..writeU32LE(8000 * 4)
        ..writeU16LE(4)
        ..writeU16LE(32)
        ..writeFourCC('data')
        ..writeU32LE(4)
        ..writeF32LE(0.5);
      final wav = readWav(w.toBytes());
      expect(wav.format, WavFormat.ieeeFloat);
      expect(wav.codecString, 'pcm_f32le');
    });
  });

  group('probe', () {
    test('identifies a WAV stream', () {
      final bytes =
          writeWavPcm16(sampleRate: 44100, channels: 2, samples: _tone(44100, 2));
      final result = probe(bytes);
      expect(result.format, 'wav');
      expect(result.streams, hasLength(1));
      final s = result.streams.single;
      expect(s.type, 'audio');
      expect(s.codec, 'pcm_s16le');
      expect(s.sampleRate, 44100);
      expect(s.channels, 2);
      expect(s.bitRate, 44100 * 2 * 16);
      expect(result.duration!.inMilliseconds, 1000);
    });

    test('probeJson emits the expected shape', () {
      final bytes =
          writeWavPcm16(sampleRate: 48000, channels: 1, samples: Int16List(48000));
      final json = probeJson(probe(bytes));
      expect(json, contains('"format": "wav"'));
      expect(json, contains('"codec": "pcm_s16le"'));
    });

    test('throws on unknown containers', () {
      expect(() => probe(Uint8List.fromList(List.filled(32, 0))), throwsFormatException);
    });
  });
}
