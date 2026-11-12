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
  group('Matroska/WebM self round trip (VP9 + Opus)', () {
    final opusHead = _b(0x40, 19);
    final video = MediaTrack(
      type: MediaType.video,
      codec: 'vp9',
      config: null,
      width: 640,
      height: 360,
      samples: [
        MediaSample(data: _b(1, 50), ptsUs: 0, dtsUs: 0, durationUs: 33000, sync: true),
        MediaSample(data: _b(2, 60), ptsUs: 33000, dtsUs: 33000, durationUs: 33000, sync: false),
        MediaSample(data: _b(3, 55), ptsUs: 66000, dtsUs: 66000, durationUs: 33000, sync: false),
      ],
    );
    final audio = MediaTrack(
      type: MediaType.audio,
      codec: 'opus',
      config: opusHead,
      sampleRate: 48000,
      channels: 2,
      samples: [
        for (var i = 0; i < 4; i++)
          MediaSample(data: _b(10 + i, 20), ptsUs: i * 20000, dtsUs: i * 20000, durationUs: 20000, sync: true),
      ],
    );

    final webm = writeMatroska(MediaFile([video, audio]));
    final back = readMatroska(webm);

    test('EBML header magic', () {
      expect(webm.sublist(0, 4), [0x1A, 0x45, 0xDF, 0xA3]);
    });

    test('recovers VP9 video track, frames, timing, keyframe flags', () {
      final v = back.tracks.firstWhere((t) => t.type == MediaType.video);
      expect(v.codec, 'vp9');
      expect(v.width, 640);
      expect(v.height, 360);
      expect(v.samples, hasLength(3));
      expect(v.samples[0].data, orderedEquals(_b(1, 50)));
      expect(v.samples[2].data, orderedEquals(_b(3, 55)));
      expect(v.samples.map((s) => s.ptsUs), [0, 33000, 66000]);
      expect(v.samples.map((s) => s.sync), [true, false, false]);
    });

    test('recovers Opus audio with CodecPrivate', () {
      final a = back.tracks.firstWhere((t) => t.type == MediaType.audio);
      expect(a.codec, 'opus');
      expect(a.sampleRate, 48000);
      expect(a.channels, 2);
      expect(a.config, orderedEquals(opusHead));
      expect(a.samples, hasLength(4));
      expect(a.samples[3].data, orderedEquals(_b(13, 20)));
    });

    test('probe reports webm', () {
      final result = probe(webm);
      expect(result.format, 'matroska');
      expect(result.streams.map((s) => s.codec), containsAll(['vp9', 'opus']));
    });
  });

  group('H.264 in Matroska + transmux to TS', () {
    final sps = [0x67, 0x42, 0x00, 0x1F, 0xAA];
    final pps = [0x68, 0xCE, 0x3C, 0x80];
    final avcC = buildAvcC([Uint8List.fromList(sps)], [Uint8List.fromList(pps)]);

    final media = MediaFile([
      MediaTrack(
        type: MediaType.video,
        codec: 'h264',
        config: avcC,
        width: 320,
        height: 240,
        samples: [
          MediaSample(data: _annexb([[0x65, 1, 2, 3]]), ptsUs: 0, dtsUs: 0, durationUs: 33000, sync: true),
          MediaSample(data: _annexb([[0x41, 4, 5, 6]]), ptsUs: 33000, dtsUs: 33000, durationUs: 33000, sync: false),
        ],
      ),
      MediaTrack(
        type: MediaType.audio,
        codec: 'aac',
        config: buildAsc(sampleRate: 48000, channels: 2),
        sampleRate: 48000,
        channels: 2,
        samples: [
          MediaSample(data: _b(0, 24), ptsUs: 0, dtsUs: 0, durationUs: 20000, sync: true),
        ],
      ),
    ]);

    test('AVCC CodecPrivate round-trips to neutral Annex-B', () {
      final back = readMatroska(writeMatroska(media));
      final v = back.tracks.firstWhere((t) => t.type == MediaType.video);
      expect(v.codec, 'h264');
      expect(v.samples[0].data, orderedEquals(media.tracks[0].samples[0].data));
    });

    test('WebM → TS transmux produces an h264 + aac TS', () {
      final webm = writeMatroska(media);
      final ts = transmux(webm, to: 'ts');
      final result = probe(ts);
      expect(result.format, 'mpegts');
      expect(result.streams.map((s) => s.codec), containsAll(['h264', 'aac']));
    });
  });
}
