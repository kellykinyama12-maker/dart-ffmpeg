/// Matroska / WebM demux and a minimal mux, over the neutral [MediaFile] model.
///
/// Demux: EBML → Segment → Info/Tracks/Cluster, reading SimpleBlock (and
/// BlockGroup/Block) frames. Mux: a single Cluster of SimpleBlocks. No lacing.
/// Video H.264 uses AVCC + `avcC` CodecPrivate (converted to/from the neutral
/// Annex-B form); VP8/VP9/Opus/AAC pass through with CodecPrivate as config.
library;

import 'dart:typed_data';

import '../bitstream/nalu.dart';
import '../io/ebml.dart';
import 'media.dart';

const int _idEbmlHeader = 0x1A45DFA3;
const int _idSegment = 0x18538067;
const int _idInfo = 0x1549A966;
const int _idTimecodeScale = 0x2AD7B1;
const int _idTracks = 0x1654AE6B;
const int _idTrackEntry = 0xAE;
const int _idTrackNumber = 0xD7;
const int _idTrackUID = 0x73C5;
const int _idTrackType = 0x83;
const int _idCodecID = 0x86;
const int _idCodecPrivate = 0x63A2;
const int _idVideo = 0xE0;
const int _idPixelWidth = 0xB0;
const int _idPixelHeight = 0xBA;
const int _idAudio = 0xE1;
const int _idSamplingFreq = 0xB5;
const int _idChannels = 0x9F;
const int _idCluster = 0x1F43B675;
const int _idTimecode = 0xE7;
const int _idSimpleBlock = 0xA3;
const int _idBlockGroup = 0xA0;
const int _idBlock = 0xA1;
const int _idReferenceBlock = 0xFB;

String _codecFromMkv(String id) {
  switch (id) {
    case 'V_VP8':
      return 'vp8';
    case 'V_VP9':
      return 'vp9';
    case 'V_MPEG4/ISO/AVC':
      return 'h264';
    case 'V_MPEGH/ISO/HEVC':
      return 'hevc';
    case 'A_OPUS':
      return 'opus';
    case 'A_AAC':
      return 'aac';
    case 'A_VORBIS':
      return 'vorbis';
    default:
      return id;
  }
}

String _mkvCodecId(String codec) {
  switch (codec) {
    case 'vp8':
      return 'V_VP8';
    case 'vp9':
      return 'V_VP9';
    case 'h264':
      return 'V_MPEG4/ISO/AVC';
    case 'hevc':
      return 'V_MPEGH/ISO/HEVC';
    case 'opus':
      return 'A_OPUS';
    case 'aac':
      return 'A_AAC';
    case 'vorbis':
      return 'A_VORBIS';
    default:
      return codec;
  }
}

class _MkvTrack {
  int number = 0;
  MediaType type = MediaType.video;
  String codec = '';
  Uint8List? config;
  int? width, height, sampleRate, channels;
  final List<({int ptsUs, bool sync, Uint8List data})> raw = [];
}

MediaFile readMatroska(Uint8List data) {
  // Locate the Segment among the top-level elements.
  EbmlElement? segment;
  for (final e in ebmlElements(data, 0, data.length)) {
    if (e.id == _idSegment) {
      segment = e;
      break;
    }
    if (e.id != _idEbmlHeader) break;
  }
  if (segment == null) {
    throw const FormatException('readMatroska: no Segment element');
  }

  var timecodeScale = 1000000; // ns per tick (default 1 ms)
  final tracks = <int, _MkvTrack>{};
  final order = <int>[];

  for (final e in ebmlElements(data, segment.dataStart, segment.dataEnd)) {
    if (e.id == _idInfo) {
      for (final c in ebmlElements(data, e.dataStart, e.dataEnd)) {
        if (c.id == _idTimecodeScale) {
          timecodeScale = ebmlUint(data, c.dataStart, c.dataEnd);
        }
      }
    } else if (e.id == _idTracks) {
      for (final te in ebmlElements(data, e.dataStart, e.dataEnd)) {
        if (te.id != _idTrackEntry) continue;
        final t = _parseTrackEntry(data, te);
        tracks[t.number] = t;
        order.add(t.number);
      }
    } else if (e.id == _idCluster) {
      _parseCluster(data, e, timecodeScale, tracks);
    }
  }

  final out = <MediaTrack>[];
  for (final num in order) {
    final t = tracks[num]!;
    out.add(_finalizeTrack(t));
  }
  return MediaFile(out);
}

_MkvTrack _parseTrackEntry(Uint8List data, EbmlElement te) {
  final t = _MkvTrack();
  for (final c in ebmlElements(data, te.dataStart, te.dataEnd)) {
    switch (c.id) {
      case _idTrackNumber:
        t.number = ebmlUint(data, c.dataStart, c.dataEnd);
      case _idTrackType:
        t.type = ebmlUint(data, c.dataStart, c.dataEnd) == 2 ? MediaType.audio : MediaType.video;
      case _idCodecID:
        t.codec = _codecFromMkv(String.fromCharCodes(data, c.dataStart, c.dataEnd).trim());
      case _idCodecPrivate:
        t.config = Uint8List.sublistView(data, c.dataStart, c.dataEnd);
      case _idVideo:
        for (final v in ebmlElements(data, c.dataStart, c.dataEnd)) {
          if (v.id == _idPixelWidth) t.width = ebmlUint(data, v.dataStart, v.dataEnd);
          if (v.id == _idPixelHeight) t.height = ebmlUint(data, v.dataStart, v.dataEnd);
        }
      case _idAudio:
        for (final a in ebmlElements(data, c.dataStart, c.dataEnd)) {
          if (a.id == _idSamplingFreq) {
            t.sampleRate = ebmlFloat(data, a.dataStart, a.dataEnd).round();
          }
          if (a.id == _idChannels) t.channels = ebmlUint(data, a.dataStart, a.dataEnd);
        }
    }
  }
  return t;
}

void _parseCluster(Uint8List data, EbmlElement cluster, int timecodeScale, Map<int, _MkvTrack> tracks) {
  var clusterTc = 0;
  for (final e in ebmlElements(data, cluster.dataStart, cluster.dataEnd)) {
    if (e.id == _idTimecode) {
      clusterTc = ebmlUint(data, e.dataStart, e.dataEnd);
    } else if (e.id == _idSimpleBlock) {
      _parseBlock(data, e.dataStart, e.dataEnd, clusterTc, timecodeScale, tracks, simple: true);
    } else if (e.id == _idBlockGroup) {
      var hasRef = false;
      EbmlElement? block;
      for (final g in ebmlElements(data, e.dataStart, e.dataEnd)) {
        if (g.id == _idBlock) block = g;
        if (g.id == _idReferenceBlock) hasRef = true;
      }
      if (block != null) {
        _parseBlock(data, block.dataStart, block.dataEnd, clusterTc, timecodeScale, tracks,
            simple: false, keyframe: !hasRef);
      }
    }
  }
}

void _parseBlock(Uint8List data, int start, int end, int clusterTc, int timecodeScale,
    Map<int, _MkvTrack> tracks,
    {required bool simple, bool keyframe = false}) {
  final (trackNum, vlen) = readEbmlSize(data, start);
  var p = start + vlen;
  final rel = (data[p] << 8) | data[p + 1];
  final relSigned = rel >= 0x8000 ? rel - 0x10000 : rel;
  p += 2;
  final flags = data[p++];
  final sync = simple ? (flags & 0x80) != 0 : keyframe;
  final frame = Uint8List.sublistView(data, p, end);
  final track = tracks[trackNum];
  if (track == null) return;
  final ptsUs = ((clusterTc + relSigned) * timecodeScale / 1000).round();
  track.raw.add((ptsUs: ptsUs, sync: sync, data: frame));
}

MediaTrack _finalizeTrack(_MkvTrack t) {
  final samples = <MediaSample>[];
  for (var i = 0; i < t.raw.length; i++) {
    final r = t.raw[i];
    final dur = i + 1 < t.raw.length
        ? t.raw[i + 1].ptsUs - r.ptsUs
        : (i > 0 ? r.ptsUs - t.raw[i - 1].ptsUs : 0);
    final bytes = t.codec == 'h264' || t.codec == 'hevc' ? avccToAnnexb(r.data) : r.data;
    samples.add(MediaSample(
        data: bytes, ptsUs: r.ptsUs, dtsUs: r.ptsUs, durationUs: dur, sync: r.sync));
  }
  return MediaTrack(
    type: t.type,
    codec: t.codec,
    config: t.config,
    width: t.width,
    height: t.height,
    sampleRate: t.sampleRate,
    channels: t.channels,
    samples: samples,
  );
}

// ── Mux ──

Uint8List writeMatroska(MediaFile media, {String docType = 'webm'}) {
  const scale = 1000000; // 1 ms

  final header = ebmlElement(_idEbmlHeader, [
    ...ebmlElement(0x4286, ebmlUintBytes(1)), // EBMLVersion
    ...ebmlElement(0x42F7, ebmlUintBytes(1)), // EBMLReadVersion
    ...ebmlElement(0x42F2, ebmlUintBytes(4)), // EBMLMaxIDLength
    ...ebmlElement(0x42F3, ebmlUintBytes(8)), // EBMLMaxSizeLength
    ...ebmlElement(0x4282, docType.codeUnits), // DocType
    ...ebmlElement(0x4287, ebmlUintBytes(2)), // DocTypeVersion
    ...ebmlElement(0x4285, ebmlUintBytes(2)), // DocTypeReadVersion
  ]);

  final info = ebmlElement(_idInfo, [
    ...ebmlElement(_idTimecodeScale, ebmlUintBytes(scale)),
  ]);

  final trackEntries = <int>[];
  for (var i = 0; i < media.tracks.length; i++) {
    trackEntries.addAll(_trackEntry(i + 1, media.tracks[i]));
  }
  final tracks = ebmlElement(_idTracks, trackEntries);

  // One cluster at timecode 0; interleave blocks by PTS.
  final events = <({int trackNum, int ptsMs, bool sync, Uint8List data})>[];
  for (var i = 0; i < media.tracks.length; i++) {
    final t = media.tracks[i];
    for (final s in t.samples) {
      final data = t.codec == 'h264' || t.codec == 'hevc'
          ? annexbToAvccSample(s.data)
          : s.data;
      events.add((trackNum: i + 1, ptsMs: (s.ptsUs / 1000).round(), sync: s.sync, data: data));
    }
  }
  events.sort((a, b) => a.ptsMs.compareTo(b.ptsMs));

  final clusterBody = <int>[...ebmlElement(_idTimecode, ebmlUintBytes(0))];
  for (final e in events) {
    clusterBody.addAll(_simpleBlock(e.trackNum, e.ptsMs, e.sync, e.data));
  }
  final cluster = ebmlElement(_idCluster, clusterBody);

  final segment = ebmlElement(_idSegment, [...info, ...tracks, ...cluster]);
  return Uint8List.fromList([...header, ...segment]);
}

Uint8List _trackEntry(int number, MediaTrack t) {
  final children = <int>[
    ...ebmlElement(_idTrackNumber, ebmlUintBytes(number)),
    ...ebmlElement(_idTrackUID, ebmlUintBytes(number)),
    ...ebmlElement(_idTrackType, ebmlUintBytes(t.type == MediaType.video ? 1 : 2)),
    ...ebmlElement(_idCodecID, _mkvCodecId(t.codec).codeUnits),
  ];
  if (t.config != null && t.config!.isNotEmpty) {
    children.addAll(ebmlElement(_idCodecPrivate, t.config!));
  }
  if (t.type == MediaType.video) {
    children.addAll(ebmlElement(_idVideo, [
      ...ebmlElement(_idPixelWidth, ebmlUintBytes(t.width ?? 0)),
      ...ebmlElement(_idPixelHeight, ebmlUintBytes(t.height ?? 0)),
    ]));
  } else {
    children.addAll(ebmlElement(_idAudio, [
      ...ebmlElement(_idSamplingFreq, ebmlFloatBytes((t.sampleRate ?? 48000).toDouble())),
      ...ebmlElement(_idChannels, ebmlUintBytes(t.channels ?? 2)),
    ]));
  }
  return ebmlElement(_idTrackEntry, children);
}

Uint8List _simpleBlock(int trackNum, int ptsMs, bool sync, Uint8List frame) {
  final body = <int>[
    ...ebmlSizeBytes(trackNum),
    (ptsMs >> 8) & 0xFF,
    ptsMs & 0xFF,
    sync ? 0x80 : 0x00,
    ...frame,
  ];
  return ebmlElement(_idSimpleBlock, body);
}
