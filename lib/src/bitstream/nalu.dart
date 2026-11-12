/// H.264 NAL unit helpers: Annex-B ⇄ AVCC reframing and `avcC` build/parse.
///
/// Enough to transmux H.264 between MP4 (length-prefixed AVCC + `avcC`) and
/// MPEG-TS (Annex-B with in-band SPS/PPS).
library;

import 'dart:typed_data';

import '../io/byte_writer.dart';

const int nalSps = 7;
const int nalPps = 8;
const int nalAud = 9;
const int nalIdr = 5;

int nalType(Uint8List nal) => nal.isEmpty ? -1 : nal[0] & 0x1F;

/// Split an Annex-B buffer into NAL units (each including its 1-byte header,
/// start codes removed).
List<Uint8List> splitAnnexbNalus(Uint8List data) {
  final out = <Uint8List>[];
  final n = data.length;

  int findStart(int from) {
    for (var p = from; p + 3 <= n; p++) {
      if (data[p] == 0 && data[p + 1] == 0 && data[p + 2] == 1) return p;
    }
    return -1;
  }

  var start = findStart(0);
  while (start >= 0) {
    final nalStart = start + 3;
    final next = findStart(nalStart);
    var end = next < 0 ? n : next;
    // A 4-byte start code (00 00 00 01) leaves a trailing 0 on the prior NAL.
    if (next >= 0 && end > nalStart && data[end - 1] == 0) end--;
    if (end > nalStart) out.add(Uint8List.sublistView(data, nalStart, end));
    start = next;
  }
  return out;
}

Uint8List _annexbOf(List<Uint8List> nalus) {
  final w = ByteWriter();
  for (final nal in nalus) {
    w.writeBytes(const [0, 0, 0, 1]);
    w.writeBytes(nal);
  }
  return w.toBytes();
}

/// Reframe an AVCC sample (length-prefixed NALs) to Annex-B. [lengthSize] is
/// the `avcC` NALUnitLength size (usually 4).
Uint8List avccToAnnexb(Uint8List avcc, {int lengthSize = 4}) {
  final w = ByteWriter();
  var p = 0;
  while (p + lengthSize <= avcc.length) {
    var len = 0;
    for (var i = 0; i < lengthSize; i++) {
      len = (len << 8) | avcc[p++];
    }
    if (p + len > avcc.length) break;
    w.writeBytes(const [0, 0, 0, 1]);
    w.writeBytes(Uint8List.sublistView(avcc, p, p + len));
    p += len;
  }
  return w.toBytes();
}

/// Reframe an Annex-B access unit to a 4-byte-length-prefixed AVCC sample.
/// Parameter sets and AUD NALs are dropped (they live in `avcC`).
Uint8List annexbToAvccSample(Uint8List annexb) {
  final w = ByteWriter();
  for (final nal in splitAnnexbNalus(annexb)) {
    final t = nalType(nal);
    if (t == nalSps || t == nalPps || t == nalAud) continue;
    w.writeU32BE(nal.length);
    w.writeBytes(nal);
  }
  return w.toBytes();
}

/// True if the Annex-B access unit contains an IDR (keyframe) slice.
bool annexbHasIdr(Uint8List annexb) =>
    splitAnnexbNalus(annexb).any((n) => nalType(n) == nalIdr);

class AvcParamSets {
  final List<Uint8List> sps;
  final List<Uint8List> pps;
  const AvcParamSets(this.sps, this.pps);
}

/// Build an AVCDecoderConfigurationRecord (`avcC`) from SPS/PPS.
Uint8List buildAvcC(List<Uint8List> sps, List<Uint8List> pps) {
  if (sps.isEmpty) {
    throw ArgumentError('buildAvcC: at least one SPS required');
  }
  final w = ByteWriter();
  final s0 = sps.first;
  w.writeU8(1); // configurationVersion
  w.writeU8(s0.length > 1 ? s0[1] : 0x42); // AVCProfileIndication
  w.writeU8(s0.length > 2 ? s0[2] : 0x00); // profile_compatibility
  w.writeU8(s0.length > 3 ? s0[3] : 0x1F); // AVCLevelIndication
  w.writeU8(0xFF); // 6 bits reserved + lengthSizeMinusOne = 3
  w.writeU8(0xE0 | (sps.length & 0x1F)); // 3 bits reserved + numSPS
  for (final s in sps) {
    w.writeU16BE(s.length);
    w.writeBytes(s);
  }
  w.writeU8(pps.length & 0xFF);
  for (final p in pps) {
    w.writeU16BE(p.length);
    w.writeBytes(p);
  }
  return w.toBytes();
}

/// Parse SPS/PPS out of an `avcC` record.
AvcParamSets parseAvcC(Uint8List avcC) {
  final sps = <Uint8List>[];
  final pps = <Uint8List>[];
  if (avcC.length < 6) return AvcParamSets(sps, pps);
  var p = 5;
  final numSps = avcC[p++] & 0x1F;
  for (var i = 0; i < numSps && p + 2 <= avcC.length; i++) {
    final len = (avcC[p] << 8) | avcC[p + 1];
    p += 2;
    if (p + len > avcC.length) break;
    sps.add(Uint8List.sublistView(avcC, p, p + len));
    p += len;
  }
  if (p < avcC.length) {
    final numPps = avcC[p++];
    for (var i = 0; i < numPps && p + 2 <= avcC.length; i++) {
      final len = (avcC[p] << 8) | avcC[p + 1];
      p += 2;
      if (p + len > avcC.length) break;
      pps.add(Uint8List.sublistView(avcC, p, p + len));
      p += len;
    }
  }
  return AvcParamSets(sps, pps);
}

/// SPS/PPS from an `avcC`, emitted as an Annex-B prefix (for TS keyframes).
Uint8List annexbParamSetsFromAvcC(Uint8List avcC) {
  final ps = parseAvcC(avcC);
  return _annexbOf([...ps.sps, ...ps.pps]);
}

class AnnexbSplit {
  final Uint8List? avcC; // built from in-band SPS/PPS, or null if none seen
  final Uint8List vclAnnexb; // the access unit minus SPS/PPS/AUD
  const AnnexbSplit(this.avcC, this.vclAnnexb);
}

/// Separate an Annex-B access unit into its parameter sets (as `avcC`) and the
/// remaining VCL NALs (as Annex-B). Used by the TS demuxer.
AnnexbSplit splitParamSets(Uint8List annexb) {
  final sps = <Uint8List>[];
  final pps = <Uint8List>[];
  final keep = <Uint8List>[];
  for (final nal in splitAnnexbNalus(annexb)) {
    switch (nalType(nal)) {
      case nalSps:
        sps.add(nal);
      case nalPps:
        pps.add(nal);
      case nalAud:
        break; // drop
      default:
        keep.add(nal);
    }
  }
  final avcC = sps.isNotEmpty ? buildAvcC(sps, pps) : null;
  return AnnexbSplit(avcC, _annexbOf(keep));
}
