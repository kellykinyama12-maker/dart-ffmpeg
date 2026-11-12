/// FLAC decode and encode (pure Dart, bit-exact lossless).
///
/// Decoder: full subframe support — CONSTANT / VERBATIM / FIXED / LPC, Rice
/// residuals (4- and 5-bit params + escape), and stereo decorrelation
/// (left/side, right/side, mid/side). Encoder: FIXED predictors with Rice
/// (partition order 0), independent channels — a valid FLAC subset.
library;

import 'dart:typed_data';

import '../io/bit_reader.dart';
import '../io/bit_writer.dart';

class FlacAudio {
  final int sampleRate;
  final int channels;
  final int bitsPerSample;
  final int totalSamples;
  final List<Int32List> planes; // per-channel signed samples

  FlacAudio({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.totalSamples,
    required this.planes,
  });

  /// Interleave to PCM16 (only valid for 16-bit content).
  Int16List toInterleavedInt16() {
    final frames = planes.isEmpty ? 0 : planes[0].length;
    final out = Int16List(frames * channels);
    for (var i = 0; i < frames; i++) {
      for (var c = 0; c < channels; c++) {
        out[i * channels + c] = planes[c][i];
      }
    }
    return out;
  }
}

int _readSigned(BitReader br, int n) {
  if (n == 0) return 0;
  var v = br.readBits(n);
  if (v & (1 << (n - 1)) != 0) v -= (1 << n);
  return v;
}

// ══ Decode ══

FlacAudio decodeFlac(Uint8List data) {
  if (data.length < 4 ||
      data[0] != 0x66 || data[1] != 0x4C || data[2] != 0x61 || data[3] != 0x43) {
    throw const FormatException('decodeFlac: not a fLaC stream');
  }

  var pos = 4;
  var sampleRate = 0, channels = 0, bitsPerSample = 0, totalSamples = 0;
  var last = false;
  while (!last && pos + 4 <= data.length) {
    final header = data[pos++];
    last = (header & 0x80) != 0;
    final type = header & 0x7F;
    final len = (data[pos] << 16) | (data[pos + 1] << 8) | data[pos + 2];
    pos += 3;
    if (type == 0) {
      final br = BitReader(data, pos);
      br.readBits(16); // min block
      br.readBits(16); // max block
      br.readBits(24); // min frame
      br.readBits(24); // max frame
      sampleRate = br.readBits(20);
      channels = br.readBits(3) + 1;
      bitsPerSample = br.readBits(5) + 1;
      final totHi = br.readBits(4);
      final totLo = br.readBits(32);
      totalSamples = (totHi << 32) | totLo;
    }
    pos += len;
  }
  if (channels == 0) {
    throw const FormatException('decodeFlac: missing STREAMINFO');
  }

  final planes = List<List<int>>.generate(channels, (_) => <int>[]);
  final br = BitReader(data, pos);
  while (true) {
    br.byteAlign();
    if (br.remainingBits < 16) break;
    if (!_decodeFrame(br, planes, sampleRate, bitsPerSample)) break;
    if (totalSamples > 0 && planes[0].length >= totalSamples) break;
  }

  final n = totalSamples > 0 ? totalSamples : (planes.isEmpty ? 0 : planes[0].length);
  return FlacAudio(
    sampleRate: sampleRate,
    channels: channels,
    bitsPerSample: bitsPerSample,
    totalSamples: n,
    planes: [for (final p in planes) Int32List.fromList(p.length > n ? p.sublist(0, n) : p)],
  );
}

bool _decodeFrame(BitReader br, List<List<int>> planes, int streamRate, int streamBps) {
  final sync = br.readBits(14);
  if (sync != 0x3FFE) return false;
  br.readBit(); // reserved
  br.readBit(); // blocking strategy
  final bsBits = br.readBits(4);
  final srBits = br.readBits(4);
  final chAssign = br.readBits(4);
  final ssBits = br.readBits(3);
  br.readBit(); // reserved

  _skipUtf8Number(br);

  int blockSize;
  if (bsBits == 0x6) {
    blockSize = br.readBits(8) + 1;
  } else if (bsBits == 0x7) {
    blockSize = br.readBits(16) + 1;
  } else if (bsBits == 0x1) {
    blockSize = 192;
  } else if (bsBits >= 0x2 && bsBits <= 0x5) {
    blockSize = 576 << (bsBits - 2);
  } else {
    blockSize = 256 << (bsBits - 8);
  }

  if (srBits == 0xC) {
    br.readBits(8);
  } else if (srBits == 0xD || srBits == 0xE) {
    br.readBits(16);
  }

  final sampleBits = _sampleSize(ssBits, streamBps);
  br.readBits(8); // CRC-8 (not verified)

  final chCount = chAssign < 8 ? chAssign + 1 : 2;
  final sub = <Int32List>[];
  for (var i = 0; i < chCount; i++) {
    var cbps = sampleBits;
    if ((chAssign == 8 && i == 1) || (chAssign == 9 && i == 0) || (chAssign == 10 && i == 1)) {
      cbps++; // side channel carries one extra bit
    }
    sub.add(_decodeSubframe(br, blockSize, cbps));
  }

  _applyChannelAssignment(chAssign, sub);
  for (var c = 0; c < planes.length && c < sub.length; c++) {
    planes[c].addAll(sub[c]);
  }

  br.byteAlign();
  br.readBits(16); // CRC-16 (not verified)
  return true;
}

void _skipUtf8Number(BitReader br) {
  final b0 = br.readBits(8);
  int cont;
  if (b0 < 0x80) {
    cont = 0;
  } else if (b0 & 0xE0 == 0xC0) {
    cont = 1;
  } else if (b0 & 0xF0 == 0xE0) {
    cont = 2;
  } else if (b0 & 0xF8 == 0xF0) {
    cont = 3;
  } else if (b0 & 0xFC == 0xF8) {
    cont = 4;
  } else {
    cont = 5;
  }
  for (var i = 0; i < cont; i++) {
    br.readBits(8);
  }
}

int _sampleSize(int ssBits, int streamBps) {
  switch (ssBits) {
    case 1:
      return 8;
    case 2:
      return 12;
    case 4:
      return 16;
    case 5:
      return 20;
    case 6:
      return 24;
    default:
      return streamBps;
  }
}

Int32List _decodeSubframe(BitReader br, int n, int bps) {
  br.readBit(); // mandatory 0
  final type = br.readBits(6);
  final wastedFlag = br.readBit();
  var wasted = 0;
  if (wastedFlag == 1) {
    var z = 0;
    while (br.readBit() == 0) {
      z++;
    }
    wasted = z + 1;
  }
  final effBps = bps - wasted;

  Int32List out;
  if (type == 0) {
    final v = _readSigned(br, effBps);
    out = Int32List(n)..fillRange(0, n, v);
  } else if (type == 1) {
    out = Int32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = _readSigned(br, effBps);
    }
  } else if (type >= 8 && type <= 12) {
    out = _decodeFixed(br, n, type - 8, effBps);
  } else if (type >= 32) {
    out = _decodeLpc(br, n, type - 31, effBps);
  } else {
    throw FormatException('FLAC: reserved subframe type $type');
  }

  if (wasted > 0) {
    for (var i = 0; i < n; i++) {
      out[i] <<= wasted;
    }
  }
  return out;
}

Int32List _decodeFixed(BitReader br, int n, int order, int bps) {
  final out = Int32List(n);
  for (var i = 0; i < order; i++) {
    out[i] = _readSigned(br, bps);
  }
  final res = _decodeResidual(br, n, order);
  for (var i = order; i < n; i++) {
    int pred;
    switch (order) {
      case 0:
        pred = 0;
      case 1:
        pred = out[i - 1];
      case 2:
        pred = 2 * out[i - 1] - out[i - 2];
      case 3:
        pred = 3 * out[i - 1] - 3 * out[i - 2] + out[i - 3];
      default:
        pred = 4 * out[i - 1] - 6 * out[i - 2] + 4 * out[i - 3] - out[i - 4];
    }
    out[i] = res[i] + pred;
  }
  return out;
}

Int32List _decodeLpc(BitReader br, int n, int order, int bps) {
  final out = Int32List(n);
  for (var i = 0; i < order; i++) {
    out[i] = _readSigned(br, bps);
  }
  final precision = br.readBits(4) + 1;
  final shift = _readSigned(br, 5);
  final coef = List<int>.generate(order, (_) => _readSigned(br, precision));
  final res = _decodeResidual(br, n, order);
  for (var i = order; i < n; i++) {
    var sum = 0;
    for (var j = 0; j < order; j++) {
      sum += coef[j] * out[i - 1 - j];
    }
    out[i] = res[i] + (shift >= 0 ? (sum >> shift) : (sum << -shift));
  }
  return out;
}

Int32List _decodeResidual(BitReader br, int blockSize, int order) {
  final method = br.readBits(2);
  final paramBits = method == 0 ? 4 : 5;
  final escape = method == 0 ? 0xF : 0x1F;
  final partitionOrder = br.readBits(4);
  final partitions = 1 << partitionOrder;
  final res = Int32List(blockSize);

  var idx = order;
  for (var p = 0; p < partitions; p++) {
    final count = (blockSize >> partitionOrder) - (p == 0 ? order : 0);
    final param = br.readBits(paramBits);
    if (param == escape) {
      final rawBits = br.readBits(5);
      for (var i = 0; i < count; i++) {
        res[idx++] = rawBits == 0 ? 0 : _readSigned(br, rawBits);
      }
    } else {
      for (var i = 0; i < count; i++) {
        var q = 0;
        while (br.readBit() == 0) {
          q++;
        }
        final r = param > 0 ? br.readBits(param) : 0;
        final folded = (q << param) | r;
        res[idx++] = (folded >> 1) ^ -(folded & 1);
      }
    }
  }
  return res;
}

void _applyChannelAssignment(int chAssign, List<Int32List> sub) {
  if (chAssign < 8 || sub.length < 2) return;
  final a = sub[0], b = sub[1];
  final n = a.length;
  if (chAssign == 8) {
    // left/side: ch0 = left, ch1 = side (= left - right)
    for (var i = 0; i < n; i++) {
      b[i] = a[i] - b[i];
    }
  } else if (chAssign == 9) {
    // right/side: ch0 = side, ch1 = right
    for (var i = 0; i < n; i++) {
      a[i] = b[i] + a[i];
    }
  } else if (chAssign == 10) {
    // mid/side: ch0 = mid, ch1 = side
    for (var i = 0; i < n; i++) {
      final side = b[i];
      var mid = (a[i] << 1) | (side & 1);
      a[i] = (mid + side) >> 1;
      b[i] = (mid - side) >> 1;
    }
  }
}

// ══ Encode (FIXED predictors, Rice, independent channels) ══

Uint8List encodeFlac({
  required List<Int32List> planes,
  required int sampleRate,
  int bitsPerSample = 16,
  int blockSize = 4096,
}) {
  if (planes.isEmpty) {
    throw ArgumentError('encodeFlac: at least one channel required');
  }
  final channels = planes.length;
  final total = planes[0].length;

  final out = BytesBuilder();
  out.add(const [0x66, 0x4C, 0x61, 0x43]); // fLaC

  final si = BitWriter();
  si.writeBits(blockSize, 16);
  si.writeBits(blockSize, 16);
  si.writeBits(0, 24); // min frame size (unknown)
  si.writeBits(0, 24); // max frame size (unknown)
  si.writeBits(sampleRate, 20);
  si.writeBits(channels - 1, 3);
  si.writeBits(bitsPerSample - 1, 5);
  si.writeBits((total >> 32) & 0xF, 4);
  si.writeBits(total & 0xFFFFFFFF, 32);
  for (var i = 0; i < 16; i++) {
    si.writeBits(0, 8); // MD5 (zero = unset)
  }
  final siBytes = si.toBytes();
  out.addByte(0x80); // last-metadata-block + type 0
  out.addByte((siBytes.length >> 16) & 0xFF);
  out.addByte((siBytes.length >> 8) & 0xFF);
  out.addByte(siBytes.length & 0xFF);
  out.add(siBytes);

  var frameNum = 0;
  for (var start = 0; start < total; start += blockSize) {
    final n = start + blockSize <= total ? blockSize : total - start;
    out.add(_encodeFrame(planes, start, n, channels, bitsPerSample, frameNum));
    frameNum++;
  }
  return out.toBytes();
}

/// Encode interleaved PCM16 directly.
Uint8List encodeFlacInt16({
  required Int16List interleaved,
  required int sampleRate,
  required int channels,
  int blockSize = 4096,
}) {
  final frames = interleaved.length ~/ channels;
  final planes = List<Int32List>.generate(channels, (_) => Int32List(frames));
  for (var i = 0; i < frames; i++) {
    for (var c = 0; c < channels; c++) {
      planes[c][i] = interleaved[i * channels + c];
    }
  }
  return encodeFlac(
      planes: planes, sampleRate: sampleRate, bitsPerSample: 16, blockSize: blockSize);
}

Uint8List _encodeFrame(
    List<Int32List> planes, int start, int n, int channels, int bps, int frameNum) {
  final header = BitWriter();
  header.writeBits(0x3FFE, 14); // sync
  header.writeBit(0); // reserved
  header.writeBit(0); // fixed blocking strategy
  header.writeBits(0x7, 4); // block size: 16-bit follows
  header.writeBits(0x0, 4); // sample rate from STREAMINFO
  header.writeBits(channels - 1, 4); // independent channels
  header.writeBits(0x0, 3); // sample size from STREAMINFO
  header.writeBit(0); // reserved
  _writeUtf8Number(header, frameNum);
  header.writeBits(n - 1, 16);
  final headerBytes = header.toBytes();
  final crc8 = _crc8(headerBytes);

  final frame = BitWriter();
  for (final b in headerBytes) {
    frame.writeByte(b);
  }
  frame.writeByte(crc8);
  for (var c = 0; c < channels; c++) {
    _encodeSubframe(frame, planes[c], start, n, bps);
  }
  final frameBytes = frame.toBytes();
  final crc16 = _crc16(frameBytes);

  final out = BytesBuilder();
  out.add(frameBytes);
  out.addByte((crc16 >> 8) & 0xFF);
  out.addByte(crc16 & 0xFF);
  return out.toBytes();
}

void _encodeSubframe(BitWriter bw, Int32List plane, int start, int n, int bps) {
  var constant = true;
  for (var i = 1; i < n; i++) {
    if (plane[start + i] != plane[start]) {
      constant = false;
      break;
    }
  }
  if (constant) {
    bw.writeBit(0);
    bw.writeBits(0, 6); // CONSTANT
    bw.writeBit(0); // no wasted bits
    bw.writeSigned(plane[start], bps);
    return;
  }

  // Pick the FIXED order (0..min(4,n-1)) with the smallest residual magnitude.
  final maxOrder = n - 1 < 4 ? n - 1 : 4;
  var bestOrder = 0;
  Int32List? bestRes;
  var bestCost = -1;
  for (var order = 0; order <= maxOrder; order++) {
    final res = _fixedResidual(plane, start, n, order);
    var cost = 0;
    for (var i = order; i < n; i++) {
      cost += res[i].abs();
    }
    if (bestCost < 0 || cost < bestCost) {
      bestCost = cost;
      bestOrder = order;
      bestRes = res;
    }
  }
  final order = bestOrder;
  final res = bestRes!;

  bw.writeBit(0);
  bw.writeBits(0x08 | order, 6); // FIXED
  bw.writeBit(0); // no wasted bits
  for (var i = 0; i < order; i++) {
    bw.writeSigned(plane[start + i], bps);
  }
  _writeResidual(bw, res, order, n);
}

Int32List _fixedResidual(Int32List plane, int start, int n, int order) {
  final res = Int32List(n);
  for (var i = order; i < n; i++) {
    final b = start + i;
    int pred;
    switch (order) {
      case 0:
        pred = 0;
      case 1:
        pred = plane[b - 1];
      case 2:
        pred = 2 * plane[b - 1] - plane[b - 2];
      case 3:
        pred = 3 * plane[b - 1] - 3 * plane[b - 2] + plane[b - 3];
      default:
        pred = 4 * plane[b - 1] - 6 * plane[b - 2] + 4 * plane[b - 3] - plane[b - 4];
    }
    res[i] = plane[b] - pred;
  }
  return res;
}

void _writeResidual(BitWriter bw, Int32List res, int order, int n) {
  bw.writeBits(0, 2); // method 0 (4-bit Rice params)
  bw.writeBits(0, 4); // partition order 0

  // Best Rice parameter (0..14) for the whole-frame partition.
  var bestK = 0, bestBits = -1;
  for (var k = 0; k <= 14; k++) {
    var bits = 0;
    for (var i = order; i < n; i++) {
      final folded = (res[i] << 1) ^ (res[i] >> 31);
      bits += (folded >> k) + 1 + k;
    }
    if (bestBits < 0 || bits < bestBits) {
      bestBits = bits;
      bestK = k;
    }
  }

  // Escape (raw) if Rice would be worse or the parameter overflows.
  var rawBits = 0;
  for (var i = order; i < n; i++) {
    final v = res[i];
    final need = v >= 0 ? v.bitLength + 1 : (-v - 1).bitLength + 1;
    if (need > rawBits) rawBits = need;
  }
  final escapeBits = 5 + rawBits * (n - order);

  if (escapeBits < bestBits) {
    bw.writeBits(0xF, 4); // escape
    bw.writeBits(rawBits, 5);
    for (var i = order; i < n; i++) {
      if (rawBits > 0) bw.writeSigned(res[i], rawBits);
    }
  } else {
    bw.writeBits(bestK, 4);
    for (var i = order; i < n; i++) {
      final folded = (res[i] << 1) ^ (res[i] >> 31);
      bw.writeUnary(folded >> bestK);
      if (bestK > 0) bw.writeBits(folded & ((1 << bestK) - 1), bestK);
    }
  }
}

void _writeUtf8Number(BitWriter bw, int value) {
  if (value < 0x80) {
    bw.writeBits(value, 8);
    return;
  }
  // Minimal UTF-8-style encoding for larger frame numbers.
  final bytes = <int>[];
  var v = value;
  var cont = 0;
  var lead = 0;
  if (v < 0x800) {
    cont = 1;
    lead = 0xC0;
  } else if (v < 0x10000) {
    cont = 2;
    lead = 0xE0;
  } else if (v < 0x200000) {
    cont = 3;
    lead = 0xF0;
  } else if (v < 0x4000000) {
    cont = 4;
    lead = 0xF8;
  } else {
    cont = 5;
    lead = 0xFC;
  }
  for (var i = 0; i < cont; i++) {
    bytes.insert(0, 0x80 | (v & 0x3F));
    v >>= 6;
  }
  bw.writeBits(lead | v, 8);
  for (final b in bytes) {
    bw.writeBits(b, 8);
  }
}

int _crc8(List<int> bytes) {
  var crc = 0;
  for (final b in bytes) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) & 0xFF : (crc << 1) & 0xFF;
    }
  }
  return crc & 0xFF;
}

int _crc16(List<int> bytes) {
  var crc = 0;
  for (final b in bytes) {
    crc ^= b << 8;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 0x8000) != 0 ? ((crc << 1) ^ 0x8005) & 0xFFFF : (crc << 1) & 0xFFFF;
    }
  }
  return crc & 0xFFFF;
}
