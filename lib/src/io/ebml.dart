/// EBML (Extensible Binary Meta Language) primitives — the substrate for
/// Matroska/WebM. Element IDs and sizes are variable-length integers (vints).
library;

import 'dart:typed_data';

/// A parsed EBML element header with the byte range of its payload.
class EbmlElement {
  final int id; // full ID including its length marker
  final int size; // payload length, or -1 for unknown (streamed) size
  final int dataStart;
  final int dataEnd; // dataStart + size, or the container end for unknown size

  const EbmlElement(this.id, this.size, this.dataStart, this.dataEnd);
}

/// Read an element ID at [pos]; returns (id, byteLength). The marker bits are
/// kept so canonical IDs (e.g. 0x1F43B675) compare directly.
(int, int) readEbmlId(Uint8List d, int pos) {
  final first = d[pos];
  var mask = 0x80;
  var len = 1;
  while (len <= 4 && (first & mask) == 0) {
    mask >>= 1;
    len++;
  }
  var id = first;
  for (var i = 1; i < len; i++) {
    id = (id << 8) | d[pos + i];
  }
  return (id, len);
}

/// Read a size vint at [pos]; returns (size, byteLength). All-ones data means
/// "unknown size" and yields -1.
(int, int) readEbmlSize(Uint8List d, int pos) {
  final first = d[pos];
  var mask = 0x80;
  var len = 1;
  while (len <= 8 && (first & mask) == 0) {
    mask >>= 1;
    len++;
  }
  var value = first & (mask - 1);
  var allOnes = value == (mask - 1);
  for (var i = 1; i < len; i++) {
    value = (value << 8) | d[pos + i];
    if (d[pos + i] != 0xFF) allOnes = false;
  }
  return (allOnes ? -1 : value, len);
}

/// Iterate the EBML elements in `data[start..end)`.
Iterable<EbmlElement> ebmlElements(Uint8List data, int start, int end) sync* {
  var p = start;
  while (p < end) {
    if (p >= data.length) break;
    final (id, idLen) = readEbmlId(data, p);
    final (size, sizeLen) = readEbmlSize(data, p + idLen);
    final dataStart = p + idLen + sizeLen;
    final dataEnd = size < 0 ? end : dataStart + size;
    if (dataEnd > end || dataStart > end) {
      yield EbmlElement(id, end - dataStart, dataStart, end);
      break;
    }
    yield EbmlElement(id, size, dataStart, dataEnd);
    p = dataEnd;
  }
}

/// Read an unsigned big-endian integer from `data[start..end)`.
int ebmlUint(Uint8List data, int start, int end) {
  var v = 0;
  for (var i = start; i < end; i++) {
    v = (v << 8) | data[i];
  }
  return v;
}

/// Read a Matroska float (4- or 8-byte IEEE) from `data[start..end)`.
double ebmlFloat(Uint8List data, int start, int end) {
  final len = end - start;
  final bd = ByteData.sublistView(data, start, end);
  if (len == 4) return bd.getFloat32(0, Endian.big);
  if (len == 8) return bd.getFloat64(0, Endian.big);
  return ebmlUint(data, start, end).toDouble();
}

// ── Writing ──

/// Encode a value as a size vint (minimal length).
Uint8List ebmlSizeBytes(int value) {
  var len = 1;
  while (len < 8 && value >= (1 << (7 * len)) - 1) {
    len++;
  }
  final out = Uint8List(len);
  var v = value;
  for (var i = len - 1; i >= 0; i--) {
    out[i] = v & 0xFF;
    v >>= 8;
  }
  out[0] |= 0x80 >> (len - 1);
  return out;
}

Uint8List _idBytes(int id) {
  final len = (id.bitLength + 7) >> 3;
  final out = Uint8List(len);
  var v = id;
  for (var i = len - 1; i >= 0; i--) {
    out[i] = v & 0xFF;
    v >>= 8;
  }
  return out;
}

/// Build an EBML element: ID + size vint + [data].
Uint8List ebmlElement(int id, List<int> data) {
  final b = BytesBuilder();
  b.add(_idBytes(id));
  b.add(ebmlSizeBytes(data.length));
  b.add(data);
  return b.toBytes();
}

/// Minimal big-endian unsigned integer payload (at least one byte).
Uint8List ebmlUintBytes(int value) {
  if (value == 0) return Uint8List.fromList([0]);
  final len = (value.bitLength + 7) >> 3;
  final out = Uint8List(len);
  var v = value;
  for (var i = len - 1; i >= 0; i--) {
    out[i] = v & 0xFF;
    v >>= 8;
  }
  return out;
}

/// 4-byte big-endian IEEE float payload.
Uint8List ebmlFloatBytes(double value) {
  final bd = ByteData(4)..setFloat32(0, value, Endian.big);
  return bd.buffer.asUint8List();
}
