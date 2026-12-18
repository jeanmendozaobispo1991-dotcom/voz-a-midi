import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/analyzer.dart';
import '../core/models.dart';
import '../state/editor_state.dart';

class ProjectInfo {
  final String id;
  final String name;
  final DateTime savedAt;
  final int noteCount;
  final String keyLabel;
  final double duration;
  const ProjectInfo(this.id, this.name, this.savedAt, this.noteCount,
      this.keyLabel, this.duration);
}

/// Guarda cada proyecto en su carpeta: la grabación original (audio.wav) y
/// el estado del editor (proyecto.json).
class ProjectStore {
  ProjectStore._();
  static final instance = ProjectStore._();

  Future<Directory> _root() async {
    final docs = await getApplicationDocumentsDirectory();
    final d = Directory('${docs.path}/proyectos');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  Future<Directory> _dir(String id) async =>
      Directory('${(await _root()).path}/$id');

  Future<List<ProjectInfo>> list() async {
    final root = await _root();
    final out = <ProjectInfo>[];
    await for (final e in root.list()) {
      if (e is! Directory) continue;
      final f = File('${e.path}/proyecto.json');
      if (!await f.exists()) continue;
      try {
        final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
        final meta = j['meta'] as Map<String, dynamic>;
        out.add(ProjectInfo(
          e.uri.pathSegments.where((s) => s.isNotEmpty).last,
          meta['name'] as String,
          DateTime.parse(meta['savedAt'] as String),
          meta['noteCount'] as int,
          meta['key'] as String,
          (meta['duration'] as num).toDouble(),
        ));
      } catch (_) {}
    }
    out.sort((a, b) => b.savedAt.compareTo(a.savedAt));
    return out;
  }

  /// Guarda (o sobrescribe) el proyecto. Devuelve su id.
  Future<String> save(EditorState s, String name) async {
    final id = s.projectId ?? 'p${DateTime.now().millisecondsSinceEpoch}';
    final dir = await _dir(id);
    if (!await dir.exists()) await dir.create(recursive: true);
    final wav = File('${dir.path}/audio.wav');
    if (!await wav.exists()) {
      await wav.writeAsBytes(s.input.wavBytes, flush: true);
    }
    final j = {
      'meta': {
        'name': name,
        'savedAt': DateTime.now().toIso8601String(),
        'noteCount': s.realNotes.length,
        'key': s.key.label,
        'duration': s.res.audio.duration,
      },
      'state': s.toJson(),
    };
    final tmp = File('${dir.path}/proyecto.json.tmp');
    await tmp.writeAsString(jsonEncode(j), flush: true);
    await tmp.rename('${dir.path}/proyecto.json');
    s.projectId = id;
    s.projectName = name;
    s.dirty = false;
    return id;
  }

  /// Abre un proyecto: vuelve a analizar el audio y aplica lo guardado.
  Future<EditorState> open(String id) async {
    final dir = await _dir(id);
    final j = jsonDecode(await File('${dir.path}/proyecto.json').readAsString())
        as Map<String, dynamic>;
    final st = j['state'] as Map<String, dynamic>;
    final inp = st['input'] as Map<String, dynamic>;
    final bytes = await File('${dir.path}/audio.wav').readAsBytes();
    final input = AnalysisInput(
      wavBytes: bytes,
      guided: inp['guided'] as bool,
      clickInMic: inp['clickInMic'] as bool,
      clickFreq: (inp['clickFreq'] as num).toDouble(),
      beatTimes: [for (final t in inp['beatTimes'] as List) (t as num).toDouble()],
      countInBeats: inp['countInBeats'] as int,
      estimatedOffset: (inp['estimatedOffset'] as num).toDouble(),
    );
    final res = await compute(analyzeRecording, input);
    final editor = EditorState(
      res: res,
      input: input,
      mode: VoiceMode.values.firstWhere((m) => m.name == st['mode'],
          orElse: () => VoiceMode.canto),
      guided: st['guided'] as bool,
      bpm: (st['bpm'] as num).toDouble(),
      beatsPerBar: st['beatsPerBar'] as int,
    );
    editor.applyJson(st);
    editor.projectId = id;
    editor.projectName = (j['meta'] as Map<String, dynamic>)['name'] as String;
    editor.dirty = false;
    return editor;
  }

  Future<void> delete(String id) async {
    final dir = await _dir(id);
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}
