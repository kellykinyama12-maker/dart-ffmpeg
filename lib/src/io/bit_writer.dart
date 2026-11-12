/// MSB-first bit writer, for codec bitstream serialization (FLAC, etc.).
library;

import 'dart:typed_data';

class BitWriter {
  final BytesBuilder _out = BytesBuilder();
  int _acc = 0; // current partial byte, MSB-aligned
  int _nbits = 0; // bits currently in [_acc] (0..7)

  int get bitLength => _out.length * 8 + _nbits;

  void writeBit(int b) {
    _acc = (_acc << 1) | (b & 1);
    _nbits++;
    if (_nbits == 8) {
      _out.addByte(_acc & 0xFF);
      _acc = 0;
      _nbits = 0;
    }
  }

  /// Write the low [n] bits of [value], MSB first (n = 0..32).
  void writeBits(int value, int n) {
    for (var i = n - 1; i >= 0; i--) {
      writeBit((value >> i) & 1);
    }
  }

  /// Write a signed value in [n]-bit two's complement.
  void writeSigned(int value, int n) => writeBits(value & ((1 << n) - 1), n);

  /// FLAC unary: [q] zero bits followed by a terminating 1 bit.
  void writeUnary(int q) {
    for (var i = 0; i < q; i++) {
      writeBit(0);
    }
    writeBit(1);
  }

  /// Pad with zero bits to the next byte boundary.
  void byteAlign() {
    while (_nbits != 0) {
      writeBit(0);
    }
  }

  void writeByte(int b) {
    if (_nbits == 0) {
      _out.addByte(b & 0xFF);
    } else {
      writeBits(b & 0xFF, 8);
    }
  }

  /// Finish (byte-aligning with zero padding) and return the bytes.
  Uint8List toBytes() {
    byteAlign();
    return _out.toBytes();
  }
}
