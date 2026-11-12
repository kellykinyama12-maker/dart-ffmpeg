import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Uint8List _b(int seed, int n) =>
    Uint8List.fromList(List<int>.generate(n, (i) => (seed + i) & 0xFF));

MediaFile _opusMedia() => MediaFile([
      MediaTrack(
        type: MediaType.audio,
        codec: 'opus',
        config: null, // writeOgg synthesizes OpusHead
        sampleRate: 48000,
        channels: 2,
        samples: [
          MediaSample(data: _b(1, 40), ptsUs: 0, dtsUs: 0, durationUs: 20000, sync: true),
          MediaSample(data: _b(2, 300), ptsUs: 20000, dtsUs: 20000, durationUs: 20000, sync: true), // > 255 → multi-segment
          MediaSample(data: _b(3, 20), ptsUs: 40000, dtsUs: 40000, durationUs: 20000, sync: true),
        ],
      ),
    ]);

void main() {
  group('Ogg/Opus', () {
    test('write → read round trip preserves packets', () {
      final ogg = writeOgg(_opusMedia());
      expect(ogg.sublist(0, 4), [0x4F, 0x67, 0x67, 0x53]); // OggS

      final back = readOgg(ogg);
      final t = back.tracks.single;
      expect(t.codec, 'opus');
      expect(t.channels, 2);
      expect(t.config, isNotNull);
      expect(String.fromCharCodes(t.config!.sublist(0, 8)), 'OpusHead');
      expect(t.samples, hasLength(3));
      expect(t.samples[0].data, orderedEquals(_b(1, 40)));
      expect(t.samples[1].data, orderedEquals(_b(2, 300))); // spanned multiple lacing segments
      expect(t.samples[2].data, orderedEquals(_b(3, 20)));
    });

    test('probe reports ogg', () {
      final result = probe(writeOgg(_opusMedia()));
      expect(result.format, 'ogg');
      expect(result.streams.single.codec, 'opus');
      expect(result.streams.single.channels, 2);
    });

    test('Ogg → WebM → Ogg preserves Opus frames', () {
      final ogg = writeOgg(_opusMedia());
      final webm = transmux(ogg, to: 'webm');
      expect(probe(webm).format, 'matroska');

      final ogg2 = transmux(webm, to: 'ogg');
      final back = readOgg(ogg2);
      expect(back.tracks.single.samples[1].data, orderedEquals(_b(2, 300)));
    });
  });
}
