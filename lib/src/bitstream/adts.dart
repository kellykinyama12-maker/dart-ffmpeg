/// AAC ADTS ⇄ AudioSpecificConfig (ASC) helpers, for transmuxing AAC between
/// MPEG-TS (ADTS-framed) and MP4 (raw AAC + `esds`/ASC).
library;

import 'dart:typed_data';

/// ADTS/ASC sampling-frequency table (index → Hz).
const List<int> adtsSampleRates = [
  96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
  16000, 12000, 11025, 8000, 7350, 0, 0, 0,
];

int sampleRateToIndex(int rate) {
  final i = adtsSampleRates.indexOf(rate);
  return i < 0 ? 4 : i; // default 44100
}

class AscInfo {
  final int audioObjectType;
  final int samplingFrequencyIndex;
  final int channelConfig;
  const AscInfo(this.audioObjectType, this.samplingFrequencyIndex, this.channelConfig);

  int get sampleRate =>
      samplingFrequencyIndex < adtsSampleRates.length ? adtsSampleRates[samplingFrequencyIndex] : 0;
}

/// Parse a 2-byte (or longer) AudioSpecificConfig.
AscInfo parseAsc(Uint8List asc) {
  final aot = (asc[0] >> 3) & 0x1F;
  final freqIdx = ((asc[0] & 0x07) << 1) | (asc[1] >> 7);
  final chan = (asc[1] >> 3) & 0x0F;
  return AscInfo(aot, freqIdx, chan);
}

/// Build a minimal AAC-LC AudioSpecificConfig.
Uint8List buildAsc({int audioObjectType = 2, required int sampleRate, required int channels}) {
  final freqIdx = sampleRateToIndex(sampleRate);
  final b0 = (audioObjectType << 3) | ((freqIdx >> 1) & 0x07);
  final b1 = ((freqIdx & 0x01) << 7) | ((channels & 0x0F) << 3);
  return Uint8List.fromList([b0, b1]);
}

/// Wrap a raw AAC frame in a 7-byte ADTS header (no CRC) using [asc].
Uint8List wrapAdts(Uint8List rawAac, Uint8List asc) {
  final info = parseAsc(asc);
  final profile = (info.audioObjectType - 1) & 0x03; // ADTS profile = AOT-1
  final freqIdx = info.samplingFrequencyIndex & 0x0F;
  final chan = info.channelConfig & 0x07;
  final frameLen = 7 + rawAac.length;

  final out = Uint8List(frameLen);
  out[0] = 0xFF;
  out[1] = 0xF1; // MPEG-4, layer 0, no CRC
  out[2] = (profile << 6) | (freqIdx << 2) | ((chan >> 2) & 0x01);
  out[3] = ((chan & 0x03) << 6) | ((frameLen >> 11) & 0x03);
  out[4] = (frameLen >> 3) & 0xFF;
  out[5] = ((frameLen & 0x07) << 5) | 0x1F;
  out[6] = 0xFC; // buffer fullness tail + 0 raw blocks
  out.setRange(7, frameLen, rawAac);
  return out;
}

class AdtsFrame {
  final Uint8List asc;
  final Uint8List payload; // raw AAC
  final int frameLength; // total ADTS frame length including header
  const AdtsFrame(this.asc, this.payload, this.frameLength);
}

/// Parse one ADTS frame starting at [offset]; returns null if it doesn't begin
/// with a valid syncword or is truncated.
AdtsFrame? parseAdts(Uint8List data, [int offset = 0]) {
  if (offset + 7 > data.length) return null;
  if (data[offset] != 0xFF || (data[offset + 1] & 0xF6) != 0xF0) return null;

  final profile = (data[offset + 2] >> 6) & 0x03;
  final freqIdx = (data[offset + 2] >> 2) & 0x0F;
  final chan = ((data[offset + 2] & 0x01) << 2) | ((data[offset + 3] >> 6) & 0x03);
  final frameLen = ((data[offset + 3] & 0x03) << 11) |
      (data[offset + 4] << 3) |
      ((data[offset + 5] >> 5) & 0x07);
  final hasCrc = (data[offset + 1] & 0x01) == 0;
  final headerLen = hasCrc ? 9 : 7;
  if (offset + frameLen > data.length || frameLen < headerLen) return null;

  final aot = profile + 1;
  final b0 = (aot << 3) | ((freqIdx >> 1) & 0x07);
  final b1 = ((freqIdx & 0x01) << 7) | ((chan & 0x0F) << 3);
  final asc = Uint8List.fromList([b0, b1]);
  final payload = Uint8List.sublistView(data, offset + headerLen, offset + frameLen);
  return AdtsFrame(asc, payload, frameLen);
}

/// Split a buffer of concatenated ADTS frames into their raw AAC payloads.
List<Uint8List> splitAdtsFrames(Uint8List data) {
  final out = <Uint8List>[];
  var p = 0;
  while (p + 7 <= data.length) {
    final f = parseAdts(data, p);
    if (f == null) break;
    out.add(f.payload);
    p += f.frameLength;
  }
  return out;
}
