import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_utils.dart';

enum ClickChannel { izquierda, derecha, ambos }

const clickRate = 22050;

/// Frecuencia del clic: agudo (4 kHz) sin audífonos para poder filtrarlo;
/// más grave y cómodo con audífonos.
double clickFreqFor({required bool headphones}) => headphones ? 2000 : 4000;

/// Instantes (s) de cada tiempo, contados desde el inicio de la pista de clic.
List<double> beatTimes({
  required double bpm,
  required int beatsPerBar,
  required int countInBars,
  required double totalSec,
  double lead = 0.3,
}) {
  final beat = 60 / bpm;
  final out = <double>[];
  for (var t = lead; t < totalSec; t += beat) {
    out.add(t);
  }
  return out;
}

void _addTick(Float32List buf, int at, double freq, double amp) {
  final len = (0.008 * clickRate).round();
  for (var k = 0; k < len && at + k < buf.length; k++) {
    if (at + k < 0) continue;
    final t = k / clickRate;
    buf[at + k] += amp * math.sin(2 * math.pi * freq * t) * math.exp(-t / 0.0025);
  }
}

/// WAV estéreo con el clic en el canal elegido (el otro en silencio).
Uint8List buildClickTrack({
  required List<double> times,
  required int beatsPerBar,
  required double totalSec,
  required ClickChannel channel,
  required double freq,
  double volume = 0.5,
}) {
  final n = (totalSec * clickRate).ceil();
  final left = Float32List(n);
  final right = Float32List(n);
  for (var i = 0; i < times.length; i++) {
    final accent = i % beatsPerBar == 0;
    final amp = volume * (accent ? 1.0 : 0.6);
    final at = (times[i] * clickRate).round();
    if (channel != ClickChannel.derecha) _addTick(left, at, freq, amp);
    if (channel != ClickChannel.izquierda) _addTick(right, at, freq, amp);
  }
  return encodeWav16(left, clickRate, right: right);
}

/// Pista de prueba para calibrar: 3 clics a la izquierda y luego 3 a la derecha.
const calibLeft = [0.4, 0.6, 0.8];
const calibRight = [1.4, 1.6, 1.8];

Uint8List buildCalibrationTrack(double freq) {
  final n = (2.4 * clickRate).ceil();
  final left = Float32List(n);
  final right = Float32List(n);
  for (final t in calibLeft) {
    _addTick(left, (t * clickRate).round(), freq, 0.6);
  }
  for (final t in calibRight) {
    _addTick(right, (t * clickRate).round(), freq, 0.6);
  }
  return encodeWav16(left, clickRate, right: right);
}

/// Envolvente del audio filtrado alrededor de [freq], suavizada ~1 ms.
Float32List clickEnvelope(Float32List x, int sr, double freq) {
  final bp1 = Biquad.bandpass(freq, sr, 5);
  final bp2 = Biquad.bandpass(freq, sr, 5);
  final env = Float32List(x.length);
  for (var i = 0; i < x.length; i++) {
    env[i] = bp2.process(bp1.process(x[i])).abs();
  }
  final w = math.max(1, (sr * 0.001).round());
  final out = Float32List(x.length);
  var acc = 0.0;
  for (var i = 0; i < x.length; i++) {
    acc += env[i];
    if (i >= w) acc -= env[i - w];
    out[i] = acc / w;
  }
  return out;
}

double _maxAround(Float32List env, int sr, double t, double radius) {
  final a = ((t - radius) * sr).round().clamp(0, env.length);
  final b = ((t + radius) * sr).round().clamp(0, env.length);
  var m = 0.0;
  for (var i = a; i < b; i++) {
    if (env[i] > m) m = env[i];
  }
  return m;
}

/// Busca cuánto tarda el clic en aparecer en la grabación, usando los clics
/// de la cuenta previa (cuando el usuario aún no canta).
///
/// Devuelve el desfase (s) entre la pista de clic y la grabación, o null si
/// los clics no se oyen (por ejemplo, con audífonos).
double? alignClicks(
  Float32List rec,
  int sr,
  List<double> countInTimes,
  double freq, {
  double searchMin = -0.1,
  double searchMax = 0.9,
}) {
  if (countInTimes.isEmpty) return null;
  final env = clickEnvelope(rec, sr, freq);
  final baseline = percentile(
      [for (var i = 0; i < env.length; i += 64) env[i].toDouble()], 0.5);
  var bestLag = 0.0, bestScore = -1.0;
  for (var lag = searchMin; lag <= searchMax; lag += 0.00025) {
    var s = 0.0;
    for (final t in countInTimes) {
      final i = ((t + lag) * sr).round();
      if (i >= 0 && i < env.length) s += env[i];
    }
    if (s > bestScore) {
      bestScore = s;
      bestLag = lag;
    }
  }
  final avg = bestScore / countInTimes.length;
  if (avg < math.max(baseline * 6, 0.002)) return null;
  // Refina con el máximo local alrededor del primer clic.
  return bestLag;
}

/// Energía del clic en los instantes dados (para la calibración de bocina).
double clickEnergyAt(Float32List rec, int sr, List<double> times, double freq) {
  final env = clickEnvelope(rec, sr, freq);
  var s = 0.0;
  for (final t in times) {
    s += _maxAround(env, sr, t, 0.25);
  }
  return s / times.length;
}
