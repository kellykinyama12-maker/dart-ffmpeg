/// Pixel-format conversion (a focused `swscale` subset): I420 ⇄ RGBA and
/// I420 ⇄ NV12, using the BT.601 matrix. All buffers are tightly packed.
library;

import 'dart:typed_data';

int _clip(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

int _chromaW(int w) => (w + 1) >> 1;
int _chromaH(int h) => (h + 1) >> 1;

/// Byte length of a tightly-packed I420 (and NV12) frame.
int i420Size(int w, int h) => w * h + 2 * _chromaW(w) * _chromaH(h);

/// Convert tightly packed RGBA to I420 (BT.601, 2×2-box-averaged chroma).
Uint8List rgbaToI420(Uint8List rgba, int width, int height) {
  final cw = _chromaW(width), ch = _chromaH(height);
  final ySize = width * height, cSize = cw * ch;
  final out = Uint8List(ySize + 2 * cSize);
  final uOff = ySize, vOff = ySize + cSize;

  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
      out[y * width + x] = _clip((299 * r + 587 * g + 114 * b) ~/ 1000);
    }
  }
  for (var cy = 0; cy < ch; cy++) {
    for (var cx = 0; cx < cw; cx++) {
      var sr = 0, sg = 0, sb = 0, n = 0;
      for (var dy = 0; dy < 2; dy++) {
        final yy = cy * 2 + dy;
        if (yy >= height) continue;
        for (var dx = 0; dx < 2; dx++) {
          final xx = cx * 2 + dx;
          if (xx >= width) continue;
          final i = (yy * width + xx) * 4;
          sr += rgba[i];
          sg += rgba[i + 1];
          sb += rgba[i + 2];
          n++;
        }
      }
      final r = sr ~/ n, g = sg ~/ n, b = sb ~/ n;
      out[uOff + cy * cw + cx] = _clip((-169 * r - 331 * g + 500 * b) ~/ 1000 + 128);
      out[vOff + cy * cw + cx] = _clip((500 * r - 419 * g - 81 * b) ~/ 1000 + 128);
    }
  }
  return out;
}

/// Convert tightly packed I420 to RGBA (BT.601, alpha = 255).
Uint8List i420ToRgba(Uint8List i420, int width, int height) {
  final cw = _chromaW(width), ch = _chromaH(height);
  final ySize = width * height, cSize = cw * ch;
  final uOff = ySize, vOff = ySize + cSize;
  final out = Uint8List(width * height * 4);

  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final yv = i420[y * width + x];
      final u = i420[uOff + (y >> 1) * cw + (x >> 1)] - 128;
      final v = i420[vOff + (y >> 1) * cw + (x >> 1)] - 128;
      final o = (y * width + x) * 4;
      out[o] = _clip(yv + (1402 * v) ~/ 1000);
      out[o + 1] = _clip(yv - (344 * u) ~/ 1000 - (714 * v) ~/ 1000);
      out[o + 2] = _clip(yv + (1772 * u) ~/ 1000);
      out[o + 3] = 255;
    }
  }
  return out;
}

/// Convert NV12 (Y plane + interleaved UV) to I420 (planar U then V).
Uint8List nv12ToI420(Uint8List nv12, int width, int height) {
  final cw = _chromaW(width), ch = _chromaH(height);
  final ySize = width * height, cSize = cw * ch;
  final out = Uint8List(ySize + 2 * cSize);
  out.setRange(0, ySize, nv12);
  final uvOff = ySize;
  for (var i = 0; i < cSize; i++) {
    out[ySize + i] = nv12[uvOff + i * 2]; // U
    out[ySize + cSize + i] = nv12[uvOff + i * 2 + 1]; // V
  }
  return out;
}

/// Convert I420 (planar) to NV12 (interleaved UV).
Uint8List i420ToNv12(Uint8List i420, int width, int height) {
  final cw = _chromaW(width), ch = _chromaH(height);
  final ySize = width * height, cSize = cw * ch;
  final out = Uint8List(ySize + 2 * cSize);
  out.setRange(0, ySize, i420);
  final uOff = ySize, vOff = ySize + cSize;
  for (var i = 0; i < cSize; i++) {
    out[ySize + i * 2] = i420[uOff + i];
    out[ySize + i * 2 + 1] = i420[vOff + i];
  }
  return out;
}
