/// MDCT / IMDCT and the AAC analysis windows (sine, KBD).
///
/// The transform keystone for AAC-LC (and MP3) decoding. Direct O(N²) forms —
/// correct and clear; an FFT-based fast path can replace them later. The
/// sine/KBD windows satisfy the Princen–Bradley condition so windowed MDCT →
/// IMDCT → overlap-add reconstructs the input exactly (TDAC).
library;

import 'dart:math' as math;

/// Forward MDCT. [x] has length `2N`; returns `N` coefficients.
List<double> mdct(List<double> x) {
  final twoN = x.length;
  final n = twoN ~/ 2;
  final out = List<double>.filled(n, 0);
  final n0 = n / 2 + 0.5; // (N/2 + 1/2)
  final scale = math.pi / n;
  for (var k = 0; k < n; k++) {
    var sum = 0.0;
    for (var m = 0; m < twoN; m++) {
      sum += x[m] * math.cos(scale * (m + n0) * (k + 0.5));
    }
    out[k] = sum;
  }
  return out;
}

/// Inverse MDCT. [spec] has length `N`; returns `2N` time samples (pre-overlap).
List<double> imdct(List<double> spec) {
  final n = spec.length;
  final twoN = 2 * n;
  final out = List<double>.filled(twoN, 0);
  final n0 = n / 2 + 0.5;
  final scale = math.pi / n;
  for (var m = 0; m < twoN; m++) {
    var sum = 0.0;
    for (var k = 0; k < n; k++) {
      sum += spec[k] * math.cos(scale * (m + n0) * (k + 0.5));
    }
    out[m] = sum * 2.0 / n;
  }
  return out;
}

/// Sine analysis window of length [len] (= `2N`): `sin(π/len·(n+½))`.
List<double> sineWindow(int len) {
  final w = List<double>.filled(len, 0);
  for (var i = 0; i < len; i++) {
    w[i] = math.sin(math.pi / len * (i + 0.5));
  }
  return w;
}

double _besselI0(double x) {
  var sum = 1.0, term = 1.0;
  final half = x / 2;
  for (var k = 1; k < 64; k++) {
    term *= (half * half) / (k * k);
    sum += term;
    if (term < sum * 1e-16) break;
  }
  return sum;
}

/// Kaiser–Bessel-derived window of length `2·[halfN]` with parameter [alpha]
/// (AAC uses 4 for long, 6 for short windows).
List<double> kbdWindow(int halfN, double alpha) {
  final n = halfN;
  final kaiser = List<double>.filled(n + 1, 0);
  final piAlpha = math.pi * alpha;
  final denom = _besselI0(piAlpha);
  for (var i = 0; i <= n; i++) {
    final r = 2.0 * i / n - 1.0;
    kaiser[i] = _besselI0(piAlpha * math.sqrt(1 - r * r)) / denom;
  }
  final cum = List<double>.filled(n + 1, 0);
  var s = 0.0;
  for (var i = 0; i <= n; i++) {
    s += kaiser[i];
    cum[i] = s;
  }
  final total = cum[n];
  final w = List<double>.filled(2 * n, 0);
  for (var i = 0; i < n; i++) {
    w[i] = math.sqrt(cum[i] / total);
    w[2 * n - 1 - i] = w[i];
  }
  return w;
}

/// AAC inverse quantization: `sign(q)·|q|^(4/3)`.
double aacDequant(int q) {
  if (q == 0) return 0.0;
  final v = math.pow(q.abs(), 4.0 / 3.0).toDouble();
  return q < 0 ? -v : v;
}

/// AAC scalefactor gain: `2^(0.25·(sf − 100))`.
double aacScaleGain(int sf) => math.pow(2.0, 0.25 * (sf - 100)).toDouble();
