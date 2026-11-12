import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Uint8List _b(int seed, int n) =>
    Uint8List.fromList(List<int>.generate(n, (i) => (seed + i) & 0xFF));

Uint8List _annexb(List<List<int>> nalus) {
  final b = BytesBuilder();
  for (final n in nalus) {
    b.add(const [0, 0, 0, 1]);
    b.add(n);
  }
  return b.toBytes();
}

void main() {
  group('raw ADTS (.aac)', () {
    final aac = MediaFile([
      MediaTrack(
        type: MediaType.audio,
        codec: 'aac',
        config: buildAsc(sampleRate: 48000, channels: 2),
        sampleRate: 48000,
        channels: 2,
        samples: [
          for (var i = 0; i < 5; i++)
            MediaSample(data: _b(i, 24), ptsUs: 0, dtsUs: 0, durationUs: 0, sync: true),
        ],
      ),
    ]);

    test('write → read round trip', () {
      final bytes = writeAdtsStream(aac);
      final back = readAdtsStream(bytes);
      final t = back.tracks.single;
      expect(t.codec, 'aac');
      expect(t.sampleRate, 48000);
      expect(t.channels, 2);
      expect(t.samples, hasLength(5));
      expect(t.samples[3].data, orderedEquals(_b(3, 24)));
    });

    test('probe + transmux ADTS → TS', () {
      final bytes = writeAdtsStream(aac);
      expect(probe(bytes).format, 'aac');
      final ts = transmux(bytes, to: 'ts');
      expect(probe(ts).format, 'mpegts');
      expect(probe(ts).streams.single.codec, 'aac');
    });
  });

  group('raw Annex-B (.h264)', () {
    final sps = [0x67, 0x42, 0x00, 0x1F, 0xAA];
    final pps = [0x68, 0xCE, 0x3C, 0x80];
    final avcC = buildAvcC([Uint8List.fromList(sps)], [Uint8List.fromList(pps)]);
    final h264 = MediaFile([
      MediaTrack(
        type: MediaType.video,
        codec: 'h264',
        config: avcC,
        samples: [
          MediaSample(data: _annexb([[0x65, 1, 2, 3]]), ptsUs: 0, dtsUs: 0, durationUs: 33333, sync: true),
          MediaSample(data: _annexb([[0x41, 4, 5, 6]]), ptsUs: 33333, dtsUs: 33333, durationUs: 33333, sync: false),
        ],
      ),
    ]);

    test('write → read round trip recovers config + AUs', () {
      final bytes = writeAnnexbStream(h264);
      final back = readAnnexbStream(bytes);
      final t = back.tracks.single;
      expect(t.codec, 'h264');
      expect(parseAvcC(t.config!).sps.single, orderedEquals(sps));
      expect(t.samples, hasLength(2));
      expect(t.samples[0].sync, isTrue);
      expect(t.samples[1].sync, isFalse);
      expect(t.samples[0].data, orderedEquals(h264.tracks[0].samples[0].data));
      expect(t.samples[1].data, orderedEquals(h264.tracks[0].samples[1].data));
    });

    test('probe + transmux Annex-B → MP4', () {
      final bytes = writeAnnexbStream(h264);
      expect(probe(bytes).format, 'h264');
      final mp4 = transmux(bytes, to: 'mp4');
      expect(probe(mp4).format, 'mp4');
      expect(probe(mp4).streams.single.codec, 'avc1');
    });
  });
}
