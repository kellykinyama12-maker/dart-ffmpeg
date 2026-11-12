/// MP4 / MOV (ISO-BMFF) demux and progressive mux.
///
/// Demux parses `moov`→`trak`→`mdia`→`minf`→`stbl` into a flat per-track sample
/// list (offset/size/dts/pts/sync) plus the codec configuration record
/// (`avcC`/`hvcC`/AAC ASC via `esds`/`dOps`). Mux writes a non-fragmented
/// `ftyp`+`moov`+`mdat` file with one chunk per track.
///
/// Supported sample entries: `avc1`/`hvc1` (video), `mp4a` (AAC, via `esds`),
/// `Opus` (via `dOps`).
library;

import 'dart:typed_data';

import '../io/box_reader.dart';
import '../io/byte_reader.dart';
import '../io/byte_writer.dart';

enum Mp4TrackType { video, audio }

/// One coded sample within a track.
class Mp4Sample {
  final int offset; // absolute file offset of the sample bytes
  final int size;
  final int dtsTicks; // decode time, track timescale
  final int ptsTicks; // presentation time, track timescale
  final bool sync; // keyframe / random-access point

  const Mp4Sample({
    required this.offset,
    required this.size,
    required this.dtsTicks,
    required this.ptsTicks,
    required this.sync,
  });
}

/// A demuxed track.
class Mp4Track {
  final int trackId;
  final Mp4TrackType type;
  final String codec; // avc1 | hvc1 | mp4a | opus
  final Uint8List? config; // avcC / hvcC / AAC ASC / dOps
  final int timescale;
  final int durationTicks;
  final int? width;
  final int? height;
  final int? sampleRate;
  final int? channels;
  final List<Mp4Sample> samples;

  Mp4Track({
    required this.trackId,
    required this.type,
    required this.codec,
    required this.config,
    required this.timescale,
    required this.durationTicks,
    this.width,
    this.height,
    this.sampleRate,
    this.channels,
    required this.samples,
  });

  Duration get duration => Duration(
      microseconds: timescale == 0 ? 0 : (durationTicks * 1000000 / timescale).round());
}

/// A demuxed MP4 file. Sample bytes are read lazily from the backing buffer.
class Mp4File {
  final int timescale;
  final int durationTicks;
  final List<Mp4Track> tracks;
  final Uint8List _data;

  Mp4File({
    required this.timescale,
    required this.durationTicks,
    required this.tracks,
    required Uint8List data,
  }) : _data = data;

  Duration get duration => Duration(
      microseconds: timescale == 0 ? 0 : (durationTicks * 1000000 / timescale).round());

  /// The coded bytes of [sample] (a view into the backing buffer).
  Uint8List sampleBytes(Mp4Sample sample) =>
      Uint8List.sublistView(_data, sample.offset, sample.offset + sample.size);
}

// ══ Demux ══

Mp4File readMp4(Uint8List data) {
  final moov = findBox(data, 0, data.length, 'moov');
  if (moov == null) {
    throw const FormatException('readMp4: no moov box');
  }

  var movieTimescale = 1000;
  var movieDuration = 0;
  final mvhd = findBox(data, moov.bodyStart, moov.bodyEnd, 'mvhd');
  if (mvhd != null) {
    final r = ByteReader(data, mvhd.bodyStart);
    final version = r.readU8();
    r.skip(3); // flags
    if (version == 1) {
      r.skip(16); // creation+modification (u64 each)
      movieTimescale = r.readU32BE();
      movieDuration = r.readU64BE();
    } else {
      r.skip(8); // creation+modification (u32 each)
      movieTimescale = r.readU32BE();
      movieDuration = r.readU32BE();
    }
  }

  final tracks = <Mp4Track>[];
  for (final trak in isoBoxes(data, moov.bodyStart, moov.bodyEnd)) {
    if (trak.type != 'trak') continue;
    final t = _parseTrak(data, trak);
    if (t != null) tracks.add(t);
  }

  return Mp4File(
    timescale: movieTimescale,
    durationTicks: movieDuration,
    tracks: tracks,
    data: data,
  );
}

Mp4Track? _parseTrak(Uint8List data, IsoBox trak) {
  final tkhd = findBox(data, trak.bodyStart, trak.bodyEnd, 'tkhd');
  var trackId = 0;
  int? dispW, dispH;
  if (tkhd != null) {
    final r = ByteReader(data, tkhd.bodyStart);
    final version = r.readU8();
    r.skip(3);
    if (version == 1) {
      r.skip(16);
      trackId = r.readU32BE();
    } else {
      r.skip(8);
      trackId = r.readU32BE();
    }
    // width/height are the last two 16.16 fixed-point fields of tkhd.
    final r2 = ByteReader(data, tkhd.bodyEnd - 8);
    dispW = r2.readU32BE() >> 16;
    dispH = r2.readU32BE() >> 16;
  }

  final mdia = findBox(data, trak.bodyStart, trak.bodyEnd, 'mdia');
  if (mdia == null) return null;

  var timescale = 1000, mediaDuration = 0;
  final mdhd = findBox(data, mdia.bodyStart, mdia.bodyEnd, 'mdhd');
  if (mdhd != null) {
    final r = ByteReader(data, mdhd.bodyStart);
    final version = r.readU8();
    r.skip(3);
    if (version == 1) {
      r.skip(16);
      timescale = r.readU32BE();
      mediaDuration = r.readU64BE();
    } else {
      r.skip(8);
      timescale = r.readU32BE();
      mediaDuration = r.readU32BE();
    }
  }

  final hdlr = findBox(data, mdia.bodyStart, mdia.bodyEnd, 'hdlr');
  var handler = '';
  if (hdlr != null) {
    handler = ByteReader(data, hdlr.bodyStart + 8).readFourCC();
  }
  final type = handler == 'vide'
      ? Mp4TrackType.video
      : handler == 'soun'
          ? Mp4TrackType.audio
          : null;
  if (type == null) return null;

  final minf = findBox(data, mdia.bodyStart, mdia.bodyEnd, 'minf');
  if (minf == null) return null;
  final stbl = findBox(data, minf.bodyStart, minf.bodyEnd, 'stbl');
  if (stbl == null) return null;

  final sd = _parseStsd(data, stbl, type);
  final samples = _buildSamples(data, stbl);

  return Mp4Track(
    trackId: trackId,
    type: type,
    codec: sd.codec,
    config: sd.config,
    timescale: timescale,
    durationTicks: mediaDuration,
    width: type == Mp4TrackType.video ? (sd.width ?? dispW) : null,
    height: type == Mp4TrackType.video ? (sd.height ?? dispH) : null,
    sampleRate: type == Mp4TrackType.audio ? sd.sampleRate : null,
    channels: type == Mp4TrackType.audio ? sd.channels : null,
    samples: samples,
  );
}

class _SampleDesc {
  String codec = '';
  Uint8List? config;
  int? width, height, sampleRate, channels;
}

_SampleDesc _parseStsd(Uint8List data, IsoBox stbl, Mp4TrackType type) {
  final out = _SampleDesc();
  final stsd = findBox(data, stbl.bodyStart, stbl.bodyEnd, 'stsd');
  if (stsd == null) return out;

  // stsd: version/flags(4) + entryCount(4), then sample entries.
  final entryStart = stsd.bodyStart + 8;
  if (entryStart + 8 > stsd.bodyEnd) return out;
  final r = ByteReader(data, entryStart);
  final entrySize = r.readU32BE();
  out.codec = r.readFourCC();
  final entryEnd = (entryStart + entrySize).clamp(0, stsd.bodyEnd);

  // Common sample-entry header: 6 reserved + 2 dataRefIndex.
  var p = entryStart + 8 + 8;
  if (type == Mp4TrackType.video) {
    // VisualSampleEntry: 16 predefined/reserved, width(2), height(2), ...
    final vr = ByteReader(data, p + 16);
    out.width = vr.readU16BE();
    out.height = vr.readU16BE();
    p += 70; // full VisualSampleEntry fixed block → child boxes
  } else {
    // AudioSampleEntry: 8 reserved, channelCount(2), sampleSize(2), 4, sampleRate(4 as 16.16).
    final ar = ByteReader(data, p + 8);
    out.channels = ar.readU16BE();
    ar.readU16BE(); // sample size
    ar.readU16BE(); // predefined
    ar.readU16BE(); // reserved
    out.sampleRate = ar.readU32BE() >> 16;
    p += 8 + 2 + 2 + 2 + 2 + 4;
  }

  // Config child box within the sample entry.
  for (final b in isoBoxes(data, p, entryEnd)) {
    if (b.type == 'avcC' ||
        b.type == 'hvcC' ||
        b.type == 'vpcC' ||
        b.type == 'av1C' ||
        b.type == 'dOps') {
      out.config = Uint8List.sublistView(data, b.bodyStart, b.bodyEnd);
    } else if (b.type == 'esds') {
      out.config = _ascFromEsds(Uint8List.sublistView(data, b.bodyStart, b.bodyEnd));
    }
  }
  return out;
}

List<Mp4Sample> _buildSamples(Uint8List data, IsoBox stbl) {
  final sizes = _parseStsz(data, stbl);
  final count = sizes.length;
  if (count == 0) return const [];

  final (deltas) = _parseStts(data, stbl, count);
  final ctts = _parseCtts(data, stbl, count);
  final sync = _parseStss(data, stbl, count);
  final chunkOffsets = _parseChunkOffsets(data, stbl);
  final stsc = _parseStsc(data, stbl);

  // Map sample index → absolute file offset via stsc + chunk offsets.
  final offsets = List<int>.filled(count, 0);
  var sampleIndex = 0;
  for (var e = 0; e < stsc.length && sampleIndex < count; e++) {
    final firstChunk = stsc[e].firstChunk;
    final samplesPerChunk = stsc[e].samplesPerChunk;
    final lastChunk = e + 1 < stsc.length ? stsc[e + 1].firstChunk - 1 : chunkOffsets.length;
    for (var chunk = firstChunk; chunk <= lastChunk && sampleIndex < count; chunk++) {
      if (chunk - 1 >= chunkOffsets.length) break;
      var off = chunkOffsets[chunk - 1];
      for (var s = 0; s < samplesPerChunk && sampleIndex < count; s++) {
        offsets[sampleIndex] = off;
        off += sizes[sampleIndex];
        sampleIndex++;
      }
    }
  }

  final samples = <Mp4Sample>[];
  var dts = 0;
  for (var i = 0; i < count; i++) {
    final pts = dts + (i < ctts.length ? ctts[i] : 0);
    samples.add(Mp4Sample(
      offset: offsets[i],
      size: sizes[i],
      dtsTicks: dts,
      ptsTicks: pts,
      sync: sync == null ? true : sync.contains(i + 1),
    ));
    dts += i < deltas.length ? deltas[i] : 0;
  }
  return samples;
}

List<int> _parseStsz(Uint8List data, IsoBox stbl) {
  final b = findBox(data, stbl.bodyStart, stbl.bodyEnd, 'stsz');
  if (b == null) return const [];
  final r = ByteReader(data, b.bodyStart);
  r.skip(4); // version/flags
  final sampleSize = r.readU32BE();
  final count = r.readU32BE();
  if (sampleSize != 0) return List<int>.filled(count, sampleSize);
  return List<int>.generate(count, (_) => r.readU32BE());
}

List<int> _parseStts(Uint8List data, IsoBox stbl, int count) {
  final b = findBox(data, stbl.bodyStart, stbl.bodyEnd, 'stts');
  final deltas = List<int>.filled(count, 0);
  if (b == null) return deltas;
  final r = ByteReader(data, b.bodyStart);
  r.skip(4);
  final entries = r.readU32BE();
  var idx = 0;
  for (var e = 0; e < entries; e++) {
    final n = r.readU32BE();
    final delta = r.readU32BE();
    for (var i = 0; i < n && idx < count; i++) {
      deltas[idx++] = delta;
    }
  }
  return deltas;
}

List<int> _parseCtts(Uint8List data, IsoBox stbl, int count) {
  final b = findBox(data, stbl.bodyStart, stbl.bodyEnd, 'ctts');
  if (b == null) return const [];
  final r = ByteReader(data, b.bodyStart);
  final version = r.readU8();
  r.skip(3);
  final entries = r.readU32BE();
  final out = List<int>.filled(count, 0);
  var idx = 0;
  for (var e = 0; e < entries; e++) {
    final n = r.readU32BE();
    final off = version == 1 ? r.readS32BE() : r.readU32BE();
    for (var i = 0; i < n && idx < count; i++) {
      out[idx++] = off;
    }
  }
  return out;
}

Set<int>? _parseStss(Uint8List data, IsoBox stbl, int count) {
  final b = findBox(data, stbl.bodyStart, stbl.bodyEnd, 'stss');
  if (b == null) return null; // absent → all samples are sync
  final r = ByteReader(data, b.bodyStart);
  r.skip(4);
  final entries = r.readU32BE();
  final set = <int>{};
  for (var e = 0; e < entries; e++) {
    set.add(r.readU32BE());
  }
  return set;
}

List<int> _parseChunkOffsets(Uint8List data, IsoBox stbl) {
  final stco = findBox(data, stbl.bodyStart, stbl.bodyEnd, 'stco');
  if (stco != null) {
    final r = ByteReader(data, stco.bodyStart);
    r.skip(4);
    final n = r.readU32BE();
    return List<int>.generate(n, (_) => r.readU32BE());
  }
  final co64 = findBox(data, stbl.bodyStart, stbl.bodyEnd, 'co64');
  if (co64 != null) {
    final r = ByteReader(data, co64.bodyStart);
    r.skip(4);
    final n = r.readU32BE();
    return List<int>.generate(n, (_) => r.readU64BE());
  }
  return const [];
}

class _StscEntry {
  final int firstChunk;
  final int samplesPerChunk;
  const _StscEntry(this.firstChunk, this.samplesPerChunk);
}

List<_StscEntry> _parseStsc(Uint8List data, IsoBox stbl) {
  final b = findBox(data, stbl.bodyStart, stbl.bodyEnd, 'stsc');
  if (b == null) return const [_StscEntry(1, 1)];
  final r = ByteReader(data, b.bodyStart);
  r.skip(4);
  final entries = r.readU32BE();
  return List<_StscEntry>.generate(entries, (_) {
    final fc = r.readU32BE();
    final spc = r.readU32BE();
    r.readU32BE(); // sample description index
    return _StscEntry(fc, spc);
  });
}

// ══ Mux (progressive) ══

/// A sample to be written by [writeMp4].
class Mp4MuxSample {
  final Uint8List data;
  final int durationTicks;
  final int ctsOffset; // pts - dts, in track timescale
  final bool sync;
  const Mp4MuxSample({
    required this.data,
    required this.durationTicks,
    this.ctsOffset = 0,
    this.sync = true,
  });
}

/// A track to be written by [writeMp4].
class Mp4MuxTrack {
  final Mp4TrackType type;
  final String codec; // avc1 | hvc1 | mp4a | opus
  final Uint8List config; // avcC / hvcC / AAC ASC / dOps
  final int timescale;
  final int? width;
  final int? height;
  final int? sampleRate;
  final int? channels;
  final List<Mp4MuxSample> samples;
  const Mp4MuxTrack({
    required this.type,
    required this.codec,
    required this.config,
    required this.timescale,
    this.width,
    this.height,
    this.sampleRate,
    this.channels,
    required this.samples,
  });
}

/// Write a non-fragmented MP4 (`ftyp`+`moov`+`mdat`), one chunk per track.
Uint8List writeMp4(List<Mp4MuxTrack> tracks, {int movieTimescale = 1000}) {
  if (tracks.isEmpty) {
    throw ArgumentError('writeMp4: at least one track required');
  }

  final ftyp = _ftyp();

  // mdat body = each track's samples contiguously; remember relative starts.
  final mdatBody = ByteWriter();
  final trackDataStart = <int>[];
  for (final t in tracks) {
    trackDataStart.add(mdatBody.length);
    for (final s in t.samples) {
      mdatBody.writeBytes(s.data);
    }
  }
  final mdatBodyBytes = mdatBody.toBytes();

  // Movie duration = max track duration rescaled to the movie timescale.
  var movieDuration = 0;
  for (final t in tracks) {
    final durTicks = t.samples.fold<int>(0, (a, s) => a + s.durationTicks);
    final scaled = t.timescale == 0 ? 0 : (durTicks * movieTimescale / t.timescale).round();
    if (scaled > movieDuration) movieDuration = scaled;
  }

  // Build moov with placeholder stco; record each stco entry's byte offset.
  final moov = ByteWriter();
  final stcoOffsets = <int>[]; // one per track (single chunk each)
  final moovBox = _begin(moov, 'moov');
  _writeMvhd(moov, movieTimescale, movieDuration, tracks.length + 1);
  for (var i = 0; i < tracks.length; i++) {
    _writeTrak(moov, tracks[i], i + 1, movieTimescale, stcoOffsets);
  }
  _end(moov, moovBox);
  final moovBytes = moov.toBytes();

  final mdatBodyStart = ftyp.length + moovBytes.length + 8;
  for (var i = 0; i < tracks.length; i++) {
    _putU32BE(moovBytes, stcoOffsets[i], mdatBodyStart + trackDataStart[i]);
  }

  final out = ByteWriter(ftyp.length + moovBytes.length + 8 + mdatBodyBytes.length);
  out.writeBytes(ftyp);
  out.writeBytes(moovBytes);
  out.writeU32BE(8 + mdatBodyBytes.length);
  out.writeFourCC('mdat');
  out.writeBytes(mdatBodyBytes);
  return out.toBytes();
}

Uint8List _ftyp() {
  final w = ByteWriter();
  final b = _begin(w, 'ftyp');
  w.writeFourCC('isom');
  w.writeU32BE(0x200); // minor version
  w.writeFourCC('isom');
  w.writeFourCC('iso2');
  w.writeFourCC('mp41');
  _end(w, b);
  return w.toBytes();
}

void _writeMvhd(ByteWriter w, int timescale, int duration, int nextTrackId) {
  final b = _begin(w, 'mvhd');
  w.writeU8(0);
  w.writeU24BE(0);
  w.writeU32BE(0); // creation
  w.writeU32BE(0); // modification
  w.writeU32BE(timescale);
  w.writeU32BE(duration);
  w.writeU32BE(0x00010000); // rate 1.0
  w.writeU16BE(0x0100); // volume 1.0
  w.writeU16BE(0); // reserved
  w.writeU32BE(0);
  w.writeU32BE(0);
  // unity matrix
  for (final v in [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000]) {
    w.writeU32BE(v);
  }
  for (var i = 0; i < 6; i++) {
    w.writeU32BE(0); // predefined
  }
  w.writeU32BE(nextTrackId);
  _end(w, b);
}

void _writeTrak(
    ByteWriter w, Mp4MuxTrack t, int trackId, int movieTimescale, List<int> stcoOffsets) {
  final trak = _begin(w, 'trak');

  // tkhd
  final tkhd = _begin(w, 'tkhd');
  w.writeU8(0);
  w.writeU24BE(0x7); // enabled | in movie | in preview
  w.writeU32BE(0);
  w.writeU32BE(0);
  w.writeU32BE(trackId);
  w.writeU32BE(0);
  final durTicks = t.samples.fold<int>(0, (a, s) => a + s.durationTicks);
  w.writeU32BE(t.timescale == 0 ? 0 : (durTicks * movieTimescale / t.timescale).round());
  w.writeU32BE(0);
  w.writeU32BE(0);
  w.writeU16BE(0); // layer
  w.writeU16BE(0); // alternate group
  w.writeU16BE(t.type == Mp4TrackType.audio ? 0x0100 : 0); // volume
  w.writeU16BE(0);
  for (final v in [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000]) {
    w.writeU32BE(v);
  }
  w.writeU32BE((t.width ?? 0) << 16);
  w.writeU32BE((t.height ?? 0) << 16);
  _end(w, tkhd);

  // mdia
  final mdia = _begin(w, 'mdia');
  final mdhd = _begin(w, 'mdhd');
  w.writeU8(0);
  w.writeU24BE(0);
  w.writeU32BE(0);
  w.writeU32BE(0);
  w.writeU32BE(t.timescale);
  w.writeU32BE(durTicks);
  w.writeU16BE(0x55C4); // language 'und'
  w.writeU16BE(0);
  _end(w, mdhd);

  final hdlr = _begin(w, 'hdlr');
  w.writeU32BE(0); // version/flags
  w.writeU32BE(0); // predefined
  w.writeFourCC(t.type == Mp4TrackType.video ? 'vide' : 'soun');
  w.writeU32BE(0);
  w.writeU32BE(0);
  w.writeU32BE(0);
  w.writeAscii('dartffmpeg\u0000');
  _end(w, hdlr);

  final minf = _begin(w, 'minf');
  if (t.type == Mp4TrackType.video) {
    final vmhd = _begin(w, 'vmhd');
    w.writeU8(0);
    w.writeU24BE(1);
    w.writeU16BE(0);
    w.writeU16BE(0);
    w.writeU16BE(0);
    w.writeU16BE(0);
    _end(w, vmhd);
  } else {
    final smhd = _begin(w, 'smhd');
    w.writeU32BE(0);
    w.writeU32BE(0); // balance + reserved
    _end(w, smhd);
  }
  // dinf/dref (self-contained)
  final dinf = _begin(w, 'dinf');
  final dref = _begin(w, 'dref');
  w.writeU32BE(0);
  w.writeU32BE(1); // entry count
  final url = _begin(w, 'url ');
  w.writeU8(0);
  w.writeU24BE(1); // self-contained flag
  _end(w, url);
  _end(w, dref);
  _end(w, dinf);

  _writeStbl(w, t, stcoOffsets);
  _end(w, minf);
  _end(w, mdia);
  _end(w, trak);
}

void _writeStbl(ByteWriter w, Mp4MuxTrack t, List<int> stcoOffsets) {
  final stbl = _begin(w, 'stbl');
  _writeStsd(w, t);
  _writeStts(w, t);
  _writeStsc(w, t);
  _writeStsz(w, t);

  // stco (single chunk) — record the entry offset for later patching.
  final stco = _begin(w, 'stco');
  w.writeU32BE(0);
  w.writeU32BE(1); // one chunk
  stcoOffsets.add(w.length);
  w.writeU32BE(0); // placeholder chunk offset
  _end(w, stco);

  _writeStss(w, t);
  _writeCtts(w, t);
  _end(w, stbl);
}

void _writeStsd(ByteWriter w, Mp4MuxTrack t) {
  final stsd = _begin(w, 'stsd');
  w.writeU32BE(0);
  w.writeU32BE(1); // entry count
  if (t.type == Mp4TrackType.video) {
    final entry = _begin(w, t.codec);
    for (var i = 0; i < 6; i++) {
      w.writeU8(0); // reserved
    }
    w.writeU16BE(1); // data reference index
    w.writeU16BE(0); // predefined
    w.writeU16BE(0); // reserved
    for (var i = 0; i < 3; i++) {
      w.writeU32BE(0); // predefined
    }
    w.writeU16BE(t.width ?? 0);
    w.writeU16BE(t.height ?? 0);
    w.writeU32BE(0x00480000); // horiz res 72dpi
    w.writeU32BE(0x00480000); // vert res
    w.writeU32BE(0);
    w.writeU16BE(1); // frame count
    for (var i = 0; i < 32; i++) {
      w.writeU8(0); // compressor name
    }
    w.writeU16BE(0x18); // depth
    w.writeU16BE(0xFFFF); // predefined
    _writeVideoConfigBox(w, t);
    _end(w, entry);
  } else {
    final entry = _begin(w, t.codec);
    for (var i = 0; i < 6; i++) {
      w.writeU8(0);
    }
    w.writeU16BE(1); // data reference index
    w.writeU32BE(0); // reserved
    w.writeU32BE(0);
    w.writeU16BE(t.channels ?? 2);
    w.writeU16BE(16); // sample size
    w.writeU16BE(0); // predefined
    w.writeU16BE(0); // reserved
    w.writeU32BE((t.sampleRate ?? 48000) << 16);
    if (t.codec == 'mp4a') {
      final esds = _begin(w, 'esds');
      w.writeBytes(_buildEsds(t.config));
      _end(w, esds);
    } else {
      final dops = _begin(w, 'dOps');
      w.writeBytes(t.config);
      _end(w, dops);
    }
    _end(w, entry);
  }
  _end(w, stsd);
}

/// Write the codec configuration box for a video sample entry, choosing the
/// box type by codec and synthesizing a default `vpcC` when none is provided.
void _writeVideoConfigBox(ByteWriter w, Mp4MuxTrack t) {
  final codec = t.codec;
  if (codec == 'vp09' || codec == 'vp08') {
    final cfg = _begin(w, 'vpcC');
    if (t.config.isNotEmpty) {
      w.writeBytes(t.config);
    } else {
      w.writeU8(1); // version
      w.writeU24BE(0); // flags
      w.writeU8(0); // profile
      w.writeU8(10); // level
      w.writeU8((8 << 4) | (1 << 1)); // bitDepth 8 | chroma 4:2:0 | full-range 0
      w.writeU8(2); // colour primaries (unspecified)
      w.writeU8(2); // transfer characteristics
      w.writeU8(2); // matrix coefficients
      w.writeU16BE(0); // codec initialization data size
    }
    _end(w, cfg);
  } else if (codec == 'av01') {
    final cfg = _begin(w, 'av1C');
    w.writeBytes(t.config);
    _end(w, cfg);
  } else {
    final cfg = _begin(w, codec == 'hvc1' ? 'hvcC' : 'avcC');
    w.writeBytes(t.config);
    _end(w, cfg);
  }
}

void _writeStts(ByteWriter w, Mp4MuxTrack t) {
  // Run-length encode equal sample deltas.
  final runs = <List<int>>[]; // [count, delta]
  for (final s in t.samples) {
    if (runs.isNotEmpty && runs.last[1] == s.durationTicks) {
      runs.last[0]++;
    } else {
      runs.add([1, s.durationTicks]);
    }
  }
  final stts = _begin(w, 'stts');
  w.writeU32BE(0);
  w.writeU32BE(runs.length);
  for (final run in runs) {
    w.writeU32BE(run[0]);
    w.writeU32BE(run[1]);
  }
  _end(w, stts);
}

void _writeStsc(ByteWriter w, Mp4MuxTrack t) {
  final stsc = _begin(w, 'stsc');
  w.writeU32BE(0);
  w.writeU32BE(1); // one entry
  w.writeU32BE(1); // first chunk
  w.writeU32BE(t.samples.length); // samples per chunk
  w.writeU32BE(1); // sample description index
  _end(w, stsc);
}

void _writeStsz(ByteWriter w, Mp4MuxTrack t) {
  final stsz = _begin(w, 'stsz');
  w.writeU32BE(0);
  w.writeU32BE(0); // sample size 0 → per-sample table
  w.writeU32BE(t.samples.length);
  for (final s in t.samples) {
    w.writeU32BE(s.data.length);
  }
  _end(w, stsz);
}

void _writeStss(ByteWriter w, Mp4MuxTrack t) {
  final allSync = t.samples.every((s) => s.sync);
  if (allSync) return; // omit → all samples are sync
  final keys = <int>[];
  for (var i = 0; i < t.samples.length; i++) {
    if (t.samples[i].sync) keys.add(i + 1);
  }
  final stss = _begin(w, 'stss');
  w.writeU32BE(0);
  w.writeU32BE(keys.length);
  for (final k in keys) {
    w.writeU32BE(k);
  }
  _end(w, stss);
}

void _writeCtts(ByteWriter w, Mp4MuxTrack t) {
  final anyOffset = t.samples.any((s) => s.ctsOffset != 0);
  if (!anyOffset) return;
  final runs = <List<int>>[];
  for (final s in t.samples) {
    if (runs.isNotEmpty && runs.last[1] == s.ctsOffset) {
      runs.last[0]++;
    } else {
      runs.add([1, s.ctsOffset]);
    }
  }
  final ctts = _begin(w, 'ctts');
  w.writeU8(1); // version 1 → signed offsets
  w.writeU24BE(0);
  w.writeU32BE(runs.length);
  for (final run in runs) {
    w.writeU32BE(run[0]);
    w.writeU32BE(run[1]);
  }
  _end(w, ctts);
}

// ── Box build helpers ──

int _begin(ByteWriter w, String type) {
  final sizeOffset = w.length;
  w.writeU32BE(0); // placeholder size
  w.writeFourCC(type);
  return sizeOffset;
}

void _end(ByteWriter w, int sizeOffset) => w.patchU32BE(sizeOffset, w.length - sizeOffset);

void _putU32BE(Uint8List b, int offset, int v) {
  b[offset] = (v >> 24) & 0xFF;
  b[offset + 1] = (v >> 16) & 0xFF;
  b[offset + 2] = (v >> 8) & 0xFF;
  b[offset + 3] = v & 0xFF;
}

// ── esds (AAC) ──

/// Build an `esds` body wrapping the AAC AudioSpecificConfig [asc].
Uint8List _buildEsds(Uint8List asc) {
  final w = ByteWriter();
  w.writeU32BE(0); // version/flags

  // DecoderSpecificInfo (tag 0x05)
  final dsi = <int>[0x05, asc.length, ...asc];
  // DecoderConfigDescriptor (tag 0x04): AAC = objectType 0x40, streamType audio.
  final dcd = <int>[
    0x04, 13 + dsi.length,
    0x40, // objectTypeIndication = AAC
    0x15, // streamType(6)=5 audio <<2 | upstream(1) | reserved(1)=1
    0x00, 0x00, 0x00, // buffer size DB
    0x00, 0x00, 0x00, 0x00, // max bitrate
    0x00, 0x00, 0x00, 0x00, // avg bitrate
    ...dsi,
  ];
  // SLConfigDescriptor (tag 0x06)
  final sl = <int>[0x06, 0x01, 0x02];
  // ES_Descriptor (tag 0x03): ES_ID(2) + flags(1) + children.
  final es = <int>[0x03, 3 + dcd.length + sl.length, 0x00, 0x00, 0x00, ...dcd, ...sl];

  w.writeBytes(es);
  return w.toBytes();
}

/// Extract the AAC AudioSpecificConfig from an `esds` body.
Uint8List? _ascFromEsds(Uint8List esds) {
  var p = 4; // skip version/flags
  int readLen() {
    var len = 0;
    for (var i = 0; i < 4; i++) {
      final b = esds[p++];
      len = (len << 7) | (b & 0x7F);
      if (b & 0x80 == 0) break;
    }
    return len;
  }

  while (p < esds.length) {
    final tag = esds[p++];
    final len = readLen();
    if (tag == 0x03) {
      p += 3; // ES_ID(2) + flags(1)
    } else if (tag == 0x04) {
      p += 13; // decoder config header before nested DSI
    } else if (tag == 0x05) {
      return Uint8List.sublistView(esds, p, p + len);
    } else {
      p += len;
    }
  }
  return null;
}
