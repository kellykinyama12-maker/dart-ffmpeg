/// Transmux (`ffmpeg -c copy`): demux one container and re-mux to another with
/// no re-encode, via the neutral [MediaFile] model.
library;

import 'dart:io';
import 'dart:typed_data';

import '../format/elementary.dart';
import '../format/media.dart';
import '../format/matroska.dart';
import '../format/mp3.dart';
import '../format/mp4.dart';
import '../format/mpegts.dart';
import '../format/ogg.dart';

/// Demux [input] (auto-detected MP4, MPEG-TS, Matroska/WebM, raw ADTS or raw
/// Annex-B) into the neutral model.
MediaFile demux(Uint8List input) {
  if (input.length >= 8 &&
      input[4] == 0x66 && input[5] == 0x74 && input[6] == 0x79 && input[7] == 0x70) {
    return mp4ToMedia(readMp4(input));
  }
  if (input.length >= 4 &&
      input[0] == 0x1A && input[1] == 0x45 && input[2] == 0xDF && input[3] == 0xA3) {
    return readMatroska(input);
  }
  if (input.length >= 4 &&
      input[0] == 0x4F && input[1] == 0x67 && input[2] == 0x67 && input[3] == 0x53) {
    return readOgg(input);
  }
  if (input.isNotEmpty && input[0] == 0x47) {
    return readTs(input);
  }
  if (input.length >= 2 && input[0] == 0xFF && (input[1] & 0xF6) == 0xF0) {
    return readAdtsStream(input);
  }
  if (input.length >= 2 &&
      input[0] == 0xFF && (input[1] & 0xE0) == 0xE0 && (input[1] & 0x06) != 0x00) {
    return readMp3Stream(input);
  }
  if (input.length >= 4 &&
      input[0] == 0 && input[1] == 0 && (input[2] == 1 || (input[2] == 0 && input[3] == 1))) {
    return readAnnexbStream(input);
  }
  throw const FormatException(
      'transmux: unrecognized input container (want MP4, TS, Matroska/WebM, ADTS or Annex-B)');
}

/// Mux the neutral model to [format] (`mp4`, `ts`, `webm`, `aac` or `h264`).
Uint8List mux(MediaFile media, String format) {
  switch (format) {
    case 'mp4':
      return mediaToMp4(media);
    case 'ts':
      return writeTs(media);
    case 'webm':
      return writeMatroska(media);
    case 'ogg':
      return writeOgg(media);
    case 'aac':
      return writeAdtsStream(media);
    case 'mp3':
      return writeMp3Stream(media);
    case 'h264':
      return writeAnnexbStream(media);
    default:
      throw ArgumentError(
          "mux: format must be mp4/ts/webm/aac/h264 (got '$format')");
  }
}

/// Transmux [input] to [to] (`mp4`, `ts`, `webm`, `aac` or `h264`).
Uint8List transmux(Uint8List input, {required String to}) => mux(demux(input), to);

/// Transmux a file on disk to [outputPath], inferring the target format from
/// its extension.
void transmuxFile(String inputPath, String outputPath) {
  final ext = outputPath.toLowerCase();
  final to = ext.endsWith('.ts')
      ? 'ts'
      : (ext.endsWith('.webm') || ext.endsWith('.mkv'))
          ? 'webm'
          : (ext.endsWith('.ogg') || ext.endsWith('.opus'))
              ? 'ogg'
              : (ext.endsWith('.mp4') || ext.endsWith('.m4v'))
                  ? 'mp4'
                  : ext.endsWith('.aac')
                      ? 'aac'
                      : (ext.endsWith('.h264') || ext.endsWith('.264'))
                          ? 'h264'
                          : throw ArgumentError(
                              'transmuxFile: cannot infer format from "$outputPath"');
  final input = File(inputPath).readAsBytesSync();
  File(outputPath).writeAsBytesSync(transmux(input, to: to));
}
