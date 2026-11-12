import 'dart:math' as math;

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

List<double> _signal(int len) =>
    List<double>.generate(len, (i) => math.sin(2 * math.pi * i / 37) + 0.3 * (i % 11) - 1.5);

/// Windowed MDCT → IMDCT → overlap-add over the whole signal.
List<double> _roundTrip(List<double> signal, int n, List<double> window) {
  final out = List<double>.filled(signal.length, 0);
  for (var off = 0; off + 2 * n <= signal.length; off += n) {
    final seg = [for (var i = 0; i < 2 * n; i++) signal[off + i] * window[i]];
    final rec = imdct(mdct(seg));
    for (var i = 0; i < 2 * n; i++) {
      out[off + i] += rec[i] * window[i];
    }
  }
  return out;
}

void main() {
  group('MDCT / IMDCT', () {
    test('sine-window TDAC reconstructs the signal exactly', () {
      const n = 64;
      final signal = _signal(8 * n);
      final w = sineWindow(2 * n);
      final rec = _roundTrip(signal, n, w);
      // Interior (fully overlapped) region is reconstructed exactly.
      for (var i = 2 * n; i < signal.length - 2 * n; i++) {
        expect(rec[i], closeTo(signal[i], 1e-9));
      }
    });

    test('KBD-window TDAC reconstructs the signal', () {
      const n = 64;
      final signal = _signal(8 * n);
      final w = kbdWindow(n, 4.0);
      final rec = _roundTrip(signal, n, w);
      for (var i = 2 * n; i < signal.length - 2 * n; i++) {
        expect(rec[i], closeTo(signal[i], 1e-6));
      }
    });

    test('windows satisfy the Princen–Bradley condition', () {
      const n = 64;
      for (final w in [sineWindow(2 * n), kbdWindow(n, 4.0)]) {
        for (var i = 0; i < n; i++) {
          expect(w[i] * w[i] + w[i + n] * w[i + n], closeTo(1.0, 1e-9));
        }
      }
    });
  });

  group('AAC quantization helpers', () {
    test('aacDequant is sign(q)·|q|^(4/3)', () {
      expect(aacDequant(0), 0.0);
      expect(aacDequant(1), closeTo(1.0, 1e-9));
      expect(aacDequant(8), closeTo(16.0, 1e-9)); // 8^(4/3) = 16
      expect(aacDequant(-8), closeTo(-16.0, 1e-9));
    });

    test('aacScaleGain is 2^(0.25·(sf−100))', () {
      expect(aacScaleGain(100), closeTo(1.0, 1e-9));
      expect(aacScaleGain(104), closeTo(2.0, 1e-9)); // +4 → one octave
      expect(aacScaleGain(96), closeTo(0.5, 1e-9));
    });
  });
}
