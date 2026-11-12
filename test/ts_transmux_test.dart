import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Uint8List _annexb(List<List<int>> nalus) {
  final b = BytesBuilder();
  for (final n in nalus) {
    b.add(const [0, 0, 0, 1]);
    b.add(n);
  }
  return b.toBytes();
}

MediaFile _sampleMedia() {
  final sps = [0x67, 0x42, 0x00, 0x1F, 0xAA, 0xBB];
  final pps = [0x68, 0xCE, 0x3C, 0x80];
  final avcC = buildAvcC([Uint8List.fromList(sps)], [Uint8List.fromList(pps)]);

  final idrAu = _annexb([
    [0x65, ...List<int>.filled(20, 0x11)]
  ]);
  final deltaAu = _annexb([
    [0x41, ...List<int>.filled(400, 0x22)] // large → spans multiple TS packets
  ]);

  final video = MediaTrack(
    type: MediaType.video,
    codec: 'h264',
    config: avcC,
    width: 320,
    height: 240,
    samples: [
      MediaSample(data: idrAu, ptsUs: 0, dtsUs: 0, durationUs: 33333, sync: true),
      MediaSample(data: deltaAu, ptsUs: 33333, dtsUs: 33333, durationUs: 33333, sync: false),
    ],
  );

  final asc = buildAsc(sampleRate: 48000, channels: 2);
  final audio = MediaTrack(
    type: MediaType.audio,
    codec: 'aac',
    config: asc,
    sampleRate: 48000,
    channels: 2,
    samples: [
      for (var i = 0; i < 3; i++)
        MediaSample(
          data: Uint8List.fromList(List<int>.generate(30, (j) => (i * 7 + j) & 0xFF)),
          ptsUs: i * 21333,
          dtsUs: i * 21333,
          durationUs: 21333,
          sync: true,
        ),
    ],
  );

  return MediaFile([video, audio]);
}

void main() {
  group('MPEG-TS self round trip', () {
    final media = _sampleMedia();
    final ts = writeTs(media);
    final back = readTs(ts);

    test('packets are 188-byte aligned and sync-locked', () {
      expect(ts.length % 188, 0);
      for (var i = 0; i < ts.length; i += 188) {
        expect(ts[i], 0x47);
      }
    });

    test('recovers video track + samples through PES reassembly', () {
      final v = back.tracks.firstWhere((t) => t.type == MediaType.video);
      expect(v.codec, 'h264');
      expect(v.config, isNotNull);
      expect(parseAvcC(v.config!).sps, isNotEmpty);
      expect(v.samples, hasLength(2));
      expect(v.samples[0].sync, isTrue);
      expect(v.samples[1].sync, isFalse);
      // VCL bytes survive (large delta AU crossed packet boundaries).
      expect(v.samples[1].data, orderedEquals(media.tracks[0].samples[1].data));
      expect(v.samples[0].ptsUs, 0);
      expect(v.samples[1].dtsUs, 33333);
    });

    test('recovers audio track via ADTS', () {
      final a = back.tracks.firstWhere((t) => t.type == MediaType.audio);
      expect(a.codec, 'aac');
      expect(a.sampleRate, 48000);
      expect(a.channels, 2);
      expect(a.samples, hasLength(3));
      expect(a.samples[2].data, orderedEquals(media.tracks[1].samples[2].data));
    });
  });

  group('transmux MP4 ⇄ TS (no re-encode)', () {
    test('MP4 → TS → MP4 preserves codecs and sample bytes', () {
      final media = _sampleMedia();
      final mp4 = mediaToMp4(media);

      final ts = transmux(mp4, to: 'ts');
      expect(probe(ts).format, 'mpegts');

      final mp4b = transmux(ts, to: 'mp4');
      final back = mp4ToMedia(readMp4(mp4b));

      final v = back.tracks.firstWhere((t) => t.type == MediaType.video);
      final a = back.tracks.firstWhere((t) => t.type == MediaType.audio);
      expect(v.codec, 'h264');
      expect(a.codec, 'aac');
      // The VCL access-unit bytes survive the full MP4→TS→MP4 trip.
      expect(v.samples[1].data, orderedEquals(media.tracks[0].samples[1].data));
      expect(a.samples[0].data, orderedEquals(media.tracks[1].samples[0].data));
    });

    test('probe reports MP4 produced from TS', () {
      final ts = writeTs(_sampleMedia());
      final mp4 = transmux(ts, to: 'mp4');
      final result = probe(mp4);
      expect(result.format, 'mp4');
      expect(result.streams.map((s) => s.type), containsAll(['video', 'audio']));
    });
  });
}
