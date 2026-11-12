/// Audio transcode graph: decode → (resample / channel-mix) → encode.
///
/// The re-encoding counterpart to transmux. Pure Dart end to end using the
/// WAV + FLAC codecs and the conversion layer — no native backend needed for
/// audio. (Video transcode would plug a native codec seam in here.)
library;

import 'dart:io';
import 'dart:typed_data';

import '../codec/flac.dart';
import '../convert/audio.dart';
import '../format/wav.dart';

/// Decoded interleaved PCM16 audio.
class AudioBuffer {
  final Int16List samples; // interleaved
  final int sampleRate;
  final int channels;
  const AudioBuffer(this.samples, this.sampleRate, this.channels);

  int get frameCount => channels == 0 ? 0 : samples.length ~/ channels;
}

Int16List _wavToS16(WavAudio w) {
  final d = w.data;
  if (w.format == WavFormat.ieeeFloat && w.bitsPerSample == 32) {
    return f32ToS16(Float32List.view(d.buffer, d.offsetInBytes, d.length ~/ 4));
  }
  switch (w.bitsPerSample) {
    case 16:
      return Int16List.fromList(w.asInt16());
    case 8: // WAV 8-bit PCM is unsigned
      return Int16List.fromList([for (final b in d) (b - 128) * 256]);
    case 24:
      final n = d.length ~/ 3;
      final out = Int16List(n);
      for (var i = 0; i < n; i++) {
        out[i] = d[i * 3 + 1] | (d[i * 3 + 2] << 8); // top 16 bits of 24-bit LE
      }
      return out;
    case 32:
      final bd = ByteData.sublistView(d);
      final n = d.length ~/ 4;
      final out = Int16List(n);
      for (var i = 0; i < n; i++) {
        out[i] = bd.getInt32(i * 4, Endian.little) >> 16;
      }
      return out;
    default:
      throw FormatException('decodeAudio: unsupported WAV depth ${w.bitsPerSample}');
  }
}

/// Decode WAV or FLAC bytes to interleaved PCM16.
AudioBuffer decodeAudio(Uint8List input) {
  if (input.length >= 12 &&
      input[0] == 0x52 && input[1] == 0x49 && input[2] == 0x46 && input[3] == 0x46) {
    final w = readWav(input);
    return AudioBuffer(_wavToS16(w), w.sampleRate, w.channels);
  }
  if (input.length >= 4 &&
      input[0] == 0x66 && input[1] == 0x4C && input[2] == 0x61 && input[3] == 0x43) {
    final f = decodeFlac(input);
    return AudioBuffer(f.toInterleavedInt16(), f.sampleRate, f.channels);
  }
  throw const FormatException('decodeAudio: want WAV or FLAC input');
}

/// Encode interleaved PCM16 to [format] (`wav` or `flac`).
Uint8List encodeAudio(AudioBuffer buf, String format) {
  switch (format) {
    case 'wav':
      return writeWavPcm16(sampleRate: buf.sampleRate, channels: buf.channels, samples: buf.samples);
    case 'flac':
      return encodeFlacInt16(interleaved: buf.samples, sampleRate: buf.sampleRate, channels: buf.channels);
    default:
      throw ArgumentError("encodeAudio: format must be 'wav' or 'flac' (got '$format')");
  }
}

/// Re-encode [input] (WAV/FLAC) to [to] (`wav`/`flac`), optionally changing
/// [sampleRate] and/or [channels].
Uint8List transcodeAudio(Uint8List input, {required String to, int? sampleRate, int? channels}) {
  var buf = decodeAudio(input);

  if (channels != null && channels != buf.channels) {
    buf = AudioBuffer(mixChannels(buf.samples, buf.channels, channels), buf.sampleRate, channels);
  }
  if (sampleRate != null && sampleRate != buf.sampleRate) {
    buf = AudioBuffer(
        resampleLinear(buf.samples, buf.sampleRate, sampleRate, buf.channels), sampleRate, buf.channels);
  }
  return encodeAudio(buf, to);
}

/// Transcode a file on disk, inferring the target format from its extension.
void transcodeAudioFile(String inputPath, String outputPath, {int? sampleRate, int? channels}) {
  final ext = outputPath.toLowerCase();
  final to = ext.endsWith('.flac')
      ? 'flac'
      : ext.endsWith('.wav')
          ? 'wav'
          : throw ArgumentError('transcodeAudioFile: cannot infer format from "$outputPath"');
  final out = transcodeAudio(File(inputPath).readAsBytesSync(),
      to: to, sampleRate: sampleRate, channels: channels);
  File(outputPath).writeAsBytesSync(out);
}
