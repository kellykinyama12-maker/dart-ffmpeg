import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Uint8List _bytes(int seed, int n) =>
    Uint8List.fromList(List<int>.generate(n, (i) => (seed + i) & 0xFF));

void main() {
  group('MP4 write → read round trip', () {
    final avcC = Uint8List.fromList([1, 0x64, 0x00, 0x1F, 0xFF, 0xE1, 0x00, 0x05]);
    final asc = Uint8List.fromList([0x11, 0x90]); // AAC-LC 48k

    final video = Mp4MuxTrack(
      type: Mp4TrackType.video,
      codec: 'avc1',
      config: avcC,
      timescale: 90000,
      width: 320,
      height: 240,
      samples: [
        Mp4MuxSample(data: _bytes(1, 40), durationTicks: 3000, sync: true),
        Mp4MuxSample(data: _bytes(2, 30), durationTicks: 3000, ctsOffset: 1500, sync: false),
        Mp4MuxSample(data: _bytes(3, 35), durationTicks: 3000, sync: false),
      ],
    );
    final audio = Mp4MuxTrack(
      type: Mp4TrackType.audio,
      codec: 'mp4a',
      config: asc,
      timescale: 48000,
      sampleRate: 48000,
      channels: 2,
      samples: [
        for (var i = 0; i < 4; i++)
          Mp4MuxSample(data: _bytes(10 + i, 20), durationTicks: 1024, sync: true),
      ],
    );

    final file = writeMp4([video, audio]);
    final mp4 = readMp4(file);

    test('recovers both tracks with codec + config', () {
      expect(mp4.tracks, hasLength(2));
      final v = mp4.tracks.firstWhere((t) => t.type == Mp4TrackType.video);
      final a = mp4.tracks.firstWhere((t) => t.type == Mp4TrackType.audio);
      expect(v.codec, 'avc1');
      expect(v.width, 320);
      expect(v.height, 240);
      expect(v.config, orderedEquals(avcC));
      expect(a.codec, 'mp4a');
      expect(a.sampleRate, 48000);
      expect(a.channels, 2);
      expect(a.config, orderedEquals(asc)); // survives esds wrap/unwrap
    });

    test('recovers samples (bytes, sizes, timing, sync)', () {
      final v = mp4.tracks.firstWhere((t) => t.type == Mp4TrackType.video);
      expect(v.samples, hasLength(3));
      expect(mp4.sampleBytes(v.samples[0]), orderedEquals(_bytes(1, 40)));
      expect(mp4.sampleBytes(v.samples[2]), orderedEquals(_bytes(3, 35)));
      expect(v.samples.map((s) => s.dtsTicks), [0, 3000, 6000]);
      expect(v.samples[1].ptsTicks, 4500); // dts 3000 + ctts 1500
      expect(v.samples.map((s) => s.sync), [true, false, false]);

      final a = mp4.tracks.firstWhere((t) => t.type == Mp4TrackType.audio);
      expect(a.samples, hasLength(4));
      expect(mp4.sampleBytes(a.samples[3]), orderedEquals(_bytes(13, 20)));
      expect(a.samples.every((s) => s.sync), isTrue);
    });

    test('track durations are correct', () {
      final v = mp4.tracks.firstWhere((t) => t.type == Mp4TrackType.video);
      expect(v.durationTicks, 9000); // 3 × 3000 @ 90000 = 100ms
      expect(v.duration.inMilliseconds, 100);
    });
  });

  group('probe MP4', () {
    test('reports video + audio streams', () {
      final file = writeMp4([
        Mp4MuxTrack(
          type: Mp4TrackType.video,
          codec: 'avc1',
          config: Uint8List.fromList([1, 2, 3, 4]),
          timescale: 30000,
          width: 640,
          height: 360,
          samples: [Mp4MuxSample(data: _bytes(0, 10), durationTicks: 1000)],
        ),
        Mp4MuxTrack(
          type: Mp4TrackType.audio,
          codec: 'mp4a',
          config: Uint8List.fromList([0x11, 0x90]),
          timescale: 48000,
          sampleRate: 48000,
          channels: 2,
          samples: [Mp4MuxSample(data: _bytes(0, 10), durationTicks: 1024)],
        ),
      ]);

      final result = probe(file);
      expect(result.format, 'mp4');
      expect(result.streams.map((s) => s.type), containsAll(['video', 'audio']));
      final v = result.streams.firstWhere((s) => s.type == 'video');
      expect(v.codec, 'avc1');
      expect(v.width, 640);
      expect(v.height, 360);
    });
  });
}
