import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_utils.dart';

/// Ataque detectado: instante (s) y fuerza (subida en dB).
class Onset {
  final double time;
  final double strength;
  const Onset(this.time, this.strength);
}

/// Detector de ataques sobre la grabación ORIGINAL (sin comprimir, porque el
/// compresor aplana justamente los ataques).
///
/// Busca subidas bruscas de energía en dos bandas:
/// - agudos (> 1.8 kHz): el chasquido de consonantes como "t", "p", "d";
/// - banda completa: el golpe de volumen de una sílaba sin consonante.
List<Onset> detectOnsets(
  Float32List x,
  int sr, {
  double? notchFreq,
  List<double> excludeTimes = const [],
  double trimEndSec = 0.35,
}) {
  final base = <Biquad>[Biquad.highpass(60, sr)];
  if (notchFreq != null && notchFreq < sr / 2) {
    base
      ..add(Biquad.notch(notchFreq, sr, 2))
      ..add(Biquad.notch(notchFreq, sr, 2));
  }
  final bb = applyChain(x, base);
  final hf = applyChain(
      bb, [Biquad.highpass(1800, sr), Biquad.highpass(1800, sr)]);

  final hop = math.max(1, (sr * 0.005).round()); // 5 ms
  final win = hop * 2;
  if (x.length < win * 8) return const [];
  final n = (x.length - win) ~/ hop + 1;

  double db(Float32List s, int i) =>
      20 * math.log(rmsOf(s, i * hop, i * hop + win) + 1e-7) / math.ln10;
  final eHf = List<double>.generate(n, (i) => db(hf, i));
  final eBb = List<double>.generate(n, (i) => db(bb, i));
  final floorHf = percentile(eHf, 0.2);
  final floorBb = percentile(eBb, 0.2);

  // Subida respecto a lo que sonaba 15–30 ms antes.
  double rise(List<double> e, int i) {
    var past = 0.0;
    var c = 0;
    for (var k = i - 6; k <= i - 3; k++) {
      if (k >= 0) {
        past += e[k];
        c++;
      }
    }
    if (c == 0) return 0;
    return math.max(0, e[i] - past / c);
  }

  final odf = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final rh = eHf[i] > floorHf + 6 ? rise(eHf, i) : 0.0;
    final rb = eBb[i] > floorBb + 6 ? rise(eBb, i) : 0.0;
    odf[i] = math.max(rh, 0.8 * rb);
  }

  final endLimit = x.length / sr - trimEndSec;
  final picked = <Onset>[];
  for (var i = 1; i < n - 1; i++) {
    final v = odf[i];
    if (v < 4) continue;
    var isPeak = true;
    for (var k = math.max(0, i - 4); k <= math.min(n - 1, i + 4); k++) {
      if (odf[k] > v || (odf[k] == v && k < i)) {
        isPeak = false;
        break;
      }
    }
    if (!isPeak) continue;
    final t = (i * hop + win / 2) / sr;
    if (t > endLimit) continue;
    if (excludeTimes.any((c) => (t - c).abs() < 0.025)) continue;
    if (picked.isNotEmpty && t - picked.last.time < 0.06) {
      if (v > picked.last.strength) picked[picked.length - 1] = Onset(t, v);
      continue;
    }
    picked.add(Onset(t, v));
  }
  return picked;
}
