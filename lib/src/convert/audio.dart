/// Audio conversion (a focused `swresample` subset): sample-rate conversion,
/// channel up/down-mix, sample-format conversion (s16 ⇄ f32), and
/// interleaved ⇄ planar layout. PCM is interleaved Int16 unless noted.
library;

import 'dart:typed_data';

/// Linear-interpolating sample-rate conversion of interleaved PCM16.
Int16List resampleLinear(Int16List pcm, int fromRate, int toRate, int channels) {
  if (fromRate == toRate) return Int16List.fromList(pcm);
  final inFrames = pcm.length ~/ channels;
  if (inFrames == 0) return Int16List(0);
  final outFrames = (inFrames * toRate / fromRate).round();
  final out = Int16List(outFrames * channels);
  final ratio = fromRate / toRate;

  for (var i = 0; i < outFrames; i++) {
    final src = i * ratio;
    final i0 = src.floor();
    final i1 = i0 + 1 < inFrames ? i0 + 1 : i0;
    final frac = src - i0;
    for (var c = 0; c < channels; c++) {
      final a = pcm[i0 * channels + c];
      final b = pcm[i1 * channels + c];
      out[i * channels + c] = (a + (b - a) * frac).round();
    }
  }
  return out;
}

/// Up/down-mix between mono and stereo (1 ⇄ 2 channels).
Int16List mixChannels(Int16List pcm, int fromChannels, int toChannels) {
  if (fromChannels == toChannels) return Int16List.fromList(pcm);
  final frames = pcm.length ~/ fromChannels;

  if (fromChannels == 1 && toChannels == 2) {
    final out = Int16List(frames * 2);
    for (var i = 0; i < frames; i++) {
      out[i * 2] = pcm[i];
      out[i * 2 + 1] = pcm[i];
    }
    return out;
  }
  if (fromChannels == 2 && toChannels == 1) {
    final out = Int16List(frames);
    for (var i = 0; i < frames; i++) {
      out[i] = ((pcm[i * 2] + pcm[i * 2 + 1]) / 2).round();
    }
    return out;
  }
  throw ArgumentError(
      'mixChannels: only mono↔stereo supported (got $fromChannels→$toChannels)');
}

/// PCM16 → normalized Float32 in [-1, 1).
Float32List s16ToF32(Int16List pcm) {
  final out = Float32List(pcm.length);
  for (var i = 0; i < pcm.length; i++) {
    out[i] = pcm[i] / 32768.0;
  }
  return out;
}

/// Normalized Float32 → PCM16 (clamped).
Int16List f32ToS16(Float32List pcm) {
  final out = Int16List(pcm.length);
  for (var i = 0; i < pcm.length; i++) {
    final v = (pcm[i] * 32767.0).round();
    out[i] = v < -32768 ? -32768 : (v > 32767 ? 32767 : v);
  }
  return out;
}

/// Interleaved PCM16 → per-channel planar buffers.
List<Int16List> interleavedToPlanar(Int16List pcm, int channels) {
  final frames = pcm.length ~/ channels;
  final planes = List<Int16List>.generate(channels, (_) => Int16List(frames));
  for (var i = 0; i < frames; i++) {
    for (var c = 0; c < channels; c++) {
      planes[c][i] = pcm[i * channels + c];
    }
  }
  return planes;
}

/// Per-channel planar buffers → interleaved PCM16.
Int16List planarToInterleaved(List<Int16List> planes) {
  if (planes.isEmpty) return Int16List(0);
  final channels = planes.length;
  final frames = planes.first.length;
  final out = Int16List(frames * channels);
  for (var i = 0; i < frames; i++) {
    for (var c = 0; c < channels; c++) {
      out[i * channels + c] = planes[c][i];
    }
  }
  return out;
}
