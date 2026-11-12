import 'dart:typed_data';

import 'package:dart_ffmpeg/dart_ffmpeg.dart';
import 'package:test/test.dart';

void main() {
  group('ByteReader', () {
    test('reads BE/LE integers and advances position', () {
      final r = ByteReader(Uint8List.fromList([0x12, 0x34, 0x56, 0x78, 0x9A]));
      expect(r.readU16BE(), 0x1234);
      expect(r.readU16LE(), 0x7856);
      expect(r.position, 4);
      expect(r.readU8(), 0x9A);
      expect(r.hasMore, isFalse);
    });

    test('readU32BE/LE and FourCC', () {
      final r = ByteReader(Uint8List.fromList([
        0x00, 0x00, 0x01, 0x00, // 256 BE
        0x52, 0x49, 0x46, 0x46, // RIFF
      ]));
      expect(r.readU32BE(), 256);
      expect(r.readFourCC(), 'RIFF');
    });

    test('readS16 handles negatives', () {
      final r = ByteReader(Uint8List.fromList([0xFF, 0xFF]));
      expect(r.readS16LE(), -1);
    });

    test('throws past the end', () {
      final r = ByteReader(Uint8List.fromList([0x01]));
      expect(() => r.readU16BE(), throwsRangeError);
    });
  });

  group('ByteWriter', () {
    test('round-trips through ByteReader', () {
      final w = ByteWriter()
        ..writeU16BE(0x1234)
        ..writeU32LE(0xDEADBEEF)
        ..writeFourCC('data');
      final r = ByteReader(w.toBytes());
      expect(r.readU16BE(), 0x1234);
      expect(r.readU32LE(), 0xDEADBEEF);
      expect(r.readFourCC(), 'data');
    });

    test('patchU32BE back-fills a size field', () {
      final w = ByteWriter()..writeFourCC('box ');
      final sizeOffset = w.length;
      w.writeU32BE(0); // placeholder
      w.writeBytes([1, 2, 3, 4]);
      w.patchU32BE(sizeOffset, 4);
      final r = ByteReader(w.toBytes());
      expect(r.readFourCC(), 'box ');
      expect(r.readU32BE(), 4);
    });
  });

  group('BitReader', () {
    test('reads MSB-first bits and fields', () {
      // 1011_0010 0100_0000
      final r = BitReader(Uint8List.fromList([0xB2, 0x40]));
      expect(r.readBit(), 1);
      expect(r.readBits(3), 0x3); // 011
      expect(r.readBits(4), 0x2); // 0010
      expect(r.bitPosition, 8);
      expect(r.readBits(2), 0x1); // 01
    });

    test('byteAlign advances to the next boundary', () {
      final r = BitReader(Uint8List.fromList([0xFF, 0x0F]));
      r.readBits(3);
      r.byteAlign();
      expect(r.isByteAligned, isTrue);
      expect(r.bytePosition, 1);
      expect(r.readBits(8), 0x0F);
    });
  });
}
