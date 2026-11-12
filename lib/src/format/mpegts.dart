/// MPEG-TS demux and mux for H.264 (+HEVC passthrough) video and AAC audio.
///
/// Single program, 188-byte packets. Video travels as Annex-B in PES (SPS/PPS
/// prepended on keyframes); AAC as ADTS. Produces/consumes the neutral
/// [MediaFile] model so it transmuxes directly against MP4.
library;

import 'dart:typed_data';

import '../bitstream/adts.dart';
import '../bitstream/nalu.dart';
import '../io/byte_writer.dart';
import 'media.dart';

const int _packetSize = 188;
const int _sync = 0x47;
const int _pidPat = 0x0000;
const int _pidPmt = 0x1000;
const int _pidVideo = 0x0100;
const int _pidAudio = 0x0101;
const int _streamIdVideo = 0xE0;
const int _streamIdAudio = 0xC0;

int _stHer264 = 0x1B;
int _stHevc = 0x24;
int _stAac = 0x0F;

int _toTicks(int us) => (us * 9 / 100).round(); // µs → 90 kHz
int _toUs(int ticks) => (ticks * 100 / 9).round();

// ══ Mux ══

Uint8List writeTs(MediaFile media) {
  MediaTrack? video, audio;
  for (final t in media.tracks) {
    if (t.type == MediaType.video && video == null) video = t;
    if (t.type == MediaType.audio && audio == null) audio = t;
  }
  if (video == null && audio == null) {
    throw ArgumentError('writeTs: no audio or video track');
  }

  final out = ByteWriter();
  final cc = <int, int>{};
  final pcrPid = video != null ? _pidVideo : _pidAudio;

  out.writeBytes(_buildPat(cc));
  out.writeBytes(_buildPmt(cc, video, audio));

  // Interleave samples by DTS.
  final events = <_Ev>[];
  if (video != null) {
    for (final s in video.samples) {
      events.add(_Ev(s.dtsUs, true, s));
    }
  }
  if (audio != null) {
    for (final s in audio.samples) {
      events.add(_Ev(s.dtsUs, false, s));
    }
  }
  events.sort((a, b) => a.dtsUs.compareTo(b.dtsUs));

  for (final e in events) {
    if (e.isVideo) {
      final s = e.sample;
      final body = ByteWriter();
      if (s.sync && video!.config != null) {
        body.writeBytes(annexbParamSetsFromAvcC(video.config!));
      }
      body.writeBytes(s.data);
      final pes = _buildPes(_streamIdVideo, body.toBytes(), s.ptsUs, s.dtsUs, false);
      _packetize(out, _pidVideo, pes, cc,
          pcrUs: pcrPid == _pidVideo ? s.dtsUs : null, randomAccess: s.sync);
    } else {
      final s = e.sample;
      final adts = wrapAdts(s.data, audio!.config ?? buildAsc(sampleRate: audio.sampleRate ?? 48000, channels: audio.channels ?? 2));
      final pes = _buildPes(_streamIdAudio, adts, s.ptsUs, s.ptsUs, true);
      _packetize(out, _pidAudio, pes, cc, pcrUs: pcrPid == _pidAudio ? s.ptsUs : null);
    }
  }

  return out.toBytes();
}

Uint8List _buildPat(Map<int, int> cc) {
  final section = ByteWriter();
  section.writeU8(0x00); // table_id
  section.writeU16BE(0xB000 | 13); // syntax indicator + section_length
  section.writeU16BE(0x0001); // transport_stream_id
  section.writeU8(0xC1); // reserved + version 0 + current
  section.writeU8(0x00); // section_number
  section.writeU8(0x00); // last_section_number
  section.writeU16BE(0x0001); // program_number
  section.writeU16BE(0xE000 | _pidPmt); // reserved + PMT PID
  final body = section.toBytes();
  return _buildPsiPacket(_pidPat, body, cc);
}

Uint8List _buildPmt(Map<int, int> cc, MediaTrack? video, MediaTrack? audio) {
  final esList = <List<int>>[];
  if (video != null) {
    esList.add([video.codec == 'hevc' ? _stHevc : _stHer264, _pidVideo]);
  }
  if (audio != null) {
    esList.add([_stAac, _pidAudio]);
  }
  final sectionLen = 9 + 5 * esList.length + 4;

  final section = ByteWriter();
  section.writeU8(0x02); // table_id
  section.writeU16BE(0xB000 | sectionLen);
  section.writeU16BE(0x0001); // program_number
  section.writeU8(0xC1); // version 0 + current
  section.writeU8(0x00);
  section.writeU8(0x00);
  final pcrPid = video != null ? _pidVideo : _pidAudio;
  section.writeU16BE(0xE000 | pcrPid);
  section.writeU16BE(0xF000); // program_info_length 0
  for (final es in esList) {
    section.writeU8(es[0]); // stream_type
    section.writeU16BE(0xE000 | es[1]); // elementary_PID
    section.writeU16BE(0xF000); // ES_info_length 0
  }
  return _buildPsiPacket(_pidPmt, section.toBytes(), cc);
}

Uint8List _buildPsiPacket(int pid, Uint8List section, Map<int, int> cc) {
  // section + CRC32, prefixed by pointer_field, padded to one TS packet.
  final withCrc = ByteWriter()..writeBytes(section);
  final crc = _crc32(section);
  withCrc.writeU32BE(crc);
  final payload = ByteWriter()
    ..writeU8(0x00) // pointer_field
    ..writeBytes(withCrc.toBytes());
  final body = payload.toBytes();

  final pkt = ByteWriter(_packetSize);
  pkt.writeU8(_sync);
  pkt.writeU8(0x40 | ((pid >> 8) & 0x1F)); // PUSI + PID hi
  pkt.writeU8(pid & 0xFF);
  final counter = cc[pid] ?? 0;
  pkt.writeU8(0x10 | (counter & 0x0F)); // payload only
  cc[pid] = (counter + 1) & 0x0F;
  pkt.writeBytes(body);
  for (var i = pkt.length; i < _packetSize; i++) {
    pkt.writeU8(0xFF);
  }
  return pkt.toBytes();
}

Uint8List _buildPes(int streamId, Uint8List payload, int ptsUs, int dtsUs, bool boundedLength) {
  final ptsTicks = _toTicks(ptsUs);
  final dtsTicks = _toTicks(dtsUs);
  final bothTs = dtsUs != ptsUs;
  final headerDataLen = bothTs ? 10 : 5;

  final w = ByteWriter();
  w.writeU8(0x00);
  w.writeU8(0x00);
  w.writeU8(0x01);
  w.writeU8(streamId);
  final pesLen = boundedLength ? 3 + headerDataLen + payload.length : 0;
  w.writeU16BE(pesLen & 0xFFFF);
  w.writeU8(0x80); // '10' marker
  w.writeU8((bothTs ? 0xC0 : 0x80)); // PTS_DTS_flags
  w.writeU8(headerDataLen);
  if (bothTs) {
    _writeTs(w, 0x3, ptsTicks);
    _writeTs(w, 0x1, dtsTicks);
  } else {
    _writeTs(w, 0x2, ptsTicks);
  }
  w.writeBytes(payload);
  return w.toBytes();
}

void _writeTs(ByteWriter w, int prefix, int ts) {
  w.writeU8((prefix << 4) | (((ts >> 30) & 0x07) << 1) | 1);
  w.writeU16BE((((ts >> 15) & 0x7FFF) << 1) | 1);
  w.writeU16BE(((ts & 0x7FFF) << 1) | 1);
}

void _packetize(ByteWriter out, int pid, Uint8List payload, Map<int, int> cc,
    {int? pcrUs, bool randomAccess = false}) {
  cc.putIfAbsent(pid, () => 0);
  var offset = 0;
  var first = true;

  while (offset < payload.length || first) {
    final remaining = payload.length - offset;
    final hasPcr = first && pcrUs != null;
    final needAf = hasPcr || (randomAccess && first) || remaining < 184;

    out.writeU8(_sync);
    out.writeU8((first ? 0x40 : 0x00) | ((pid >> 8) & 0x1F));
    out.writeU8(pid & 0xFF);

    int take;
    if (!needAf) {
      out.writeU8(0x10 | (cc[pid]! & 0x0F));
      take = 184;
      out.writeBytes(Uint8List.sublistView(payload, offset, offset + take));
    } else {
      out.writeU8(0x30 | (cc[pid]! & 0x0F));
      final pcrBytes = hasPcr ? 6 : 0;
      final flagsLen = 1 + pcrBytes;
      final maxPayload = 184 - 1 - flagsLen;
      take = remaining < maxPayload ? remaining : maxPayload;
      final stuffing = maxPayload - take;
      out.writeU8(flagsLen + stuffing); // adaptation_field_length
      var flags = 0;
      if (randomAccess && first) flags |= 0x40;
      if (hasPcr) flags |= 0x10;
      out.writeU8(flags);
      if (hasPcr) {
        final base = _toTicks(pcrUs) & 0x1FFFFFFFF;
        out.writeU8((base >> 25) & 0xFF);
        out.writeU8((base >> 17) & 0xFF);
        out.writeU8((base >> 9) & 0xFF);
        out.writeU8((base >> 1) & 0xFF);
        out.writeU8(((base & 1) << 7) | 0x7E);
        out.writeU8(0x00);
      }
      for (var i = 0; i < stuffing; i++) {
        out.writeU8(0xFF);
      }
      out.writeBytes(Uint8List.sublistView(payload, offset, offset + take));
    }

    offset += take;
    cc[pid] = (cc[pid]! + 1) & 0x0F;
    first = false;
  }
}

// ══ Demux ══

MediaFile readTs(Uint8List data) {
  var pmtPid = -1;
  final streamTypes = <int, int>{}; // pid → stream_type
  final assemblers = <int, _PesAssembler>{};
  final collected = <int, List<_PesUnit>>{};

  void flush(int pid) {
    final a = assemblers[pid];
    if (a == null || a.isEmpty) return;
    final unit = a.take();
    if (unit != null) (collected[pid] ??= []).add(unit);
  }

  for (var i = 0; i + _packetSize <= data.length; i += _packetSize) {
    if (data[i] != _sync) continue;
    final b1 = data[i + 1], b2 = data[i + 2], b3 = data[i + 3];
    final pid = ((b1 & 0x1F) << 8) | b2;
    final pusi = (b1 & 0x40) != 0;
    final afc = (b3 >> 4) & 0x03;

    var p = i + 4;
    if (afc & 0x02 != 0) {
      final afLen = data[p];
      p += 1 + afLen;
    }
    if (afc & 0x01 == 0 || p >= i + _packetSize) continue;
    final payload = Uint8List.sublistView(data, p, i + _packetSize);

    if (pid == _pidPat) {
      pmtPid = _parsePat(payload);
    } else if (pid == pmtPid) {
      _parsePmt(payload, streamTypes);
    } else if (streamTypes.containsKey(pid)) {
      if (pusi) flush(pid);
      (assemblers[pid] ??= _PesAssembler()).push(payload);
    }
  }
  for (final pid in assemblers.keys) {
    flush(pid);
  }

  final tracks = <MediaTrack>[];
  streamTypes.forEach((pid, st) {
    final units = collected[pid];
    if (units == null || units.isEmpty) return;
    if (st == _stHer264 || st == _stHevc) {
      tracks.add(_buildVideoTrack(units, st == _stHevc ? 'hevc' : 'h264'));
    } else if (st == _stAac) {
      tracks.add(_buildAudioTrack(units));
    }
  });

  return MediaFile(tracks);
}

int _parsePat(Uint8List payload) {
  final ptr = payload[0];
  var p = 1 + ptr;
  p += 8; // table_id..last_section_number
  p += 2; // program_number
  final pmtPid = ((payload[p] & 0x1F) << 8) | payload[p + 1];
  return pmtPid;
}

void _parsePmt(Uint8List payload, Map<int, int> out) {
  final ptr = payload[0];
  var p = 1 + ptr;
  final sectionLen = ((payload[p + 1] & 0x0F) << 8) | payload[p + 2];
  final sectionEnd = p + 3 + sectionLen;
  p += 3; // table_id + section_length
  p += 5; // program_number..last_section_number
  p += 2; // PCR_PID
  final programInfoLen = ((payload[p] & 0x0F) << 8) | payload[p + 1];
  p += 2 + programInfoLen;
  final esEnd = sectionEnd - 4; // minus CRC
  while (p + 5 <= esEnd) {
    final streamType = payload[p];
    final esPid = ((payload[p + 1] & 0x1F) << 8) | payload[p + 2];
    final esInfoLen = ((payload[p + 3] & 0x0F) << 8) | payload[p + 4];
    out[esPid] = streamType;
    p += 5 + esInfoLen;
  }
}

MediaTrack _buildVideoTrack(List<_PesUnit> units, String codec) {
  Uint8List? config;
  final samples = <MediaSample>[];
  final pts = <int>[], dts = <int>[];
  final datas = <Uint8List>[];
  final syncs = <bool>[];

  for (final u in units) {
    final split = splitParamSets(u.data);
    config ??= split.avcC;
    datas.add(split.vclAnnexb);
    pts.add(_toUs(u.pts));
    dts.add(_toUs(u.dts));
    syncs.add(annexbHasIdr(u.data));
  }

  for (var i = 0; i < datas.length; i++) {
    final dur = i + 1 < dts.length
        ? dts[i + 1] - dts[i]
        : (i > 0 ? dts[i] - dts[i - 1] : 0);
    samples.add(MediaSample(
        data: datas[i], ptsUs: pts[i], dtsUs: dts[i], durationUs: dur, sync: syncs[i]));
  }

  return MediaTrack(
      type: MediaType.video, codec: codec, config: config, samples: samples);
}

MediaTrack _buildAudioTrack(List<_PesUnit> units) {
  Uint8List? asc;
  int? sampleRate, channels;
  final rows = <({int pts, Uint8List data})>[];

  for (final u in units) {
    var p = 0;
    var frameIdx = 0;
    while (p + 7 <= u.data.length) {
      final f = parseAdts(u.data, p);
      if (f == null) break;
      asc ??= f.asc;
      if (sampleRate == null) {
        final info = parseAsc(f.asc);
        sampleRate = info.sampleRate;
        channels = info.channelConfig;
      }
      final frameDurUs = sampleRate == 0 ? 0 : (1024 * 1000000 / sampleRate).round();
      rows.add((pts: _toUs(u.pts) + frameIdx * frameDurUs, data: f.payload));
      p += f.frameLength;
      frameIdx++;
    }
  }

  final samples = <MediaSample>[];
  for (var i = 0; i < rows.length; i++) {
    final dur = i + 1 < rows.length
        ? rows[i + 1].pts - rows[i].pts
        : (i > 0 ? rows[i].pts - rows[i - 1].pts : 0);
    samples.add(MediaSample(
        data: rows[i].data, ptsUs: rows[i].pts, dtsUs: rows[i].pts, durationUs: dur, sync: true));
  }

  return MediaTrack(
    type: MediaType.audio,
    codec: 'aac',
    config: asc,
    sampleRate: sampleRate,
    channels: channels,
    samples: samples,
  );
}

int _readTs(Uint8List b, int off) {
  final p0 = b[off];
  final p1 = (b[off + 1] << 8) | b[off + 2];
  final p2 = (b[off + 3] << 8) | b[off + 4];
  return (((p0 >> 1) & 0x07) << 30) | (((p1 >> 1) & 0x7FFF) << 15) | ((p2 >> 1) & 0x7FFF);
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= (b << 24) & 0xFFFFFFFF;
    for (var i = 0; i < 8; i++) {
      if (crc & 0x80000000 != 0) {
        crc = ((crc << 1) ^ 0x04C11DB7) & 0xFFFFFFFF;
      } else {
        crc = (crc << 1) & 0xFFFFFFFF;
      }
    }
  }
  return crc & 0xFFFFFFFF;
}

class _Ev {
  final int dtsUs;
  final bool isVideo;
  final MediaSample sample;
  _Ev(this.dtsUs, this.isVideo, this.sample);
}

class _PesUnit {
  final int pts;
  final int dts;
  final Uint8List data;
  _PesUnit(this.pts, this.dts, this.data);
}

/// Reassembles a PES packet across TS payloads and parses its header on [take].
class _PesAssembler {
  final BytesBuilder _buf = BytesBuilder();

  bool get isEmpty => _buf.isEmpty;

  void push(Uint8List payload) => _buf.add(payload);

  _PesUnit? take() {
    final bytes = _buf.toBytes();
    _buf.clear();
    if (bytes.length < 9 || bytes[0] != 0 || bytes[1] != 0 || bytes[2] != 1) {
      return null;
    }
    final flags2 = bytes[7];
    final ptsDts = (flags2 >> 6) & 0x03;
    final headerDataLen = bytes[8];
    var pts = 0, dts = 0;
    if (ptsDts & 0x02 != 0) {
      pts = _readTs(bytes, 9);
      dts = ptsDts == 0x03 ? _readTs(bytes, 14) : pts;
    }
    final esStart = 9 + headerDataLen;
    final es = esStart <= bytes.length
        ? Uint8List.sublistView(bytes, esStart)
        : Uint8List(0);
    return _PesUnit(pts, dts, es);
  }
}
