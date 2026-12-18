import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../core/audio_utils.dart';
import '../core/midi_writer.dart';
import '../core/models.dart';
import '../core/synth.dart';
import '../services/audio_service.dart';
import '../services/project_store.dart';
import '../state/editor_state.dart';
import 'piano_roll.dart';

class EditorScreen extends StatefulWidget {
  final EditorState state;
  const EditorScreen({super.key, required this.state});

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  EditorState get s => widget.state;
  bool _playing = false;
  bool _rendering = false;
  double _previewStart = 0;
  double _playhead = double.nan;
  double? _lastTapTime;
  StreamSubscription? _posSub;
  StreamSubscription? _doneSub;

  @override
  void initState() {
    super.initState();
    s.addListener(_onChange);
    final p = AudioService.instance.previewPlayer;
    _posSub = p.onPositionChanged.listen((d) {
      if (_playing && mounted) {
        setState(() => _playhead = _previewStart + d.inMicroseconds / 1e6);
      }
    });
    _doneSub = p.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _playing = false;
          _playhead = double.nan;
        });
      }
    });
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    s.removeListener(_onChange);
    _posSub?.cancel();
    _doneSub?.cancel();
    AudioService.instance.stopPreview();
    super.dispose();
  }

  Future<void> _togglePlay() async {
    if (_playing) {
      await AudioService.instance.stopPreview();
      setState(() {
        _playing = false;
        _playhead = double.nan;
      });
      return;
    }
    setState(() => _rendering = true);
    final job = PreviewJob(
      [for (final n in s.notes) n.copy()],
      s.correction,
      s.instrument,
      s.voiceMix > 0 ? s.res.audio : null,
      s.voiceMix,
      s.expressive,
      s.res.audio.duration,
    );
    final prev = await compute(renderPreviewJob, job);
    final path = await AudioService.instance.writePlayable('preview', prev.wav);
    _previewStart = prev.startTime;
    await AudioService.instance.playPreview(path);
    if (mounted) {
      setState(() {
        _rendering = false;
        _playing = true;
      });
    }
  }

  Future<void> _export() async {
    final choice = await showModalBottomSheet<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.music_note),
            title: const Text('MIDI limpio'),
            subtitle: const Text('Cada burbuja es una nota fija. Lo más fácil de usar.'),
            onTap: () => Navigator.pop(ctx, false),
          ),
          ListTile(
            leading: const Icon(Icons.waves),
            title: const Text('MIDI expresivo'),
            subtitle: const Text('Guarda deslizamientos y vibrato como pitch bend.'),
            onTap: () => Navigator.pop(ctx, true),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.mic),
            title: const Text('Grabación original (WAV)'),
            subtitle: const Text('Tu voz tal cual, para revisarla o enviarla.'),
            onTap: () {
              Navigator.pop(ctx);
              _shareRecording();
            },
          ),
        ]),
      ),
    );
    if (choice == null) return;
    final bytes = buildMidi(
      s.notes,
      s.correction,
      instrument: s.instrument,
      expressive: choice,
      title: 'Voz a MIDI - ${s.key.label}',
    );
    final stamp = DateTime.now();
    final name =
        'voz-a-midi ${stamp.year}-${_pad2(stamp.month)}-${_pad2(stamp.day)} ${_pad2(stamp.hour)}${_pad2(stamp.minute)}.mid';
    final path = await AudioService.instance.writeTemp(name, bytes);
    await SharePlus.instance.share(ShareParams(
      files: [XFile(path, mimeType: 'audio/midi')],
      subject: name,
    ));
  }

  Future<bool> _save() async {
    final now = DateTime.now();
    final ctrl = TextEditingController(
        text: s.projectName ??
            'Melodía ${_pad2(now.day)}-${_pad2(now.month)} ${_pad2(now.hour)}:${_pad2(now.minute)}');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Guardar proyecto'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Nombre'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text), child: const Text('Guardar')),
        ],
      ),
    );
    if (name == null || name.trim().isEmpty) return false;
    try {
      await ProjectStore.instance.save(s, name.trim());
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Guardado: ${name.trim()}')));
      }
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('No se pudo guardar: $e')));
      }
      return false;
    }
  }

  Future<void> _onBack() async {
    if (!s.dirty) {
      Navigator.of(context).pop();
      return;
    }
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('¿Guardar cambios?'),
        content: const Text('Si sales sin guardar, perderás esta grabación y tus ediciones.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'salir'), child: const Text('Salir sin guardar')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'guardar'), child: const Text('Guardar')),
        ],
      ),
    );
    if (!mounted) return;
    if (r == 'salir' || (r == 'guardar' && await _save())) {
      if (mounted) Navigator.of(context).pop();
    }
  }

  Future<void> _shareRecording() async {
    final a = s.res.audio;
    final bytes = encodeWav16(a.samples, a.sampleRate);
    final stamp = DateTime.now();
    final name =
        'voz-a-midi grabacion ${stamp.year}-${_pad2(stamp.month)}-${_pad2(stamp.day)} ${_pad2(stamp.hour)}${_pad2(stamp.minute)}.wav';
    final path = await AudioService.instance.writeTemp(name, bytes);
    await SharePlus.instance.share(ShareParams(
      files: [XFile(path, mimeType: 'audio/wav')],
      subject: name,
    ));
  }

  String _pad2(int v) => v.toString().padLeft(2, '0');

  Future<void> _keySheet() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
        void upd(VoidCallback f) {
          f();
          setLocal(() {});
        }

        var tonic = s.key.tonic;
        var minor = s.key.minor;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Escala', style: Theme.of(ctx).textTheme.titleLarge),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Detectar automáticamente'),
                value: s.keyAuto,
                onChanged: (v) => upd(() => s.setKeyAuto(v)),
              ),
              const Text('Más probables:'),
              const SizedBox(height: 6),
              Wrap(spacing: 8, children: [
                for (final c in s.ranked.take(3))
                  ChoiceChip(
                    label: Text('${c.key.label} · ${(c.confidence * 100).round()} %'),
                    selected: s.key == c.key,
                    onSelected: (_) => upd(() {
                      if (c == s.ranked.first) {
                        s.setKeyAuto(true);
                      } else {
                        s.setManualKey(c.key);
                      }
                    }),
                  ),
              ]),
              const Divider(height: 28),
              const Text('Elegir a mano:'),
              Row(children: [
                DropdownButton<int>(
                  value: tonic,
                  items: [
                    for (var i = 0; i < 12; i++)
                      DropdownMenuItem(value: i, child: Text(KeyChoice.names[i]))
                  ],
                  onChanged: (v) => upd(() => s.setManualKey(KeyChoice(v ?? 0, minor))),
                ),
                const SizedBox(width: 16),
                DropdownButton<bool>(
                  value: minor,
                  items: const [
                    DropdownMenuItem(value: false, child: Text('mayor')),
                    DropdownMenuItem(value: true, child: Text('menor')),
                  ],
                  onChanged: (v) => upd(() => s.setManualKey(KeyChoice(tonic, v ?? false))),
                ),
              ]),
            ]),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final top = s.topCandidate;
    final keyText = s.keyAuto && top != null
        ? '${top.key.label} · ${(top.confidence * 100).round()} % (auto)'
        : '${s.key.label} (manual)';
    final sel = s.selected;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: Scaffold(
      appBar: AppBar(
        title: Text(s.projectName ?? 'Editor'),
        actions: [
          IconButton(
            tooltip: 'Guardar proyecto',
            onPressed: _save,
            icon: Icon(s.dirty ? Icons.save_outlined : Icons.save),
          ),
          IconButton(
            tooltip: 'Deshacer',
            onPressed: s.canUndo ? s.undo : null,
            icon: const Icon(Icons.undo),
          ),
          IconButton(
            tooltip: _playing ? 'Detener' : 'Escuchar',
            onPressed: _rendering ? null : _togglePlay,
            icon: _rendering
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(_playing ? Icons.stop : Icons.play_arrow),
          ),
          IconButton(
            tooltip: 'Exportar MIDI',
            onPressed: _export,
            icon: const Icon(Icons.ios_share),
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Row(children: [
            ActionChip(
              avatar: const Icon(Icons.piano, size: 18),
              label: Text('Escala: $keyText'),
              onPressed: _keySheet,
            ),
            const Spacer(),
            Text('${s.realNotes.length} notas'),
          ]),
        ),
        if (s.res.peakDb < -50)
          MaterialBanner(
            backgroundColor: Colors.red.shade900,
            content: Text(
                'La grabación salió en silencio (pico ${s.res.peakDb.toStringAsFixed(0)} dB). '
                'Revisa que la app tenga permiso del micrófono y que nada lo tape.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Volver a grabar')),
            ],
          )
        else if (s.realNotes.isEmpty)
          MaterialBanner(
            content: const Text(
                'No se detectaron notas. Sube el control "Detalle" (abajo) '
                'o vuelve a grabar cantando más cerca y más fuerte.'),
            actions: [
              TextButton(
                  onPressed: () => s.setDetail(1.0), child: const Text('Detalle al máximo')),
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Volver a grabar')),
            ],
          )
        else if (s.notes.where((n) => n.ghost).length > s.realNotes.length)
          const MaterialBanner(
            content: Text(
                'Las burbujas transparentes son notas dudosas y no suenan. '
                'Doble toque en una para activarla, o sube "Detalle".'),
            actions: [SizedBox.shrink()],
          )
        else if (s.keyUncertain)
          MaterialBanner(
            content: const Text(
                'La escala no es segura (pocas notas o resultado dudoso). Confírmala.'),
            actions: [
              TextButton(onPressed: _keySheet, child: const Text('Revisar')),
            ],
          ),
        if (!s.res.clickAligned && s.guided && s.res.clickTimes.isNotEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              'No se oyó el clic en la grabación; el tempo se alineó por reloj.',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
          ),
        Expanded(
          child: PianoRoll(
            state: s,
            playhead: _playhead,
            onTapTime: (t) => _lastTapTime = t,
          ),
        ),
        if (sel != null) _noteBar(sel),
        _controls(),
      ]),
      ),
    );
  }

  Widget _noteBar(Note n) {
    final grid = s.correction.gridSec;
    Widget b(IconData i, String tip, VoidCallback f) =>
        IconButton(tooltip: tip, onPressed: f, icon: Icon(i));
    if (n.ghost) {
      return Material(
        color: Colors.black26,
        child: Row(children: [
          const SizedBox(width: 12),
          const Expanded(child: Text('Nota fantasma (bajo el umbral)')),
          TextButton.icon(
            onPressed: () => s.activateGhost(n.id),
            icon: const Icon(Icons.check),
            label: const Text('Activar'),
          ),
        ]),
      );
    }
    return Material(
      color: Colors.black26,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          b(Icons.keyboard_arrow_up, 'Subir semitono', () => s.shiftPitch(1)),
          b(Icons.keyboard_arrow_down, 'Bajar semitono', () => s.shiftPitch(-1)),
          b(Icons.chevron_left, 'Mover antes', () => s.shiftTime(-grid)),
          b(Icons.chevron_right, 'Mover después', () => s.shiftTime(grid)),
          b(Icons.compress, 'Acortar', () => s.resize(-grid)),
          b(Icons.expand, 'Alargar', () => s.resize(grid)),
          b(Icons.content_cut, 'Cortar', () => s.split(_lastTapTime)),
          b(Icons.merge, 'Unir con la siguiente', s.healWithNext),
          b(n.pinned ? Icons.push_pin : Icons.push_pin_outlined, 'Fijar', s.togglePin),
          b(Icons.delete_outline, 'Borrar', s.deleteSelected),
        ]),
      ),
    );
  }

  Widget _slider(String label, double v, ValueChanged<double> on,
      {double min = 0, double max = 1, String? value}) {
    return Row(children: [
      SizedBox(width: 104, child: Text(label)),
      Expanded(child: Slider(value: v.clamp(min, max), min: min, max: max, onChanged: on)),
      SizedBox(width: 44, child: Text(value ?? '${(v * 100).round()} %', textAlign: TextAlign.end)),
    ]);
  }

  Widget _controls() {
    return DefaultTabController(
      length: 4,
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                Tab(text: 'Detección'),
                Tab(text: 'Autotune'),
                Tab(text: 'Tempo'),
                Tab(text: 'Sonido'),
              ],
            ),
            SizedBox(
              height: 150,
              child: TabBarView(children: [
                ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                  _slider('Detalle', s.detail, s.setDetail,
                      value: s.detail < 0.34 ? 'Menos' : (s.detail > 0.66 ? 'Más' : 'Medio')),
                  const Text(
                    'Menos: notas largas y limpias. Más: capta adornos. '
                    'Las notas fijadas no cambian. Doble toque en una burbuja '
                    'transparente para activarla.',
                    style: TextStyle(fontSize: 12, color: Colors.white60),
                  ),
                ]),
                ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                  _slider('Fuerza', s.strength, (v) => s.update(() => s.strength = v)),
                  _slider('Naturalidad', s.naturalness, (v) => s.update(() => s.naturalness = v)),
                  Row(children: [
                    const SizedBox(width: 104, child: Text('Transponer')),
                    IconButton(onPressed: () => s.update(() => s.transpose -= 12), icon: const Text('-8va')),
                    IconButton(onPressed: () => s.update(() => s.transpose -= 1), icon: const Icon(Icons.remove)),
                    Text('${s.transpose > 0 ? '+' : ''}${s.transpose}'),
                    IconButton(onPressed: () => s.update(() => s.transpose += 1), icon: const Icon(Icons.add)),
                    IconButton(onPressed: () => s.update(() => s.transpose += 12), icon: const Text('+8va')),
                  ]),
                ]),
                ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                  Row(children: [
                    const SizedBox(width: 104, child: Text('Tempo')),
                    IconButton(
                        onPressed: () => s.update(() => s.bpm = (s.bpm - 1).clamp(40, 220)),
                        icon: const Icon(Icons.remove)),
                    Text('${s.bpm.toStringAsFixed(s.bpm % 1 == 0 ? 0 : 1)} BPM'),
                    IconButton(
                        onPressed: () => s.update(() => s.bpm = (s.bpm + 1).clamp(40, 220)),
                        icon: const Icon(Icons.add)),
                  ]),
                  Row(children: [
                    const SizedBox(width: 104, child: Text('Cuadrícula')),
                    DropdownButton<double>(
                      value: s.gridBeats,
                      items: const [
                        DropdownMenuItem(value: 1.0, child: Text('Negra')),
                        DropdownMenuItem(value: 0.5, child: Text('Corchea')),
                        DropdownMenuItem(value: 0.25, child: Text('Semicorchea')),
                        DropdownMenuItem(value: 1 / 3, child: Text('Tresillo')),
                      ],
                      onChanged: (v) => s.update(() => s.gridBeats = v ?? 0.25),
                    ),
                  ]),
                  _slider('Cuantizar', s.quantize, (v) => s.update(() => s.quantize = v)),
                  if (!s.guided)
                    Row(children: [
                      const SizedBox(width: 104, child: Text('Inicio')),
                      IconButton(
                          onPressed: () => s.update(() => s.t0 -= 0.02),
                          icon: const Icon(Icons.chevron_left)),
                      Text('${s.t0.toStringAsFixed(2)} s'),
                      IconButton(
                          onPressed: () => s.update(() => s.t0 += 0.02),
                          icon: const Icon(Icons.chevron_right)),
                    ]),
                ]),
                ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                  Row(children: [
                    const SizedBox(width: 104, child: Text('Instrumento')),
                    DropdownButton<Instrument>(
                      value: s.instrument,
                      items: [
                        for (final i in Instrument.values)
                          DropdownMenuItem(value: i, child: Text(i.label))
                      ],
                      onChanged: (v) => s.update(() => s.instrument = v ?? Instrument.piano),
                    ),
                  ]),
                  _slider('Voz original', s.voiceMix, (v) => s.update(() => s.voiceMix = v)),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Escuchar con expresión (pitch bend)'),
                    value: s.expressive,
                    onChanged: (v) => s.update(() => s.expressive = v),
                  ),
                ]),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
