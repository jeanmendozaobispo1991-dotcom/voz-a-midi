import 'models.dart';

const majorSteps = [0, 2, 4, 5, 7, 9, 11];
const minorSteps = [0, 2, 3, 5, 7, 8, 10];

bool inScale(int midi, KeyChoice key) {
  final pc = ((midi - key.tonic) % 12 + 12) % 12;
  return (key.minor ? minorSteps : majorSteps).contains(pc);
}

/// Nota de la escala más cercana a [pitch].
int nearestInScale(double pitch, KeyChoice key) {
  final r = pitch.round();
  var best = r;
  var bestDist = double.infinity;
  for (var k = r - 2; k <= r + 2; k++) {
    if (!inScale(k, key)) continue;
    final d = (k - pitch).abs();
    if (d < bestDist) {
      bestDist = d;
      best = k;
    }
  }
  return best;
}

/// Ajustes de corrección (autotune + cuantización).
class Correction {
  final KeyChoice? key;

  /// 0..1: cuánto se acerca cada nota a la escala.
  final double strength;

  /// 0..1: cuánta expresión (deslizamientos, vibrato) se conserva en la curva.
  final double naturalness;

  /// Semitonos de transposición.
  final int transpose;

  final double bpm;
  final int beatsPerBar;

  /// Instante (s) del primer tiempo del primer compás.
  final double t0;

  /// Figura de la cuadrícula en negras (1 = negra, 0.5 = corchea...).
  final double gridBeats;

  /// 0..1: cuánto se acercan los inicios y finales a la cuadrícula.
  final double quantize;

  const Correction({
    required this.key,
    required this.strength,
    required this.naturalness,
    required this.transpose,
    required this.bpm,
    required this.beatsPerBar,
    required this.t0,
    required this.gridBeats,
    required this.quantize,
  });

  double get beatSec => 60 / bpm;
  double get gridSec => gridBeats * beatSec;

  /// Altura mostrada (decimales) tras autotune y transposición.
  double pitchOf(Note n) {
    var p = n.pitch;
    if (!n.manual && key != null && strength > 0) {
      p += (nearestInScale(p, key!) - p) * strength;
    }
    return p + transpose;
  }

  /// Nota MIDI entera que se exporta.
  int midiOf(Note n) => pitchOf(n).round().clamp(0, 127);

  bool wasCorrected(Note n) =>
      !n.manual && key != null && strength > 0 && (pitchOf(n) - transpose - n.pitch).abs() > 0.05;

  double _snap(double t) {
    final g = gridSec;
    final q = t0 + ((t - t0) / g).round() * g;
    return t + (q - t) * quantize;
  }

  double startOf(Note n) => quantize > 0 ? _snap(n.start) : n.start;

  double endOf(Note n) {
    if (quantize <= 0) return n.end;
    final s = startOf(n);
    var e = _snap(n.end);
    final minLen = gridSec * 0.5 * quantize + n.duration * (1 - quantize) * 0.5;
    if (e < s + minLen) e = s + minLen;
    return e;
  }

  /// Curva mostrada/exportada en el instante [t] (MIDI con decimales).
  double curveAt(Note n, double t) {
    final c = n.curveAt(t);
    if (c.isNaN) return double.nan;
    final dev = c - n.detectedPitch;
    return pitchOf(n) + dev * naturalness;
  }
}
