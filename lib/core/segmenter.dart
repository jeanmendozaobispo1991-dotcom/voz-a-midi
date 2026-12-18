import 'dart:math' as math;

import 'audio_utils.dart';
import 'models.dart';

/// Parámetros de detección. El control "Detalle" (0..1) los mueve todos.
class DetectParams {
  final double minRms;
  final double minConf;
  final double minNoteSec;
  final double holdCents;
  final double holdSec;
  final double repeatDip;
  final double gapSec;

  const DetectParams({
    required this.minRms,
    required this.minConf,
    required this.minNoteSec,
    required this.holdCents,
    required this.holdSec,
    required this.repeatDip,
    this.gapSec = 0.04,
  });

  factory DetectParams.fromDetail(
      double detail, VoiceMode mode, double noiseFloor) {
    final d = detail.clamp(0.0, 1.0);
    final baseConf = switch (mode) {
      // Con voz real y micrófono de celular la confianza de YIN suele quedar
      // entre 0.5 y 0.8; el ruido queda por debajo de 0.3.
      VoiceMode.silbido => 0.75,
      VoiceMode.tarareo => 0.55,
      VoiceMode.canto => 0.6,
    };
    final rmsFactor = mode == VoiceMode.tarareo ? 0.8 : 1.0;
    return DetectParams(
      minRms: math.max(noiseFloor * lerp(4.0, 1.8, d) * rmsFactor, 0.002),
      minConf: baseConf - 0.25 * d,
      minNoteSec: lerp(0.16, 0.05, d),
      holdCents: lerp(95, 45, d) + (mode == VoiceMode.canto ? 15 : 0),
      holdSec: lerp(0.10, 0.035, d),
      repeatDip: lerp(0.35, 0.7, d),
    );
  }

  /// Versión más permisiva para encontrar notas fantasma.
  DetectParams relaxed() => DetectParams(
        minRms: minRms * 0.5,
        minConf: math.max(0.25, minConf - 0.15),
        minNoteSec: 0.04,
        holdCents: holdCents,
        holdSec: holdSec,
        repeatDip: repeatDip,
        gapSec: gapSec,
      );
}

class _Draft {
  final int a, b; // cuadros [a, b)
  _Draft(this.a, this.b);
}

/// Mediana móvil de 5 cuadros sobre los cuadros con altura.
List<double> _smooth(PitchTrack t, List<bool> voiced) {
  final out = List<double>.filled(t.length, double.nan);
  for (var i = 0; i < t.length; i++) {
    if (!voiced[i]) continue;
    final w = <double>[];
    for (var j = i - 2; j <= i + 2; j++) {
      if (j >= 0 && j < t.length && voiced[j]) w.add(t.midi[j]);
    }
    out[i] = median(w);
  }
  return out;
}

List<_Draft> _segment(PitchTrack t, DetectParams p) {
  final fr = t.frameRate;
  final voiced = List<bool>.generate(
      t.length,
      (i) =>
          !t.midi[i].isNaN && t.rms[i] >= p.minRms && t.conf[i] >= p.minConf);
  final sm = _smooth(t, voiced);
  final drafts = <_Draft>[];

  var inNote = false;
  var noteStart = 0, lastVoiced = 0;
  var anchor = 0.0;
  var anchorCount = 0;
  var devStart = -1;
  var devSum = 0.0;
  var devCount = 0;
  var peak = 0.0;

  void close(int a, int b) {
    if (b > a) drafts.add(_Draft(a, b));
  }

  void start(int i, double m) {
    inNote = true;
    noteStart = i;
    lastVoiced = i;
    anchor = m;
    anchorCount = 1;
    devStart = -1;
    peak = t.rms[i];
  }

  for (var i = 0; i < t.length; i++) {
    if (!voiced[i]) {
      if (inNote && (i - lastVoiced) / fr > p.gapSec) {
        close(noteStart, lastVoiced + 1);
        inNote = false;
      }
      continue;
    }
    final m = sm[i];
    if (!inNote) {
      start(i, m);
      continue;
    }
    lastVoiced = i;
    peak = math.max(peak, t.rms[i]);

    // Notas repetidas: caída de volumen y nuevo ataque.
    if (i >= 3 &&
        t.rms[i - 3] < p.repeatDip * peak &&
        t.rms[i] > t.rms[i - 3] * 1.8 &&
        (i - 3 - noteStart) / fr >= p.minNoteSec) {
      close(noteStart, i - 2);
      start(i - 2, m);
      continue;
    }

    // Cambio de nota con memoria (histéresis).
    final dev = (m - anchor) * 100;
    if (dev.abs() > p.holdCents) {
      final devMean = devCount > 0 ? devSum / devCount : m;
      if (devStart < 0 || (m - devMean).abs() > 0.5) {
        devStart = i;
        devSum = m;
        devCount = 1;
      } else {
        devSum += m;
        devCount++;
      }
      if ((i - devStart + 1) / fr >= p.holdSec) {
        final newAnchor = devSum / devCount;
        final ds = devStart;
        close(noteStart, ds);
        start(ds, newAnchor);
        lastVoiced = i;
      }
    } else {
      devStart = -1;
      devCount = 0;
      final alpha = math.max(1 / (anchorCount + 1), 0.05);
      anchor += (m - anchor) * alpha;
      anchorCount++;
    }
  }
  if (inNote) close(noteStart, lastVoiced + 1);
  return drafts;
}

Note _toNote(PitchTrack t, _Draft d, int id, {bool ghost = false}) {
  final ms = <double>[];
  final curve = <double>[];
  var maxRms = 0.0;
  for (var i = d.a; i < d.b; i++) {
    final m = t.midi[i];
    curve.add(m);
    if (!m.isNaN) ms.add(m);
    maxRms = math.max(maxRms, t.rms[i]);
  }
  final c = median(ms);
  // Corrige saltos de octava aislados dentro de la curva.
  for (var k = 0; k < curve.length; k++) {
    var v = curve[k];
    if (v.isNaN) continue;
    while (v - c > 7) {
      v -= 12;
    }
    while (c - v > 7) {
      v += 12;
    }
    curve[k] = v;
  }
  final db = maxRms > 0 ? 20 * math.log(maxRms) / math.ln10 : -90.0;
  final vel = (40 + (db + 40) / 37 * 80).round().clamp(20, 127);
  final halfFrame = 0.5 / t.frameRate;
  return Note(
    id: id,
    start: t.timeOf(d.a) - halfFrame,
    end: t.timeOf(d.b - 1) + halfFrame,
    pitch: c,
    detectedPitch: c,
    curve: curve,
    curveStart: t.timeOf(d.a),
    frameRate: t.frameRate,
    velocity: vel,
    ghost: ghost,
  );
}

/// Detecta notas y notas fantasma.
///
/// [clickTimes]: instantes (s) donde sonó el clic; se descartan eventos muy
/// cortos que empiezan justo ahí. [firstId]: primer id a asignar.
List<Note> detectNotes(
  PitchTrack t,
  DetectParams p, {
  List<double> clickTimes = const [],
  int firstId = 1,
}) {
  var id = firstId;
  bool clickArtifact(Note n) =>
      n.duration < 0.08 &&
      clickTimes.any((c) => (n.start - c).abs() < 0.02);

  final notes = <Note>[];
  for (final d in _segment(t, p)) {
    final n = _toNote(t, d, id);
    if (n.duration < p.minNoteSec || clickArtifact(n) || n.pitch.isNaN) {
      continue;
    }
    notes.add(n);
    id++;
  }

  final ghosts = <Note>[];
  for (final d in _segment(t, p.relaxed())) {
    final g = _toNote(t, d, id, ghost: true);
    if (g.duration < 0.04 || clickArtifact(g) || g.pitch.isNaN) continue;
    final overlaps = notes.any((n) {
      final ov = math.min(n.end, g.end) - math.max(n.start, g.start);
      return ov > 0.5 * g.duration && (n.pitch - g.pitch).abs() < 1.5;
    });
    if (!overlaps) {
      ghosts.add(g);
      id++;
    }
  }
  return [...notes, ...ghosts];
}
