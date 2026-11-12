/// Ogg container demux and mux, scoped to Opus (`.opus`/`.ogg`).
///
/// Parses Ogg pages and reassembles packets via the segment (lacing) table.
/// For Opus the first two packets are OpusHead/OpusTags; the rest are audio
/// frames. Produces/consumes the neutral [MediaFile] model.
library;

import 'dart:typed_data';

import 'media.dart';

const int _opusFrameUs = 20000; // assumed per-packet duration (20 ms)
const List<int> _oggS = [0x4F, 0x67, 0x67, 0x53]; // "OggS"

int _u32le(Uint8List d, int p) => d[p] | (d[p + 1] << 8) | (d[p + 2] << 16) | (d[p + 3] << 24);

bool _isOpusHead(Uint8List p) =>
    p.length >= 8 &&
    p[0] == 0x4F && p[1] == 0x70 && p[2] == 0x75 && p[3] == 0x73 &&
    p[4] == 0x48 && p[5] == 0x65 && p[6] == 0x61 && p[7] == 0x64;

MediaFile readOgg(Uint8List data) {
  final packets = <int, List<Uint8List>>{};
  final partial = <int, BytesBuilder>{};
  final order = <int>[];

  var pos = 0;
  while (pos + 27 <= data.length &&
      data[pos] == _oggS[0] && data[pos + 1] == _oggS[1] &&
      data[pos + 2] == _oggS[2] && data[pos + 3] == _oggS[3]) {
    final serial = _u32le(data, pos + 14);
    final segCount = data[pos + 26];
    final segTable = pos + 27;
    var dataStart = segTable + segCount;
    var dataLen = 0;
    for (var i = 0; i < segCount; i++) {
      dataLen += data[segTable + i];
    }

    final pkts = packets.putIfAbsent(serial, () {
      order.add(serial);
      return <Uint8List>[];
    });
    final pb = partial.putIfAbsent(serial, () => BytesBuilder());

    var p = dataStart;
    for (var i = 0; i < segCount; i++) {
      final lace = data[segTable + i];
      pb.add(Uint8List.sublistView(data, p, p + lace));
      p += lace;
      if (lace < 255) {
        pkts.add(pb.toBytes());
        pb.clear();
      }
    }

    pos = dataStart + dataLen;
  }

  for (final serial in order) {
    final pk = packets[serial]!;
    if (pk.isNotEmpty && _isOpusHead(pk.first)) {
      return _opusTrack(pk);
    }
  }
  throw const FormatException('readOgg: no Opus stream found');
}

MediaFile _opusTrack(List<Uint8List> packets) {
  final head = packets.first;
  final channels = head.length > 9 ? head[9] : 2;
  final audio = packets.length > 2 ? packets.sublist(2) : const <Uint8List>[];

  final samples = <MediaSample>[];
  for (var i = 0; i < audio.length; i++) {
    samples.add(MediaSample(
      data: audio[i],
      ptsUs: i * _opusFrameUs,
      dtsUs: i * _opusFrameUs,
      durationUs: _opusFrameUs,
      sync: true,
    ));
  }
  return MediaFile([
    MediaTrack(
        type: MediaType.audio,
        codec: 'opus',
        config: head,
        sampleRate: 48000,
        channels: channels,
        samples: samples),
  ]);
}

// ── Mux ──

Uint8List writeOgg(MediaFile media, {int serial = 1}) {
  final t = media.tracks.firstWhere((t) => t.codec == 'opus',
      orElse: () => throw ArgumentError('writeOgg: no Opus track'));
  final channels = t.channels ?? 2;
  final head = t.config != null && _isOpusHead(t.config!) ? t.config! : _buildOpusHead(channels);
  final tags = _buildOpusTags();

  final out = BytesBuilder();
  var seq = 0;
  out.add(_page(head, serial: serial, seq: seq++, granule: 0, bos: true));
  out.add(_page(tags, serial: serial, seq: seq++, granule: 0));

  var granule = 0;
  for (var i = 0; i < t.samples.length; i++) {
    granule += 960; // 20 ms at 48 kHz
    final eos = i == t.samples.length - 1;
    out.add(_page(t.samples[i].data, serial: serial, seq: seq++, granule: granule, eos: eos));
  }
  return out.toBytes();
}

Uint8List _buildOpusHead(int channels) {
  final b = BytesBuilder();
  b.add('OpusHead'.codeUnits);
  b.addByte(1); // version
  b.addByte(channels);
  b.add([0x38, 0x01]); // pre-skip 312 (LE)
  b.add([0x80, 0xBB, 0x00, 0x00]); // input sample rate 48000 (LE)
  b.add([0x00, 0x00]); // output gain
  b.addByte(0); // mapping family
  return b.toBytes();
}

Uint8List _buildOpusTags() {
  final b = BytesBuilder();
  b.add('OpusTags'.codeUnits);
  b.add([0, 0, 0, 0]); // vendor length 0
  b.add([0, 0, 0, 0]); // comment list length 0
  return b.toBytes();
}

/// Build a single Ogg page carrying one complete [packet].
Uint8List _page(Uint8List packet, {required int serial, required int seq, required int granule, bool bos = false, bool eos = false}) {
  final lacing = <int>[];
  var remaining = packet.length;
  while (remaining >= 255) {
    lacing.add(255);
    remaining -= 255;
  }
  lacing.add(remaining); // final value < 255 terminates the packet

  final page = BytesBuilder();
  page.add(_oggS);
  page.addByte(0); // version
  page.addByte((bos ? 0x02 : 0x00) | (eos ? 0x04 : 0x00)); // header type
  // granule_position (8 bytes LE)
  var g = granule;
  for (var i = 0; i < 8; i++) {
    page.addByte(g & 0xFF);
    g >>= 8;
  }
  _addU32le(page, serial);
  _addU32le(page, seq);
  _addU32le(page, 0); // CRC placeholder
  page.addByte(lacing.length);
  page.add(lacing);
  page.add(packet);

  final bytes = page.toBytes();
  final crc = _oggCrc(bytes);
  bytes[22] = crc & 0xFF;
  bytes[23] = (crc >> 8) & 0xFF;
  bytes[24] = (crc >> 16) & 0xFF;
  bytes[25] = (crc >> 24) & 0xFF;
  return bytes;
}

void _addU32le(BytesBuilder b, int v) {
  b.addByte(v & 0xFF);
  b.addByte((v >> 8) & 0xFF);
  b.addByte((v >> 16) & 0xFF);
  b.addByte((v >> 24) & 0xFF);
}

int _oggCrc(Uint8List bytes) {
  var crc = 0;
  for (final b in bytes) {
    crc ^= (b << 24) & 0xFFFFFFFF;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 0x80000000) != 0 ? ((crc << 1) ^ 0x04C11DB7) & 0xFFFFFFFF : (crc << 1) & 0xFFFFFFFF;
    }
  }
  return crc & 0xFFFFFFFF;
}
