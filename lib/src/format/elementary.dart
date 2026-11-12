/// Raw elementary-stream containers: ADTS (`.aac`) and Annex-B (`.h264`).
///
/// These carry no timestamps, so PTS is synthesized (AAC: 1024 samples/frame;
/// H.264: a fixed frame rate). They demux/mux against the neutral [MediaFile]
/// so raw streams can be probed and transmuxed into real containers.
library;

import 'dart:typed_data';

import '../bitstream/adts.dart';
import '../bitstream/nalu.dart';
import 'media.dart';

// ── ADTS (.aac) ──

MediaFile readAdtsStream(Uint8List data) {
  int sampleRate = 0, channels = 0;
  Uint8List? asc;
  final rows = <({int pts, Uint8List data})>[];

  var p = 0, idx = 0;
  while (p + 7 <= data.length) {
    final f = parseAdts(data, p);
    if (f == null) {
      p++; // resync
      continue;
    }
    asc ??= f.asc;
    if (sampleRate == 0) {
      final info = parseAsc(f.asc);
      sampleRate = info.sampleRate;
      channels = info.channelConfig;
    }
    final durUs = sampleRate == 0 ? 0 : (1024 * 1000000 / sampleRate).round();
    rows.add((pts: idx * durUs, data: f.payload));
    p += f.frameLength;
    idx++;
  }

  final durUs = sampleRate == 0 ? 0 : (1024 * 1000000 / sampleRate).round();
  final samples = [
    for (final r in rows)
      MediaSample(data: r.data, ptsUs: r.pts, dtsUs: r.pts, durationUs: durUs, sync: true),
  ];
  return MediaFile([
    MediaTrack(
        type: MediaType.audio,
        codec: 'aac',
        config: asc,
        sampleRate: sampleRate,
        channels: channels,
        samples: samples),
  ]);
}

Uint8List writeAdtsStream(MediaFile media) {
  final t = media.tracks.firstWhere((t) => t.codec == 'aac',
      orElse: () => throw ArgumentError('writeAdtsStream: no AAC track'));
  final asc = t.config ?? buildAsc(sampleRate: t.sampleRate ?? 48000, channels: t.channels ?? 2);
  final b = BytesBuilder();
  for (final s in t.samples) {
    b.add(wrapAdts(s.data, asc));
  }
  return b.toBytes();
}

// ── Annex-B (.h264) ──

Uint8List _annexbOf(List<Uint8List> nalus) {
  final b = BytesBuilder();
  for (final nal in nalus) {
    b.add(const [0, 0, 0, 1]);
    b.add(nal);
  }
  return b.toBytes();
}

MediaFile readAnnexbStream(Uint8List data, {num frameRate = 30}) {
  // Group NALs into access units (new AU at an AUD, or at a VCL NAL when the
  // current AU already holds one).
  final aus = <List<Uint8List>>[];
  var cur = <Uint8List>[];
  var curHasVcl = false;
  for (final nal in splitAnnexbNalus(data)) {
    final t = nalType(nal);
    final isVcl = t >= 1 && t <= 5;
    if (t == nalAud || (isVcl && curHasVcl)) {
      if (cur.isNotEmpty) aus.add(cur);
      cur = [];
      curHasVcl = false;
    }
    if (t == nalAud) continue;
    cur.add(nal);
    if (isVcl) curHasVcl = true;
  }
  if (cur.isNotEmpty) aus.add(cur);

  Uint8List? config;
  final durUs = (1000000 / frameRate).round();
  final samples = <MediaSample>[];
  for (var i = 0; i < aus.length; i++) {
    final auAnnexb = _annexbOf(aus[i]);
    final split = splitParamSets(auAnnexb);
    config ??= split.avcC;
    samples.add(MediaSample(
      data: split.vclAnnexb,
      ptsUs: i * durUs,
      dtsUs: i * durUs,
      durationUs: durUs,
      sync: annexbHasIdr(auAnnexb),
    ));
  }
  return MediaFile([
    MediaTrack(type: MediaType.video, codec: 'h264', config: config, samples: samples),
  ]);
}

Uint8List writeAnnexbStream(MediaFile media) {
  final t = media.tracks.firstWhere((t) => t.codec == 'h264',
      orElse: () => throw ArgumentError('writeAnnexbStream: no H.264 track'));
  final b = BytesBuilder();
  for (final s in t.samples) {
    if (s.sync && t.config != null) {
      b.add(annexbParamSetsFromAvcC(t.config!));
    }
    b.add(s.data);
  }
  return b.toBytes();
}
