/// Growable byte-buffer writer with big/little-endian helpers.
///
/// The serialization foundation for every muxer.
library;

import 'dart:convert';
import 'dart:typed_data';

class ByteWriter {
  Uint8List _buf;
  int _len = 0;

  ByteWriter([int initialCapacity = 256]) : _buf = Uint8List(initialCapacity);

  int get length => _len;

  void _ensure(int extra) {
    final need = _len + extra;
    if (need <= _buf.length) return;
    var cap = _buf.length * 2;
    while (cap < need) {
      cap *= 2;
    }
    final grown = Uint8List(cap)..setRange(0, _len, _buf);
    _buf = grown;
  }

  void writeU8(int v) {
    _ensure(1);
    _buf[_len++] = v & 0xFF;
  }

  void writeU16LE(int v) {
    _ensure(2);
    _buf[_len++] = v & 0xFF;
    _buf[_len++] = (v >> 8) & 0xFF;
  }

  void writeU16BE(int v) {
    _ensure(2);
    _buf[_len++] = (v >> 8) & 0xFF;
    _buf[_len++] = v & 0xFF;
  }

  void writeU24LE(int v) {
    _ensure(3);
    _buf[_len++] = v & 0xFF;
    _buf[_len++] = (v >> 8) & 0xFF;
    _buf[_len++] = (v >> 16) & 0xFF;
  }

  void writeU24BE(int v) {
    _ensure(3);
    _buf[_len++] = (v >> 16) & 0xFF;
    _buf[_len++] = (v >> 8) & 0xFF;
    _buf[_len++] = v & 0xFF;
  }

  void writeU32LE(int v) {
    _ensure(4);
    _buf[_len++] = v & 0xFF;
    _buf[_len++] = (v >> 8) & 0xFF;
    _buf[_len++] = (v >> 16) & 0xFF;
    _buf[_len++] = (v >> 24) & 0xFF;
  }

  void writeU32BE(int v) {
    _ensure(4);
    _buf[_len++] = (v >> 24) & 0xFF;
    _buf[_len++] = (v >> 16) & 0xFF;
    _buf[_len++] = (v >> 8) & 0xFF;
    _buf[_len++] = v & 0xFF;
  }

  void writeU64BE(int v) {
    _ensure(8);
    for (var shift = 56; shift >= 0; shift -= 8) {
      _buf[_len++] = (v >> shift) & 0xFF;
    }
  }

  void writeU64LE(int v) {
    _ensure(8);
    for (var shift = 0; shift <= 56; shift += 8) {
      _buf[_len++] = (v >> shift) & 0xFF;
    }
  }

  void writeF32LE(double v) {
    _ensure(4);
    final bd = ByteData(4)..setFloat32(0, v, Endian.little);
    for (var i = 0; i < 4; i++) {
      _buf[_len++] = bd.getUint8(i);
    }
  }

  void writeBytes(List<int> bytes) {
    _ensure(bytes.length);
    _buf.setRange(_len, _len + bytes.length, bytes);
    _len += bytes.length;
  }

  void writeAscii(String s) => writeBytes(ascii.encode(s));

  /// A 4-byte ASCII FourCC/box type; must be exactly 4 chars.
  void writeFourCC(String fourcc) {
    if (fourcc.length != 4) {
      throw ArgumentError('FourCC must be 4 chars: "$fourcc"');
    }
    writeAscii(fourcc);
  }

  /// Patch a previously written big-endian u32 at absolute [offset] (used for
  /// back-filling chunk/box sizes once the body length is known).
  void patchU32BE(int offset, int v) {
    _buf[offset] = (v >> 24) & 0xFF;
    _buf[offset + 1] = (v >> 16) & 0xFF;
    _buf[offset + 2] = (v >> 8) & 0xFF;
    _buf[offset + 3] = v & 0xFF;
  }

  void patchU32LE(int offset, int v) {
    _buf[offset] = v & 0xFF;
    _buf[offset + 1] = (v >> 8) & 0xFF;
    _buf[offset + 2] = (v >> 16) & 0xFF;
    _buf[offset + 3] = (v >> 24) & 0xFF;
  }

  /// A copy of the bytes written so far.
  Uint8List toBytes() => Uint8List.fromList(Uint8List.sublistView(_buf, 0, _len));
}
