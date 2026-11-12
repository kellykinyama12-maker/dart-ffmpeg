/// Sequential reader over a byte buffer with big/little-endian helpers.
///
/// The parsing foundation for every demuxer. Numeric reads advance
/// [position]; bounds are checked and throw [RangeError] past the end.
library;

import 'dart:convert';
import 'dart:typed_data';

class ByteReader {
  final Uint8List _d;
  final ByteData _view;
  int _pos;

  ByteReader(Uint8List data, [int position = 0])
      : _d = data,
        _view = ByteData.view(data.buffer, data.offsetInBytes, data.lengthInBytes),
        _pos = position;

  int get position => _pos;
  set position(int p) => seek(p);
  int get length => _d.length;
  int get remaining => _d.length - _pos;
  bool get hasMore => _pos < _d.length;

  void seek(int p) {
    if (p < 0 || p > _d.length) {
      throw RangeError.range(p, 0, _d.length, 'position');
    }
    _pos = p;
  }

  void skip(int n) => seek(_pos + n);

  void _need(int n) {
    if (_pos + n > _d.length) {
      throw RangeError('ByteReader: need $n bytes at $_pos but only $remaining remain');
    }
  }

  int readU8() {
    _need(1);
    return _d[_pos++];
  }

  int readU16LE() {
    _need(2);
    final v = _view.getUint16(_pos, Endian.little);
    _pos += 2;
    return v;
  }

  int readU16BE() {
    _need(2);
    final v = _view.getUint16(_pos, Endian.big);
    _pos += 2;
    return v;
  }

  int readS16LE() {
    _need(2);
    final v = _view.getInt16(_pos, Endian.little);
    _pos += 2;
    return v;
  }

  int readS16BE() {
    _need(2);
    final v = _view.getInt16(_pos, Endian.big);
    _pos += 2;
    return v;
  }

  int readU24LE() {
    _need(3);
    final a = _d[_pos], b = _d[_pos + 1], c = _d[_pos + 2];
    _pos += 3;
    return a | (b << 8) | (c << 16);
  }

  int readU24BE() {
    _need(3);
    final a = _d[_pos], b = _d[_pos + 1], c = _d[_pos + 2];
    _pos += 3;
    return (a << 16) | (b << 8) | c;
  }

  int readU32LE() {
    _need(4);
    final v = _view.getUint32(_pos, Endian.little);
    _pos += 4;
    return v;
  }

  int readU32BE() {
    _need(4);
    final v = _view.getUint32(_pos, Endian.big);
    _pos += 4;
    return v;
  }

  int readS32LE() {
    _need(4);
    final v = _view.getInt32(_pos, Endian.little);
    _pos += 4;
    return v;
  }

  int readS32BE() {
    _need(4);
    final v = _view.getInt32(_pos, Endian.big);
    _pos += 4;
    return v;
  }

  /// 64-bit reads. Values above 2^63-1 come back negative on the VM.
  int readU64LE() {
    _need(8);
    final v = _view.getUint64(_pos, Endian.little);
    _pos += 8;
    return v;
  }

  int readU64BE() {
    _need(8);
    final v = _view.getUint64(_pos, Endian.big);
    _pos += 8;
    return v;
  }

  double readF32LE() {
    _need(4);
    final v = _view.getFloat32(_pos, Endian.little);
    _pos += 4;
    return v;
  }

  double readF64LE() {
    _need(8);
    final v = _view.getFloat64(_pos, Endian.little);
    _pos += 8;
    return v;
  }

  /// A view (no copy) of the next [n] bytes.
  Uint8List readBytes(int n) {
    _need(n);
    final out = Uint8List.sublistView(_d, _pos, _pos + n);
    _pos += n;
    return out;
  }

  /// A view of the next [n] bytes without advancing.
  Uint8List peekBytes(int n) {
    _need(n);
    return Uint8List.sublistView(_d, _pos, _pos + n);
  }

  String readAscii(int n) => ascii.decode(readBytes(n));

  /// A 4-byte ASCII FourCC/box type (e.g. 'RIFF', 'moov').
  String readFourCC() => readAscii(4);
}
