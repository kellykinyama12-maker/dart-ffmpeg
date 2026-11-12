import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Uint8List _b(int seed, int n) =>
    Uint8List.fromList(List<int>.generate(n, (i) => (seed + i) & 0xFF));

MediaFile _vp9OpusMedia() {
  final video = MediaTrack(
    type: MediaType.video,
    codec: 'vp9',
    config: null,
    width: 640,
    height: 360,
    samples: [
      MediaSample(data: _b(1, 50), ptsUs: 0, dtsUs: 0, durationUs: 33000, sync: true),
      MediaSample(data: _b(2, 60), ptsUs: 33000, dtsUs: 33000, durationUs: 33000, sync: false),
    ],
  );
  final audio = MediaTrack(
    type: MediaType.audio,
    codec: 'opus',
    config: _b(0x40, 19), // OpusHead-like
    sampleRate: 48000,
    channels: 2,
    samples: [
      for (var i = 0; i < 3; i++)
        MediaSample(data: _b(10 + i, 20), ptsUs: i * 20000, dtsUs: i * 20000, durationUs: 20000, sync: true),
    ],
  );
  return MediaFile([video, audio]);
}

void main() {
  group('VP9 + Opus in MP4', () {
    test('MP4 self round trip (vp09 + Opus sample entries)', () {
      final mp4 = mediaToMp4(_vp9OpusMedia());
      final back = mp4ToMedia(readMp4(mp4));
      final v = back.tracks.firstWhere((t) => t.type == MediaType.video);
      final a = back.tracks.firstWhere((t) => t.type == MediaType.audio);
      expect(v.codec, 'vp9');
      expect(v.width, 640);
      expect(v.height, 360);
      expect(v.samples[0].data, orderedEquals(_b(1, 50)));
      expect(a.codec, 'opus');
      expect(a.sampleRate, 48000);
      expect(a.channels, 2);
      expect(a.samples[2].data, orderedEquals(_b(12, 20)));
    });

    test('WebM → MP4 transmux (closes the VP9/Opus gap)', () {
      final webm = writeMatroska(_vp9OpusMedia());
      final mp4 = transmux(webm, to: 'mp4');

      final result = probe(mp4);
      expect(result.format, 'mp4');
      expect(result.streams.map((s) => s.codec), containsAll(['vp09', 'Opus']));

      final back = mp4ToMedia(readMp4(mp4));
      final v = back.tracks.firstWhere((t) => t.type == MediaType.video);
      expect(v.codec, 'vp9');
      expect(v.samples[1].data, orderedEquals(_b(2, 60)));
    });

    test('MP4 → WebM transmux preserves VP9/Opus frames', () {
      final mp4 = mediaToMp4(_vp9OpusMedia());
      final webm = transmux(mp4, to: 'webm');
      final back = readMatroska(webm);
      final v = back.tracks.firstWhere((t) => t.type == MediaType.video);
      final a = back.tracks.firstWhere((t) => t.type == MediaType.audio);
      expect(v.codec, 'vp9');
      expect(v.samples[0].data, orderedEquals(_b(1, 50)));
      expect(a.samples[0].data, orderedEquals(_b(10, 20)));
    });
  });
}
