import 'dart:typed_data';

import 'autotune.dart';
import 'models.dart';

const ticksPerQuarter = 480;

/// Instrumentos para escuchar y exportar (programa General MIDI).
enum Instrument {
  piano('Piano', 0),
  sinte('Sintetizador', 80),
  bajo('Bajo', 33),
  flauta('Flauta', 73),
  cuerdas('Cuerdas', 48);

  final String label;
  final int program;
  const Instrument(this.label, this.program);
}

class _Ev {
  final int tick;
  final int order; // 0 = note off, 1 = control/bend, 2 = note on
  final List<int> data;
  _Ev(this.tick, this.order, this.data);
}

List<int> _vlq(int v) {
  final bytes = <int>[v & 0x7F];
  v >>= 7;
  while (v > 0) {
    bytes.insert(0, (v & 0x7F) | 0x80);
    v >>= 7;
  }
  return bytes;
}

List<int> _chunk(String id, List<int> body) {
  final len = body.length;
  return [
    ...id.codeUnits,
    (len >> 24) & 0xFF,
    (len >> 16) & 0xFF,
    (len >> 8) & 0xFF,
    len & 0xFF,
    ...body,
  ];
}

List<int> _track(List<_Ev> events) {
  events.sort((a, b) =>
      a.tick != b.tick ? a.tick.compareTo(b.tick) : a.order.compareTo(b.order));
  final out = <int>[];
  var last = 0;
  for (final e in events) {
    out.addAll(_vlq(e.tick - last));
    out.addAll(e.data);
    last = e.tick;
  }
  out.addAll([0x00, 0xFF, 0x2F, 0x00]);
  return out;
}

List<int> _text(int type, String s) {
  final b = s.codeUnits.where((c) => c < 128).toList();
  return [0xFF, type, ..._vlq(b.length), ...b];
}

/// Genera un archivo MIDI estándar (tipo 1) a partir de las notas.
///
/// Los tiempos se cuentan desde [Correction.t0] (inicio del compás 1).
/// Con [expressive], la curva de afinación se guarda como pitch bend
/// (rango ±2 semitonos).
Uint8List buildMidi(
  List<Note> notes,
  Correction corr, {
  Instrument instrument = Instrument.piano,
  bool expressive = false,
  String title = 'Voz a MIDI',
}) {
  final bpm = corr.bpm;
  int tick(double sec) =>
      ((sec - corr.t0) * bpm / 60 * ticksPerQuarter).round().clamp(0, 1 << 27);

  // Pista de tempo.
  final mpqn = (60000000 / bpm).round();
  final denomPow = corr.beatsPerBar == 6 ? 3 : 2;
  final tempoTrack = _track([
    _Ev(0, 1, _text(0x03, title)),
    _Ev(0, 1, [0xFF, 0x51, 0x03, (mpqn >> 16) & 0xFF, (mpqn >> 8) & 0xFF, mpqn & 0xFF]),
    _Ev(0, 1, [0xFF, 0x58, 0x04, corr.beatsPerBar, denomPow, 24, 8]),
  ]);

  // Pista de notas (canal 1).
  final evs = <_Ev>[
    _Ev(0, 1, _text(0x03, instrument.label)),
    _Ev(0, 1, [0xC0, instrument.program]),
  ];
  if (expressive) {
    // RPN 0 = rango de pitch bend: 2 semitonos.
    evs.addAll([
      _Ev(0, 1, [0xB0, 101, 0]),
      _Ev(0, 1, [0xB0, 100, 0]),
      _Ev(0, 1, [0xB0, 6, 2]),
      _Ev(0, 1, [0xB0, 38, 0]),
    ]);
  }

  final real = notes.where((n) => !n.ghost).toList()
    ..sort((a, b) => corr.startOf(a).compareTo(corr.startOf(b)));

  for (var i = 0; i < real.length; i++) {
    final n = real[i];
    final s = corr.startOf(n);
    var e = corr.endOf(n);
    if (i + 1 < real.length) {
      final nextStart = corr.startOf(real[i + 1]);
      if (e > nextStart) e = nextStart; // monofónico: sin solapes
    }
    if (e <= corr.t0) continue;
    final ts = tick(s);
    var te = tick(e);
    if (te <= ts) te = ts + 1;
    final key = corr.midiOf(n);

    if (expressive) {
      final step = 0.02;
      var lastVal = -1;
      for (var t = s; t < e; t += step) {
        final c = corr.curveAt(n, t - (s - n.start));
        var cents = c.isNaN ? 0.0 : (c - key) * 100;
        cents = cents.clamp(-200.0, 200.0);
        final v = (8192 + cents / 200 * 8191).round().clamp(0, 16383);
        if (v == lastVal) continue;
        lastVal = v;
        final tt = tick(t);
        if (tt >= te) break;
        evs.add(_Ev(tt, 1, [0xE0, v & 0x7F, (v >> 7) & 0x7F]));
      }
      evs.add(_Ev(te, 0, [0xE0, 0x00, 0x40]));
    }
    evs.add(_Ev(ts, 2, [0x90, key, n.velocity.clamp(1, 127)]));
    evs.add(_Ev(te, 0, [0x80, key, 0]));
  }
  final noteTrack = _track(evs);

  final header = _chunk('MThd', [
    0, 1, // formato 1
    0, 2, // dos pistas
    (ticksPerQuarter >> 8) & 0xFF, ticksPerQuarter & 0xFF,
  ]);

  return Uint8List.fromList([
    ...header,
    ..._chunk('MTrk', tempoTrack),
    ..._chunk('MTrk', noteTrack),
  ]);
}
