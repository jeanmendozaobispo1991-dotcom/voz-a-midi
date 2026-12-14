import 'dart:math' as math;

import 'models.dart';

/// Perfiles de tonalidad. Índice 0 = tónica.
/// Temperley (Kostka-Payne, 2007): funciona bien con melodías.
const temperleyMajor = [
  0.748, 0.060, 0.488, 0.082, 0.670, 0.460, 0.096, 0.715, 0.104, 0.366, 0.057, 0.400
];
const temperleyMinor = [
  0.712, 0.084, 0.474, 0.618, 0.049, 0.460, 0.105, 0.747, 0.404, 0.067, 0.133, 0.330
];

/// Krumhansl-Kessler (1982).
const krumhanslMajor = [
  6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88
];
const krumhanslMinor = [
  6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17
];

enum KeyProfile { temperley, krumhansl }

/// Histograma de las 12 notas (sin octava), ponderado por duración y volumen.
List<double> pitchClassHistogram(Iterable<Note> notes) {
  final h = List<double>.filled(12, 0);
  for (final n in notes) {
    if (n.ghost || n.pitch.isNaN) continue;
    final pc = ((n.pitch.round() % 12) + 12) % 12;
    h[pc] += n.duration * math.sqrt(n.velocity / 127);
  }
  return h;
}

double _pearson(List<double> a, List<double> b) {
  final n = a.length;
  final ma = a.reduce((x, y) => x + y) / n;
  final mb = b.reduce((x, y) => x + y) / n;
  var num = 0.0, da = 0.0, db = 0.0;
  for (var i = 0; i < n; i++) {
    final x = a[i] - ma, y = b[i] - mb;
    num += x * y;
    da += x * x;
    db += y * y;
  }
  if (da == 0 || db == 0) return 0;
  return num / math.sqrt(da * db);
}

/// Devuelve las 24 tonalidades ordenadas de más a menos probable.
List<KeyCandidate> detectKey(
  Iterable<Note> notes, {
  KeyProfile profile = KeyProfile.temperley,
  double temperature = 0.08,
}) {
  final h = pitchClassHistogram(notes);
  final total = h.fold<double>(0, (a, b) => a + b);
  final major =
      profile == KeyProfile.temperley ? temperleyMajor : krumhanslMajor;
  final minor =
      profile == KeyProfile.temperley ? temperleyMinor : krumhanslMinor;

  final scored = <(KeyChoice, double)>[];
  for (var tonic = 0; tonic < 12; tonic++) {
    for (final isMinor in [false, true]) {
      final prof = isMinor ? minor : major;
      final rotated = List<double>.generate(12, (i) => prof[(i - tonic + 12) % 12]);
      final r = total > 0 ? _pearson(h, rotated) : 0.0;
      scored.add((KeyChoice(tonic, isMinor), r));
    }
  }
  scored.sort((a, b) => b.$2.compareTo(a.$2));
  final best = scored.first.$2;
  final exps = scored.map((s) => math.exp((s.$2 - best) / temperature)).toList();
  final sum = exps.fold<double>(0, (a, b) => a + b);
  return [
    for (var i = 0; i < scored.length; i++)
      KeyCandidate(scored[i].$1, total > 0 ? exps[i] / sum : 0, scored[i].$2)
  ];
}

/// Cuántas notas reales hay (para avisar si la detección es poco fiable).
int countRealNotes(Iterable<Note> notes) => notes.where((n) => !n.ghost).length;
