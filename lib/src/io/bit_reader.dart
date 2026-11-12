/// MSB-first bit reader over a byte buffer, for codec bitstream parsing
/// (AAC/MP3/FLAC headers, Exp-Golomb, etc.).
library;

import 'dart:typed_data';

class BitReader {
  final Uint8List _d;
  int _bitPos; // absolute bit offset from the start of the buffer

  BitReader(Uint8List data, [int byteOffset = 0])
      : _d = data,
        _bitPos = byteOffset * 8;

  int get bitPosition => _bitPos;
  int get bytePosition => _bitPos >> 3;
  int get remainingBits => _d.length * 8 - _bitPos;
  bool get isByteAligned => (_bitPos & 7) == 0;

  /// Read a single bit (0 or 1), MSB first.
  int readBit() {
    if (_bitPos >= _d.length * 8) {
      throw RangeError('BitReader: past end of buffer');
    }
    final byte = _d[_bitPos >> 3];
    final bit = 7 - (_bitPos & 7);
    _bitPos++;
    return (byte >> bit) & 1;
  }

  /// Read [n] bits (0..32) as an unsigned big-endian integer.
  int readBits(int n) {
    if (n < 0 || n > 32) {
      throw ArgumentError('BitReader.readBits: n must be 0..32 (got $n)');
    }
    var v = 0;
    for (var i = 0; i < n; i++) {
      v = (v << 1) | readBit();
    }
    return v;
  }

  /// Peek [n] bits without advancing.
  int peekBits(int n) {
    final save = _bitPos;
    final v = readBits(n);
    _bitPos = save;
    return v;
  }

  /// Skip [n] bits.
  void skipBits(int n) => _bitPos += n;

  /// Advance to the next byte boundary (no-op if already aligned).
  void byteAlign() {
    if (!isByteAligned) {
      _bitPos = (_bitPos + 7) & ~7;
    }
  }
}
