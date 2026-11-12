/// The pluggable video codec seam: interfaces a native backend implements so
/// the (otherwise pure-Dart) toolkit can decode/encode video, plus a track
/// transcode driver built on them.
///
/// Video codecs are out of scope for pure Dart (see PLAN.md); a caller supplies
/// a [VideoDecoderBackend]/[VideoEncoderBackend] (e.g. wrapping a native
/// library) and [transcodeVideoTrack] wires them through the neutral model.
library;

import 'dart:typed_data';

import '../format/media.dart';

/// A raw decoded video frame (tightly-packed I420).
class RawVideoFrame {
  final Uint8List i420;
  final int width;
  final int height;
  final int ptsUs;
  final int durationUs;
  const RawVideoFrame({
    required this.i420,
    required this.width,
    required this.height,
    required this.ptsUs,
    this.durationUs = 0,
  });
}

/// An encoded sample emitted by an encoder backend.
class EncodedSample {
  final Uint8List data;
  final int ptsUs;
  final int dtsUs;
  final int durationUs;
  final bool sync;
  const EncodedSample({
    required this.data,
    required this.ptsUs,
    required this.dtsUs,
    required this.durationUs,
    required this.sync,
  });
}

abstract interface class VideoDecoderBackend {
  void configure({required String codec, Uint8List? config, int? width, int? height});

  /// Decode one coded sample; may yield zero or more frames (reordering/buffering).
  List<RawVideoFrame> decode(MediaSample sample);

  /// Drain buffered frames at end of stream.
  List<RawVideoFrame> flush();

  void close();
}

abstract interface class VideoEncoderBackend {
  void configure({
    required String codec,
    required int width,
    required int height,
    int? bitrate,
    num? frameRate,
  });

  List<EncodedSample> encode(RawVideoFrame frame);

  List<EncodedSample> flush();

  /// Codec configuration record (e.g. `avcC`), available after the first sample.
  Uint8List? get config;

  void close();
}

/// Transcode a video [track] to [toCodec] by piping it through the injected
/// [decoder] and [encoder] backends. Audio/other tracks should be handled by
/// the audio transcode path or copied as-is.
MediaTrack transcodeVideoTrack(
  MediaTrack track, {
  required VideoDecoderBackend decoder,
  required VideoEncoderBackend encoder,
  required String toCodec,
  int? bitrate,
  num? frameRate,
}) {
  if (track.type != MediaType.video) {
    throw ArgumentError('transcodeVideoTrack: not a video track (${track.codec})');
  }
  decoder.configure(codec: track.codec, config: track.config, width: track.width, height: track.height);
  encoder.configure(
      codec: toCodec,
      width: track.width ?? 0,
      height: track.height ?? 0,
      bitrate: bitrate,
      frameRate: frameRate);

  final out = <MediaSample>[];
  void emit(EncodedSample e) => out.add(MediaSample(
      data: e.data, ptsUs: e.ptsUs, dtsUs: e.dtsUs, durationUs: e.durationUs, sync: e.sync));

  for (final s in track.samples) {
    for (final frame in decoder.decode(s)) {
      for (final e in encoder.encode(frame)) {
        emit(e);
      }
    }
  }
  for (final frame in decoder.flush()) {
    for (final e in encoder.encode(frame)) {
      emit(e);
    }
  }
  for (final e in encoder.flush()) {
    emit(e);
  }

  final cfg = encoder.config;
  decoder.close();
  encoder.close();

  return MediaTrack(
    type: MediaType.video,
    codec: toCodec,
    config: cfg,
    width: track.width,
    height: track.height,
    samples: out,
  );
}
