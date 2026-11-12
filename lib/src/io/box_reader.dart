/// ISO Base Media File Format (ISO/IEC 14496-12) box iteration — the shared
/// substrate for MP4/MOV and fMP4 parsing.
library;

import 'dart:typed_data';

import 'byte_reader.dart';

/// One ISO-BMFF box: its 4-char [type] and the byte range of its payload
/// (header excluded).
class IsoBox {
  final String type;
  final int bodyStart;
  final int bodyEnd;

  const IsoBox(this.type, this.bodyStart, this.bodyEnd);

  int get bodySize => bodyEnd - bodyStart;
}

/// Iterate the boxes contained in `data[start..end)`. Handles 32-bit sizes,
/// 64-bit `largesize` (size == 1) and size == 0 (extends to [end]).
Iterable<IsoBox> isoBoxes(Uint8List data, int start, int end) sync* {
  var p = start;
  while (p + 8 <= end) {
    final r = ByteReader(data, p);
    var size = r.readU32BE();
    final type = r.readFourCC();
    var bodyStart = p + 8;

    if (size == 1) {
      size = r.readU64BE();
      bodyStart = p + 16;
    } else if (size == 0) {
      size = end - p;
    }

    final boxEnd = p + size;
    if (size < 8 || boxEnd > end) break; // malformed / truncated
    yield IsoBox(type, bodyStart, boxEnd);
    p = boxEnd;
  }
}

/// The first child box of [type] within `data[start..end)`, or null.
IsoBox? findBox(Uint8List data, int start, int end, String type) {
  for (final b in isoBoxes(data, start, end)) {
    if (b.type == type) return b;
  }
  return null;
}
