import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_utils.dart';

/// Compresor con ganancia automática: deja el tarareo parejo antes de
/// detectar notas. Sube las partes bajitas hasta [target] (RMS), como mucho
/// [maxGainDb], y NO sube el silencio ni el ruido de fondo (puerta suave).
Float32List levelVoice(
  Float32List x,
  int sr, {
  double target = 0.2,
  double maxGainDb = 36,
  double gateRatio = 2.5,
  double blockSec = 0.02,
}) {
  if (x.isEmpty) return x;
  final block = math.max(1, (sr * blockSec).round());
  final nb = (x.length / block).ceil();

  // 1. Volumen (RMS) de cada bloque de 20 ms.
  final env = List<double>.generate(
      nb, (b) => rmsOf(x, b * block, math.min(x.length, (b + 1) * block)));

  // 2. Ruido de fondo = los bloques más silenciosos.
  final noise = math.max(percentile(env, 0.1), 1e-5);
  // Si casi toda la toma es voz, el percentil bajo también es voz: la puerta
  // nunca pasa de 20 dB bajo la voz fuerte, para no callar el tarareo suave.
  final loud = percentile(env, 0.97);
  final gate = math.max(noise * 1.2, math.min(noise * gateRatio, loud * 0.1));
  final maxGain = math.pow(10, maxGainDb / 20).toDouble();

  // 3. Ganancia por bloque: la voz llega a [target]; bajo la puerta, el
  //    ruido se atenúa en vez de subir.
  final g = List<double>.filled(nb, 1);
  for (var b = 0; b < nb; b++) {
    final e = env[b];
    if (e >= gate) {
      g[b] = math.min(target / e, maxGain);
    } else {
      final r = e / gate;
      g[b] = math.min(target / gate, maxGain) * r * r;
    }
  }

  // 4. Suavizado: ataque rápido (baja enseguida), relajación lenta.
  final gs = List<double>.filled(nb, 0);
  gs[0] = g[0];
  for (var b = 1; b < nb; b++) {
    gs[b] = g[b] < gs[b - 1] ? g[b] : gs[b - 1] + (g[b] - gs[b - 1]) * 0.35;
  }
  // Pasada hacia atrás para que el ataque de una nota no se coma su inicio.
  for (var b = nb - 2; b >= 0; b--) {
    if (gs[b] > gs[b + 1]) gs[b] = gs[b + 1] + (gs[b] - gs[b + 1]) * 0.5;
  }

  // 5. Aplicar interpolando entre bloques y limitar picos.
  final out = Float32List(x.length);
  for (var i = 0; i < x.length; i++) {
    final pos = i / block - 0.5;
    final b0 = pos.floor().clamp(0, nb - 1);
    final b1 = (b0 + 1).clamp(0, nb - 1);
    final f = (pos - b0).clamp(0.0, 1.0);
    final gain = gs[b0] + (gs[b1] - gs[b0]) * f;
    var v = x[i] * gain;
    // Limitador suave.
    if (v.abs() > 0.8) v = v.sign * (0.8 + 0.2 * _tanh((v.abs() - 0.8) / 0.2));
    out[i] = v;
  }
  return out;
}

double _tanh(double v) {
  final e = math.exp(2 * v);
  return (e - 1) / (e + 1);
}
