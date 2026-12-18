import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../core/analyzer.dart';
import '../core/autotune.dart';
import '../core/key_detect.dart';
import '../core/midi_writer.dart';
import '../core/models.dart';
import '../core/segmenter.dart';

/// Estado del editor: notas, escala, autotune, tempo y deshacer.
class EditorState extends ChangeNotifier {
  final AnalysisResult res;
  final VoiceMode mode;
  final bool guided;

  List<Note> notes = [];
  double detail = 0.5;

  bool keyAuto = true;
  KeyChoice manualKey = const KeyChoice(0, false);
  List<KeyCandidate> ranked = [];

  double strength = 1.0;
  double naturalness = 0.5;
  int transpose = 0;

  double bpm;
  int beatsPerBar;
  double t0;
  double gridBeats = 0.25;
  double quantize;

  Instrument instrument = Instrument.piano;
  bool expressive = false;
  double voiceMix = 0;

  int? selectedId;
  final List<List<Note>> _undo = [];
  int _nextId = 1;

  EditorState({
    required this.res,
    required this.mode,
    required this.guided,
    required this.bpm,
    required this.beatsPerBar,
  })  : t0 = res.t0,
        quantize = guided ? 0.8 : 0.0 {
    redetect(saveUndo: false);
    if (!guided) {
      final onsets = realNotes.map((n) => n.start).toList()..sort();
      final est = estimateTempo(onsets);
      bpm = est.bpm;
      t0 = est.t0;
    }
  }

  Iterable<Note> get realNotes => notes.where((n) => !n.ghost);

  KeyChoice get key => keyAuto && ranked.isNotEmpty ? ranked.first.key : manualKey;

  KeyCandidate? get topCandidate => ranked.isEmpty ? null : ranked.first;

  /// La detección de escala es poco fiable: pocas notas o confianza baja.
  bool get keyUncertain =>
      keyAuto &&
      (countRealNotes(notes) < 8 || (topCandidate?.confidence ?? 0) < 0.35);

  Correction get correction => Correction(
        key: key,
        strength: strength,
        naturalness: naturalness,
        transpose: transpose,
        bpm: bpm,
        beatsPerBar: beatsPerBar,
        t0: t0.isNaN ? 0 : t0,
        gridBeats: gridBeats,
        quantize: quantize,
      );

  Note? get selected {
    for (final n in notes) {
      if (n.id == selectedId) return n;
    }
    return null;
  }

  void _pushUndo() {
    _undo.add([for (final n in notes) n.copy()]);
    if (_undo.length > 50) _undo.removeAt(0);
  }

  bool get canUndo => _undo.isNotEmpty;

  void undo() {
    if (_undo.isEmpty) return;
    notes = _undo.removeLast();
    _afterEdit(recomputeKey: true);
  }

  void _afterEdit({bool recomputeKey = false}) {
    if (recomputeKey) ranked = detectKey(notes);
    notifyListeners();
  }

  /// Vuelve a detectar notas. Las fijadas (pin) y las editadas se conservan.
  void redetect({bool saveUndo = true}) {
    if (saveUndo) _pushUndo();
    final kept = notes.where((n) => n.pinned && !n.ghost).toList();
    final p = DetectParams.fromDetail(detail, mode, res.noiseFloor);
    final fresh = detectNotes(res.track, p,
        clickTimes: res.clickTimes, onsets: res.onsets, firstId: _nextId);
    for (final n in fresh) {
      _nextId = math.max(_nextId, n.id + 1);
    }
    final filtered = fresh.where((n) => !kept.any((k) =>
        math.min(k.end, n.end) - math.max(k.start, n.start) > 0.02));
    notes = [...kept, ...filtered]..sort((a, b) => a.start.compareTo(b.start));
    if (selectedId != null && !notes.any((n) => n.id == selectedId)) {
      selectedId = null;
    }
    _afterEdit(recomputeKey: true);
  }

  void setDetail(double v) {
    detail = v;
    redetect(saveUndo: false);
  }

  void select(int? id) {
    selectedId = id;
    notifyListeners();
  }

  void setKeyAuto(bool v) {
    keyAuto = v;
    if (!v && ranked.isNotEmpty) manualKey = ranked.first.key;
    notifyListeners();
  }

  void setManualKey(KeyChoice k) {
    keyAuto = false;
    manualKey = k;
    notifyListeners();
  }

  void update(void Function() f) {
    f();
    notifyListeners();
  }

  // ---- Edición de la nota seleccionada ----

  void _edit(void Function(Note n) f, {bool recomputeKey = false}) {
    final n = selected;
    if (n == null) return;
    _pushUndo();
    f(n);
    _afterEdit(recomputeKey: recomputeKey);
  }

  void shiftPitch(int semis) => _edit((n) {
        final current = correction.pitchOf(n) - transpose;
        n.pitch = current.roundToDouble() + semis;
        n.manual = true;
        n.pinned = true;
      }, recomputeKey: true);

  void shiftTime(double sec) => _edit((n) {
        n.start += sec;
        n.end += sec;
        n.timeShift += sec;
        n.pinned = true;
      });

  void resize(double sec) => _edit((n) {
        n.end = math.max(n.start + 0.03, n.end + sec);
        n.pinned = true;
      });

  /// Mueve la nota arrastrándola (sin deshacer por cada paso).
  void beginDrag() {
    if (selected != null) _pushUndo();
  }

  void dragTo(Note n, double newStart, double newPitch) {
    final d = newStart - n.start;
    n.start += d;
    n.end += d;
    n.timeShift += d;
    final target = newPitch.roundToDouble();
    if ((target - (correction.pitchOf(n) - transpose)).abs() >= 0.5) {
      n.pitch = target;
      n.manual = true;
    }
    n.pinned = true;
    notifyListeners();
  }

  void endDrag() => _afterEdit(recomputeKey: true);

  void togglePin() => _edit((n) => n.pinned = !n.pinned);

  void deleteSelected() {
    final n = selected;
    if (n == null) return;
    _pushUndo();
    notes.removeWhere((x) => x.id == n.id);
    selectedId = null;
    _afterEdit(recomputeKey: true);
  }

  /// Corta la nota seleccionada en el instante [t] (o en su mitad).
  void split([double? t]) {
    final n = selected;
    if (n == null) return;
    final at = (t != null && t > n.start + 0.03 && t < n.end - 0.03)
        ? t
        : (n.start + n.end) / 2;
    _pushUndo();
    final b = n.copy(id: _nextId++)
      ..start = at
      ..pinned = true;
    n.end = at;
    n.pinned = true;
    notes.add(b);
    notes.sort((a, c) => a.start.compareTo(c.start));
    _afterEdit();
  }

  /// Une la nota seleccionada con la siguiente (Heal).
  void healWithNext() {
    final n = selected;
    if (n == null) return;
    final next = realNotes
        .where((x) => x.start >= n.start && x.id != n.id)
        .fold<Note?>(null, (best, x) => best == null || x.start < best.start ? x : best);
    if (next == null) return;
    _pushUndo();
    n.end = math.max(n.end, next.end);
    n.pinned = true;
    notes.removeWhere((x) => x.id == next.id);
    _afterEdit(recomputeKey: true);
  }

  /// Vuelve real una nota fantasma.
  void activateGhost(int id) {
    final i = notes.indexWhere((n) => n.id == id);
    if (i < 0) return;
    _pushUndo();
    notes[i].ghost = false;
    notes[i].pinned = true;
    selectedId = id;
    _afterEdit(recomputeKey: true);
  }

  /// Agrega una nota nueva (doble toque en un espacio vacío).
  void addNote(double start, double pitch) {
    _pushUndo();
    final len = correction.gridSec * 2;
    final p = pitch.roundToDouble();
    final n = Note(
      id: _nextId++,
      start: start,
      end: start + len,
      pitch: p,
      detectedPitch: p,
      curve: const [],
      curveStart: start,
      frameRate: res.track.frameRate,
      velocity: 90,
      pinned: true,
      manual: true,
    );
    notes.add(n);
    notes.sort((a, b) => a.start.compareTo(b.start));
    selectedId = n.id;
    _afterEdit(recomputeKey: true);
  }
}
