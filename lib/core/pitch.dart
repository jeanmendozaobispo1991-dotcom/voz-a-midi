import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_utils.dart';
import 'models.dart';

/// Detector de altura YIN (de Cheveigné y Kawahara, 2002).
///
/// [x] debe estar a ~16 kHz y normalizado. Devuelve ~100 cuadros por segundo.
PitchTrack computePitchTrack(
  Float32List x,
  int sr, {
  double fmin = 65,
  double fmax = 2500,
  double hopSec = 0.01,
  int win = 1024,
  double threshold = 0.15,
}) {
  final hop = (sr * hopSec).round();
  final maxTau = math.min((sr / fmin).floor(), win ~/ 2);
  final minTau = math.max(2, (sr / fmax).floor());
  final n = win - maxTau;
  final frames = x.length < win ? 0 : 1 + (x.length - win) ~/ hop;

  final midi = Float32List(frames);
  final conf = Float32List(frames);
  final rms = Float32List(frames);
  final d = Float64List(maxTau + 2);

  for (var f = 0; f < frames; f++) {
    final off = f * hop;
    rms[f] = rmsOf(x, off, off + win);
    if (rms[f] < 1e-5) {
      midi[f] = double.nan;
      conf[f] = 0;
      continue;
    }

    // Función de diferencia.
    for (var tau = 1; tau <= maxTau; tau++) {
      var s = 0.0;
      for (var j = 0; j < n; j++) {
        final diff = x[off + j] - x[off + j + tau];
        s += diff * diff;
      }
      d[tau] = s;
    }

    // Diferencia normalizada acumulada (CMND).
    d[0] = 1;
    var running = 0.0;
    for (var tau = 1; tau <= maxTau; tau++) {
      running += d[tau];
      d[tau] = running > 0 ? d[tau] * tau / running : 1;
    }

    // Primer mínimo bajo el umbral.
    var tauEst = -1;
    for (var tau = minTau; tau < maxTau; tau++) {
      if (d[tau] < threshold) {
        while (tau + 1 < maxTau && d[tau + 1] < d[tau]) {
          tau++;
        }
        tauEst = tau;
        break;
      }
    }
    if (tauEst < 0) {
      var best = double.infinity;
      for (var tau = minTau; tau < maxTau; tau++) {
        if (d[tau] < best) {
          best = d[tau];
          tauEst = tau;
        }
      }
    }

    // Interpolación parabólica.
    var betterTau = tauEst.toDouble();
    if (tauEst > minTau && tauEst < maxTau - 1) {
      final s0 = d[tauEst - 1], s1 = d[tauEst], s2 = d[tauEst + 1];
      final denom = 2 * (2 * s1 - s2 - s0);
      if (denom.abs() > 1e-12) betterTau += (s2 - s0) / denom;
    }

    conf[f] = (1 - d[tauEst]).clamp(0.0, 1.0);
    midi[f] = betterTau > 0 ? hzToMidi(sr / betterTau) : double.nan;
  }

  return PitchTrack(
    frameRate: sr / hop,
    timeOffset: win / 2 / sr,
    midi: midi,
    conf: conf,
    rms: rms,
  );
}

/// Desvío global de afinación en semitonos (-0.5..0.5): media circular de
/// cuánto se aleja cada cuadro de la nota temperada más cercana.
double estimateTuningOffset(PitchTrack t, {double minConf = 0.7}) {
  var c = 0.0, s = 0.0;
  for (var i = 0; i < t.length; i++) {
    final m = t.midi[i];
    if (m.isNaN || t.conf[i] < minConf) continue;
    final dev = m - m.roundToDouble();
    final w = t.rms[i];
    c += w * math.cos(2 * math.pi * dev);
    s += w * math.sin(2 * math.pi * dev);
  }
  if (c == 0 && s == 0) return 0;
  return math.atan2(s, c) / (2 * math.pi);
}

/// Devuelve una copia del track con la afinación global corregida.
PitchTrack applyTuning(PitchTrack t, double offset) {
  final m = Float32List(t.length);
  for (var i = 0; i < t.length; i++) {
    m[i] = t.midi[i] - offset;
  }
  return PitchTrack(
    frameRate: t.frameRate,
    timeOffset: t.timeOffset,
    midi: m,
    conf: t.conf,
    rms: t.rms,
  );
}
