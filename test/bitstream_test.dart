import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

Uint8List _annexb(List<Uint8List> nalus) {
  final b = BytesBuilder();
  for (final n in nalus) {
    b.add(const [0, 0, 0, 1]);
    b.add(n);
  }
  return b.toBytes();
}

void main() {
  final sps = Uint8List.fromList([0x67, 0x42, 0x00, 0x1F, 0xAA, 0xBB]);
  final pps = Uint8List.fromList([0x68, 0xCE, 0x3C, 0x80]);
  final idr = Uint8List.fromList([0x65, 0x11, 0x22, 0x33]);
  final nonIdr = Uint8List.fromList([0x41, 0x44, 0x55]);

  group('NALU helpers', () {
    test('splitAnnexbNalus finds all NALs (3- and 4-byte start codes)', () {
      final buf = BytesBuilder()
        ..add(const [0, 0, 0, 1])
        ..add(sps)
        ..add(const [0, 0, 1])
        ..add(idr);
      final nalus = splitAnnexbNalus(buf.toBytes());
      expect(nalus, hasLength(2));
      expect(nalType(nalus[0]), nalSps);
      expect(nalType(nalus[1]), nalIdr);
    });

    test('annexbToAvccSample drops SPS/PPS; avccToAnnexb restores VCL', () {
      final au = _annexb([sps, pps, idr]);
      final avcc = annexbToAvccSample(au);
      // only the IDR survives, 4-byte length prefixed
      final back = avccToAnnexb(avcc);
      expect(splitAnnexbNalus(back).map(nalType), [nalIdr]);
    });

    test('buildAvcC / parseAvcC round trip', () {
      final avcC = buildAvcC([sps], [pps]);
      final parsed = parseAvcC(avcC);
      expect(parsed.sps.single, orderedEquals(sps));
      expect(parsed.pps.single, orderedEquals(pps));
    });

    test('splitParamSets separates config from VCL', () {
      final au = _annexb([sps, pps, idr]);
      final split = splitParamSets(au);
      expect(split.avcC, isNotNull);
      expect(parseAvcC(split.avcC!).sps.single, orderedEquals(sps));
      expect(splitAnnexbNalus(split.vclAnnexb).map(nalType), [nalIdr]);
    });

    test('annexbHasIdr', () {
      expect(annexbHasIdr(_annexb([idr])), isTrue);
      expect(annexbHasIdr(_annexb([nonIdr])), isFalse);
    });
  });

  group('ADTS / ASC helpers', () {
    test('buildAsc / parseAsc for 48k stereo', () {
      final asc = buildAsc(sampleRate: 48000, channels: 2);
      final info = parseAsc(asc);
      expect(info.audioObjectType, 2);
      expect(info.sampleRate, 48000);
      expect(info.channelConfig, 2);
    });

    test('wrapAdts / parseAdts round trip', () {
      final asc = buildAsc(sampleRate: 44100, channels: 1);
      final raw = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7]);
      final frame = wrapAdts(raw, asc);
      final parsed = parseAdts(frame)!;
      expect(parsed.payload, orderedEquals(raw));
      expect(parseAsc(parsed.asc).sampleRate, 44100);
      expect(parsed.frameLength, frame.length);
    });
  });
}
