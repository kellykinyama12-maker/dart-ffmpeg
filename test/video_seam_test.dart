import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

/// A trivial decoder that treats a sample's bytes as the frame's I420 buffer.
class _FakeDecoder implements VideoDecoderBackend {
  int _w = 0, _h = 0;
  @override
  void configure({required String codec, Uint8List? config, int? width, int? height}) {
    _w = width ?? 0;
    _h = height ?? 0;
  }

  @override
  List<RawVideoFrame> decode(MediaSample sample) => [
        RawVideoFrame(
            i420: sample.data,
            width: _w,
            height: _h,
            ptsUs: sample.ptsUs,
            durationUs: sample.durationUs),
      ];

  @override
  List<RawVideoFrame> flush() => const [];
  @override
  void close() {}
}

/// A trivial encoder that passes the I420 bytes straight through.
class _FakeEncoder implements VideoEncoderBackend {
  @override
  Uint8List? config = Uint8List.fromList([1, 2, 3]);

  @override
  void configure({required String codec, required int width, required int height, int? bitrate, num? frameRate}) {}

  @override
  List<EncodedSample> encode(RawVideoFrame frame) => [
        EncodedSample(
            data: frame.i420,
            ptsUs: frame.ptsUs,
            dtsUs: frame.ptsUs,
            durationUs: frame.durationUs,
            sync: true),
      ];

  @override
  List<EncodedSample> flush() => const [];
  @override
  void close() {}
}

void main() {
  group('video transcode seam', () {
    test('transcodeVideoTrack pipes samples through decoder → encoder', () {
      final track = MediaTrack(
        type: MediaType.video,
        codec: 'h264',
        config: Uint8List.fromList([9, 9]),
        width: 320,
        height: 240,
        samples: [
          MediaSample(data: Uint8List.fromList([1, 2, 3, 4]), ptsUs: 0, dtsUs: 0, durationUs: 33000, sync: true),
          MediaSample(data: Uint8List.fromList([5, 6, 7, 8]), ptsUs: 33000, dtsUs: 33000, durationUs: 33000, sync: false),
        ],
      );

      final out = transcodeVideoTrack(
        track,
        decoder: _FakeDecoder(),
        encoder: _FakeEncoder(),
        toCodec: 'vp9',
      );

      expect(out.codec, 'vp9');
      expect(out.width, 320);
      expect(out.config, orderedEquals([1, 2, 3])); // from the encoder
      expect(out.samples, hasLength(2));
      expect(out.samples[0].data, orderedEquals([1, 2, 3, 4]));
      expect(out.samples[1].ptsUs, 33000);
    });

    test('rejects a non-video track', () {
      final audio = MediaTrack(type: MediaType.audio, codec: 'aac', config: null, samples: const []);
      expect(
        () => transcodeVideoTrack(audio, decoder: _FakeDecoder(), encoder: _FakeEncoder(), toCodec: 'vp9'),
        throwsArgumentError,
      );
    });
  });
}
