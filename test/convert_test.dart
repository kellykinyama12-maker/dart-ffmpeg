import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Uint8List _solidRgba(int w, int h, int r, int g, int b) {
  final out = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    out[i * 4] = r;
    out[i * 4 + 1] = g;
    out[i * 4 + 2] = b;
    out[i * 4 + 3] = 255;
  }
  return out;
}

void main() {
  group('pixel conversion', () {
    test('i420Size', () {
      expect(i420Size(4, 4), 4 * 4 + 2 * 2 * 2);
      expect(i420Size(3, 3), 9 + 2 * 2 * 2); // odd dims round up chroma
    });

    test('NV12 ⇄ I420 is exact', () {
      const w = 4, h = 4;
      final i420 = Uint8List.fromList(
          List<int>.generate(i420Size(w, h), (i) => (i * 7 + 3) & 0xFF));
      final nv12 = i420ToNv12(i420, w, h);
      final back = nv12ToI420(nv12, w, h);
      expect(back, orderedEquals(i420));
    });

    test('solid gray survives RGBA → I420 → RGBA', () {
      const w = 4, h = 4;
      final rgba = _solidRgba(w, h, 128, 128, 128);
      final back = i420ToRgba(rgbaToI420(rgba, w, h), w, h);
      expect(back[0], closeTo(128, 2));
      expect(back[1], closeTo(128, 2));
      expect(back[2], closeTo(128, 2));
      expect(back[3], 255);
    });

    test('solid red round-trips within tolerance', () {
      const w = 4, h = 4;
      final rgba = _solidRgba(w, h, 255, 0, 0);
      final back = i420ToRgba(rgbaToI420(rgba, w, h), w, h);
      expect(back[0], greaterThan(230));
      expect(back[1], lessThan(30));
      expect(back[2], lessThan(30));
    });
  });

  group('audio conversion', () {
    test('resampleLinear halves frame count 48k → 24k', () {
      final pcm = Int16List.fromList(List<int>.generate(1000, (i) => (i % 200) - 100));
      final out = resampleLinear(pcm, 48000, 24000, 1);
      expect(out.length, closeTo(500, 1));
    });

    test('resampleLinear is identity at same rate', () {
      final pcm = Int16List.fromList([1, 2, 3, 4]);
      expect(resampleLinear(pcm, 48000, 48000, 2), orderedEquals(pcm));
    });

    test('mixChannels mono → stereo duplicates', () {
      final mono = Int16List.fromList([10, 20, 30]);
      expect(mixChannels(mono, 1, 2), orderedEquals([10, 10, 20, 20, 30, 30]));
    });

    test('mixChannels stereo → mono averages', () {
      final stereo = Int16List.fromList([10, 20, 30, 50]);
      expect(mixChannels(stereo, 2, 1), orderedEquals([15, 40]));
    });

    test('s16 ⇄ f32 round trip', () {
      final pcm = Int16List.fromList([0, 16384, -16384, 32767, -32768]);
      final back = f32ToS16(s16ToF32(pcm));
      for (var i = 0; i < pcm.length; i++) {
        expect(back[i], closeTo(pcm[i], 1));
      }
    });

    test('interleaved ⇄ planar is exact', () {
      final inter = Int16List.fromList([1, 2, 3, 4, 5, 6]); // L R L R L R
      final planes = interleavedToPlanar(inter, 2);
      expect(planes[0], orderedEquals([1, 3, 5]));
      expect(planes[1], orderedEquals([2, 4, 6]));
      expect(planarToInterleaved(planes), orderedEquals(inter));
    });
  });
}
