/// WAV (RIFF/WAVE) container reader and writer.
///
/// Supports linear PCM (8/16/24/32-bit) and IEEE float (32/64-bit), including
/// the WAVE_FORMAT_EXTENSIBLE wrapper. Audio payload is carried as raw
/// interleaved little-endian samples; higher layers interpret per [format].
library;

import 'dart:typed_data';

import '../io/byte_reader.dart';
import '../io/byte_writer.dart';

/// WAV sample encoding.
enum WavFormat { pcmInt, ieeeFloat }

// WAVE format tags.
const int _fmtPcm = 0x0001;
const int _fmtFloat = 0x0003;
const int _fmtExtensible = 0xFFFE;

/// A decoded WAV file: format description + raw interleaved sample bytes.
class WavAudio {
  final int sampleRate;
  final int channels;
  final int bitsPerSample;
  final WavFormat format;
  final Uint8List data; // interleaved, little-endian

  WavAudio({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.format,
    required this.data,
  });

  int get bytesPerSample => bitsPerSample ~/ 8;
  int get frameSize => bytesPerSample * channels;
  int get frameCount => frameSize == 0 ? 0 : data.length ~/ frameSize;

  Duration get duration => Duration(
      microseconds: sampleRate == 0 ? 0 : (frameCount * 1000000 / sampleRate).round());

  /// FFmpeg-style codec string, e.g. `pcm_s16le`, `pcm_f32le`.
  String get codecString {
    if (format == WavFormat.ieeeFloat) return 'pcm_f${bitsPerSample}le';
    if (bitsPerSample == 8) return 'pcm_u8'; // 8-bit PCM is unsigned in WAV
    return 'pcm_s${bitsPerSample}le';
  }

  /// The payload reinterpreted as 16-bit samples (only valid for 16-bit PCM).
  Int16List asInt16() {
    if (format != WavFormat.pcmInt || bitsPerSample != 16) {
      throw StateError('WavAudio.asInt16: not 16-bit PCM (is $codecString)');
    }
    return Int16List.view(data.buffer, data.offsetInBytes, data.length ~/ 2);
  }
}

/// Parse a WAV file. Throws [FormatException] if it is not RIFF/WAVE.
WavAudio readWav(Uint8List bytes) {
  final r = ByteReader(bytes);
  if (r.readFourCC() != 'RIFF') {
    throw const FormatException('readWav: not a RIFF file');
  }
  r.readU32LE(); // RIFF chunk size (ignored)
  if (r.readFourCC() != 'WAVE') {
    throw const FormatException('readWav: not a WAVE file');
  }

  int? sampleRate, channels, bitsPerSample;
  var format = WavFormat.pcmInt;
  Uint8List? data;

  while (r.remaining >= 8) {
    final id = r.readFourCC();
    final size = r.readU32LE();
    final bodyStart = r.position;

    if (id == 'fmt ') {
      var tag = r.readU16LE();
      channels = r.readU16LE();
      sampleRate = r.readU32LE();
      r.readU32LE(); // byte rate
      r.readU16LE(); // block align
      bitsPerSample = r.readU16LE();
      if (tag == _fmtExtensible && size >= 40) {
        r.readU16LE(); // cbSize
        r.readU16LE(); // valid bits per sample
        r.readU32LE(); // channel mask
        tag = r.readU16LE(); // first 2 bytes of the format GUID = real tag
      }
      if (tag == _fmtFloat) {
        format = WavFormat.ieeeFloat;
      } else if (tag == _fmtPcm) {
        format = WavFormat.pcmInt;
      } else {
        throw FormatException('readWav: unsupported WAVE format tag 0x${tag.toRadixString(16)}');
      }
    } else if (id == 'data') {
      data = Uint8List.fromList(r.peekBytes(size.clamp(0, r.remaining)));
    }

    // Chunks are word-aligned: skip the body plus any pad byte.
    var next = bodyStart + size;
    if (size.isOdd) next++;
    r.seek(next.clamp(0, bytes.length));
  }

  if (sampleRate == null || channels == null || bitsPerSample == null) {
    throw const FormatException('readWav: missing fmt chunk');
  }
  if (data == null) {
    throw const FormatException('readWav: missing data chunk');
  }

  return WavAudio(
    sampleRate: sampleRate,
    channels: channels,
    bitsPerSample: bitsPerSample,
    format: format,
    data: data,
  );
}

/// Serialize a WAV file (canonical 44-byte header + data).
Uint8List writeWav({
  required int sampleRate,
  required int channels,
  required int bitsPerSample,
  required Uint8List data,
  WavFormat format = WavFormat.pcmInt,
}) {
  final blockAlign = channels * (bitsPerSample ~/ 8);
  final byteRate = sampleRate * blockAlign;
  final tag = format == WavFormat.ieeeFloat ? _fmtFloat : _fmtPcm;

  final w = ByteWriter(44 + data.length);
  w.writeFourCC('RIFF');
  w.writeU32LE(36 + data.length);
  w.writeFourCC('WAVE');

  w.writeFourCC('fmt ');
  w.writeU32LE(16);
  w.writeU16LE(tag);
  w.writeU16LE(channels);
  w.writeU32LE(sampleRate);
  w.writeU32LE(byteRate);
  w.writeU16LE(blockAlign);
  w.writeU16LE(bitsPerSample);

  w.writeFourCC('data');
  w.writeU32LE(data.length);
  w.writeBytes(data);
  if (data.length.isOdd) w.writeU8(0); // pad byte

  return w.toBytes();
}

/// Convenience: write 16-bit PCM from interleaved samples.
Uint8List writeWavPcm16({
  required int sampleRate,
  required int channels,
  required Int16List samples,
}) {
  final data = Uint8List.view(samples.buffer, samples.offsetInBytes, samples.length * 2);
  return writeWav(
    sampleRate: sampleRate,
    channels: channels,
    bitsPerSample: 16,
    data: data,
    format: WavFormat.pcmInt,
  );
}
