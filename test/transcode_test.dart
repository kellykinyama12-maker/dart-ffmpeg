import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Int16List _tone(int frames, int channels, {double freq = 440}) {
  final d = Int16List(frames * channels);
  for (var i = 0; i < frames; i++) {
    final s = (math.sin(2 * math.pi * freq * i / 48000) * 12000).round();
    for (var c = 0; c < channels; c++) {
      d[i * channels + c] = c == 0 ? s : (s * 3 ~/ 4);
    }
  }
  return d;
}

void main() {
  group('audio transcode', () {
    test('WAV → FLAC → WAV is bit-exact (lossless)', () {
      final samples = _tone(2000, 2);
      final wav = writeWavPcm16(sampleRate: 48000, channels: 2, samples: samples);

      final flac = transcodeAudio(wav, to: 'flac');
      expect(flac.sublist(0, 4), [0x66, 0x4C, 0x61, 0x43]); // fLaC

      final wav2 = transcodeAudio(flac, to: 'wav');
      final back = decodeAudio(wav2);
      expect(back.sampleRate, 48000);
      expect(back.channels, 2);
      expect(back.samples, orderedEquals(samples));
    });

    test('decodeAudio reads FLAC', () {
      final samples = _tone(500, 1);
      final flac = encodeFlacInt16(interleaved: samples, sampleRate: 44100, channels: 1);
      final buf = decodeAudio(flac);
      expect(buf.sampleRate, 44100);
      expect(buf.channels, 1);
      expect(buf.samples, orderedEquals(samples));
    });

    test('resample 48k → 24k halves the frame count', () {
      final wav = writeWavPcm16(sampleRate: 48000, channels: 1, samples: _tone(1000, 1));
      final out = transcodeAudio(wav, to: 'wav', sampleRate: 24000);
      final buf = decodeAudio(out);
      expect(buf.sampleRate, 24000);
      expect(buf.frameCount, closeTo(500, 1));
    });

    test('stereo → mono down-mix', () {
      final wav = writeWavPcm16(sampleRate: 48000, channels: 2, samples: _tone(300, 2));
      final out = transcodeAudio(wav, to: 'wav', channels: 1);
      final buf = decodeAudio(out);
      expect(buf.channels, 1);
      expect(buf.frameCount, 300);
    });

    test('transcode + resample to FLAC round-trips through decode', () {
      final src = _tone(1200, 2);
      final wav = writeWavPcm16(sampleRate: 48000, channels: 2, samples: src);
      final flac = transcodeAudio(wav, to: 'flac', sampleRate: 24000);
      final buf = decodeAudio(flac);
      expect(buf.sampleRate, 24000);
      expect(buf.channels, 2);
      // Lossless FLAC of the resampled signal decodes exactly to the resampled PCM.
      final expected = resampleLinear(src, 48000, 24000, 2);
      expect(buf.samples, orderedEquals(expected));
    });
  });
}
