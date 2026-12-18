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

  /// Datos con los que se analizó la toma (incluye el WAV original); se
  /// guardan con el proyecto para poder reabrirlo.
  final AnalysisInput input;

  /// Proyecto guardado (null = aún no se guardó).
  String? projectId;
  String? projectName;

  /// Hay cambios sin guardar.
  bool dirty = true;

  @override
  void notifyListeners() {
    dirty = true;
    super.notifyListeners();
  }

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
    required this.input,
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

extension EditorStateIO on EditorState {
  Map<String, dynamic> toJson() => {
        'version': 1,
        'mode': mode.name,
        'guided': guided,
        'detail': detail,
        'keyAuto': keyAuto,
        'manualKey': [manualKey.tonic, manualKey.minor],
        'strength': strength,
        'naturalness': naturalness,
        'transpose': transpose,
        'bpm': bpm,
        'beatsPerBar': beatsPerBar,
        't0': t0.isNaN ? null : t0,
        'gridBeats': gridBeats,
        'quantize': quantize,
        'instrument': instrument.name,
        'expressive': expressive,
        'voiceMix': voiceMix,
        'notes': [for (final n in notes) noteToJson(n)],
        'input': {
          'guided': input.guided,
          'clickInMic': input.clickInMic,
          'clickFreq': input.clickFreq,
          'beatTimes': input.beatTimes,
          'countInBeats': input.countInBeats,
          'estimatedOffset': input.estimatedOffset,
        },
      };

  /// Restaura lo guardado encima del estado recién analizado.
  void applyJson(Map<String, dynamic> j) {
    double d(String k, double def) => (j[k] as num?)?.toDouble() ?? def;
    detail = d('detail', detail);
    keyAuto = j['keyAuto'] as bool? ?? keyAuto;
    final mk = j['manualKey'] as List?;
    if (mk != null) manualKey = KeyChoice(mk[0] as int, mk[1] as bool);
    strength = d('strength', strength);
    naturalness = d('naturalness', naturalness);
    transpose = j['transpose'] as int? ?? transpose;
    bpm = d('bpm', bpm);
    beatsPerBar = j['beatsPerBar'] as int? ?? beatsPerBar;
    t0 = (j['t0'] as num?)?.toDouble() ?? t0;
    gridBeats = d('gridBeats', gridBeats);
    quantize = d('quantize', quantize);
    instrument = Instrument.values.firstWhere(
        (i) => i.name == j['instrument'],
        orElse: () => Instrument.piano);
    expressive = j['expressive'] as bool? ?? expressive;
    voiceMix = d('voiceMix', voiceMix);
    final ns = j['notes'] as List?;
    if (ns != null) {
      notes = [for (final n in ns) noteFromJson(n as Map<String, dynamic>)];
      notes.sort((a, b) => a.start.compareTo(b.start));
      _nextId = notes.fold<int>(1, (m, n) => math.max(m, n.id + 1));
      _undo.clear();
    }
    selectedId = null;
    ranked = detectKey(notes);
    notifyListeners();
    dirty = false;
  }
}

Map<String, dynamic> noteToJson(Note n) => {
      'id': n.id,
      'start': n.start,
      'end': n.end,
      'pitch': n.pitch,
      'detectedPitch': n.detectedPitch,
      'curve': [for (final c in n.curve) c.isNaN ? null : c],
      'curveStart': n.curveStart,
      'frameRate': n.frameRate,
      'velocity': n.velocity,
      'pinned': n.pinned,
      'manual': n.manual,
      'ghost': n.ghost,
      'timeShift': n.timeShift,
    };

Note noteFromJson(Map<String, dynamic> j) {
  double d(String k) => (j[k] as num).toDouble();
  return Note(
    id: j['id'] as int,
    start: d('start'),
    end: d('end'),
    pitch: d('pitch'),
    detectedPitch: d('detectedPitch'),
    curve: [
      for (final c in (j['curve'] as List? ?? const []))
        c == null ? double.nan : (c as num).toDouble()
    ],
    curveStart: d('curveStart'),
    frameRate: d('frameRate'),
    velocity: j['velocity'] as int,
    pinned: j['pinned'] as bool? ?? false,
    manual: j['manual'] as bool? ?? false,
    ghost: j['ghost'] as bool? ?? false,
  )..timeShift = (j['timeShift'] as num?)?.toDouble() ?? 0;
}
