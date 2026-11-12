/// Container-neutral media model used for transmuxing between formats.
///
/// Canonical per-codec forms (so every (de)muxer agrees):
///  - **H.264/HEVC**: `sample.data` is an Annex-B VCL access unit (no SPS/PPS);
///    `track.config` is the `avcC`/`hvcC` record.
///  - **AAC**: `sample.data` is a raw AAC frame; `track.config` is the ASC.
///
/// Timestamps are normalized to microseconds.
library;

import 'dart:typed_data';

import '../bitstream/nalu.dart';
import 'mp4.dart';

enum MediaType { video, audio }

class MediaSample {
  final Uint8List data;
  final int ptsUs;
  final int dtsUs;
  final int durationUs;
  final bool sync;
  const MediaSample({
    required this.data,
    required this.ptsUs,
    required this.dtsUs,
    required this.durationUs,
    required this.sync,
  });
}

class MediaTrack {
  final MediaType type;
  final String codec; // h264 | hevc | aac | opus
  final Uint8List? config;
  final int? width;
  final int? height;
  final int? sampleRate;
  final int? channels;
  final List<MediaSample> samples;
  const MediaTrack({
    required this.type,
    required this.codec,
    required this.config,
    this.width,
    this.height,
    this.sampleRate,
    this.channels,
    required this.samples,
  });
}

class MediaFile {
  final List<MediaTrack> tracks;
  const MediaFile(this.tracks);
}

String _normalizeCodec(String fourcc) {
  switch (fourcc) {
    case 'avc1':
    case 'avc3':
      return 'h264';
    case 'hvc1':
    case 'hev1':
      return 'hevc';
    case 'vp08':
      return 'vp8';
    case 'vp09':
      return 'vp9';
    case 'av01':
      return 'av1';
    case 'mp4a':
      return 'aac';
    case 'Opus':
    case 'opus':
      return 'opus';
    default:
      return fourcc;
  }
}

String _mp4Codec(String codec) {
  switch (codec) {
    case 'h264':
      return 'avc1';
    case 'hevc':
      return 'hvc1';
    case 'vp8':
      return 'vp08';
    case 'vp9':
      return 'vp09';
    case 'av1':
      return 'av01';
    case 'aac':
      return 'mp4a';
    case 'opus':
      return 'Opus';
    default:
      return codec;
  }
}

int _rescale(int value, int from, int to) =>
    from == 0 ? 0 : (value * to / from).round();

/// Adapt a demuxed MP4 into the neutral model.
MediaFile mp4ToMedia(Mp4File mp4) {
  final tracks = <MediaTrack>[];
  for (final t in mp4.tracks) {
    final codec = _normalizeCodec(t.codec);
    final isVideo = t.type == Mp4TrackType.video;
    final samples = <MediaSample>[];
    for (var i = 0; i < t.samples.length; i++) {
      final s = t.samples[i];
      final nextDts = i + 1 < t.samples.length ? t.samples[i + 1].dtsTicks : null;
      final durTicks = nextDts != null
          ? nextDts - s.dtsTicks
          : (samples.isNotEmpty ? t.samples[i].dtsTicks - t.samples[i - 1].dtsTicks : 0);
      final bytes = codec == 'h264' || codec == 'hevc'
          ? avccToAnnexb(mp4.sampleBytes(s))
          : mp4.sampleBytes(s);
      samples.add(MediaSample(
        data: bytes,
        ptsUs: _rescale(s.ptsTicks, t.timescale, 1000000),
        dtsUs: _rescale(s.dtsTicks, t.timescale, 1000000),
        durationUs: _rescale(durTicks, t.timescale, 1000000),
        sync: s.sync,
      ));
    }
    tracks.add(MediaTrack(
      type: isVideo ? MediaType.video : MediaType.audio,
      codec: codec,
      config: t.config,
      width: t.width,
      height: t.height,
      sampleRate: t.sampleRate,
      channels: t.channels,
      samples: samples,
    ));
  }
  return MediaFile(tracks);
}

/// Adapt the neutral model into MP4 mux tracks.
Uint8List mediaToMp4(MediaFile media) {
  final muxTracks = <Mp4MuxTrack>[];
  for (final t in media.tracks) {
    final isVideo = t.type == MediaType.video;
    final timescale = isVideo ? 90000 : (t.sampleRate ?? 48000);
    final samples = <Mp4MuxSample>[];
    for (final s in t.samples) {
      final data = t.codec == 'h264' || t.codec == 'hevc'
          ? annexbToAvccSample(s.data)
          : s.data;
      samples.add(Mp4MuxSample(
        data: data,
        durationTicks: _rescale(s.durationUs, 1000000, timescale),
        ctsOffset: _rescale(s.ptsUs - s.dtsUs, 1000000, timescale),
        sync: s.sync,
      ));
    }
    muxTracks.add(Mp4MuxTrack(
      type: isVideo ? Mp4TrackType.video : Mp4TrackType.audio,
      codec: _mp4Codec(t.codec),
      config: t.config ?? Uint8List(0),
      timescale: timescale,
      width: t.width,
      height: t.height,
      sampleRate: t.sampleRate,
      channels: t.channels,
      samples: samples,
    ));
  }
  return writeMp4(muxTracks);
}
