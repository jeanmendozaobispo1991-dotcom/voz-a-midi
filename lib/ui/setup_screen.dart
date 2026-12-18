import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/audio_utils.dart';
import '../core/click.dart';
import '../core/models.dart';
import '../services/audio_service.dart';
import '../state/settings.dart';
import 'projects_screen.dart';
import 'record_screen.dart';

class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  final _taps = <DateTime>[];
  bool _busy = false;
  String? _calibInfo;

  RecordSettings get s => settings;

  @override
  void initState() {
    super.initState();
    _refreshHeadphones();
  }

  Future<void> _refreshHeadphones() async {
    final k = await AudioService.instance.detectHeadphones();
    if (mounted) setState(() => s.detected = k);
  }

  void _tapTempo() {
    final now = DateTime.now();
    if (_taps.isNotEmpty && now.difference(_taps.last).inMilliseconds > 2000) {
      _taps.clear();
    }
    _taps.add(now);
    if (_taps.length > 6) _taps.removeAt(0);
    if (_taps.length >= 2) {
      final ms = _taps.last.difference(_taps.first).inMilliseconds / (_taps.length - 1);
      setState(() => s.bpm = (60000 / ms).clamp(40, 220).roundToDouble());
    }
  }

  Future<void> _calibrate() async {
    setState(() {
      _busy = true;
      _calibInfo = 'Calibrando… guarda silencio 3 segundos';
    });
    try {
      final r = await AudioService.instance.calibrateSpeaker();
      s.calibratedChannel = r.channel;
      _calibInfo =
          'Clic por la bocina ${r.channel == ClickChannel.izquierda ? 'izquierda' : 'derecha'} '
          '(la que menos llega al micrófono)';
    } catch (e) {
      _calibInfo = 'No se pudo calibrar: $e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _record() async {
    final ok = await AudioService.instance.hasPermission();
    if (!ok) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Necesito permiso del micrófono para grabar.')));
      return;
    }
    await _refreshHeadphones();
    if (s.needsCalibration) await _calibrate();
    if (!mounted) return;
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const RecordScreen()));
    _refreshHeadphones();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final hpLabel = switch (s.detected) {
      HeadphoneKind.ninguno => 'No hay audífonos conectados',
      HeadphoneKind.cable => 'Audífonos con cable conectados',
      HeadphoneKind.bluetooth => 'Audífonos Bluetooth conectados',
    };
    return Scaffold(
      appBar: AppBar(
        title: const Text('Voz a MIDI'),
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ProjectsScreen())),
            icon: const Icon(Icons.folder_open),
            label: const Text('Mis proyectos'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
        children: [
          Text('¿Qué vas a grabar?', style: t.titleMedium),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            for (final m in VoiceMode.values)
              ChoiceChip(
                label: Text(m.label),
                selected: s.mode == m,
                onSelected: (_) => setState(() => s.mode = m),
              ),
            const Tooltip(
              message: 'Llega en la fase 3',
              child: ChoiceChip(label: Text('Beatbox (pronto)'), selected: false),
            ),
          ]),
          const Divider(height: 32),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('Con guía'), icon: Icon(Icons.timer)),
              ButtonSegment(value: false, label: Text('Libre'), icon: Icon(Icons.gesture)),
            ],
            selected: {s.guided},
            onSelectionChanged: (v) => setState(() => s.guided = v.first),
          ),
          if (!s.guided)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Cantas a tu ritmo y la app calcula el tempo después.'),
            ),
          if (s.guided) ...[
            const SizedBox(height: 16),
            Row(children: [
              Text('Tempo', style: t.titleMedium),
              const Spacer(),
              IconButton(
                  onPressed: () => setState(() => s.bpm = math.max(40, s.bpm - 1)),
                  icon: const Icon(Icons.remove)),
              Text('${s.bpm.round()} BPM', style: t.titleLarge),
              IconButton(
                  onPressed: () => setState(() => s.bpm = math.min(220, s.bpm + 1)),
                  icon: const Icon(Icons.add)),
            ]),
            Slider(
              value: s.bpm,
              min: 40,
              max: 220,
              divisions: 180,
              onChanged: (v) => setState(() => s.bpm = v.roundToDouble()),
            ),
            OutlinedButton.icon(
              onPressed: _tapTempo,
              icon: const Icon(Icons.touch_app),
              label: const Text('Toca al ritmo (tap tempo)'),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Text('Compás', style: t.titleMedium),
              const Spacer(),
              DropdownButton<int>(
                value: s.beatsPerBar,
                items: const [
                  DropdownMenuItem(value: 4, child: Text('4/4')),
                  DropdownMenuItem(value: 3, child: Text('3/4')),
                  DropdownMenuItem(value: 6, child: Text('6/8')),
                ],
                onChanged: (v) => setState(() => s.beatsPerBar = v ?? 4),
              ),
            ]),
            Row(children: [
              Text('Cuenta previa', style: t.titleMedium),
              const Spacer(),
              DropdownButton<int>(
                value: s.countInBars,
                items: const [
                  DropdownMenuItem(value: 1, child: Text('1 compás')),
                  DropdownMenuItem(value: 2, child: Text('2 compases')),
                ],
                onChanged: (v) => setState(() => s.countInBars = v ?? 1),
              ),
            ]),
            const Divider(height: 32),
            Text('Audífonos', style: t.titleMedium),
            const SizedBox(height: 4),
            Row(children: [
              Icon(s.detected == HeadphoneKind.ninguno ? Icons.speaker_phone : Icons.headphones,
                  size: 18),
              const SizedBox(width: 6),
              Expanded(child: Text(hpLabel)),
              IconButton(onPressed: _refreshHeadphones, icon: const Icon(Icons.refresh)),
            ]),
            SegmentedButton<HeadphoneMode>(
              segments: const [
                ButtonSegment(value: HeadphoneMode.auto, label: Text('Automático')),
                ButtonSegment(value: HeadphoneMode.sin, label: Text('Sin')),
                ButtonSegment(value: HeadphoneMode.con, label: Text('Con')),
              ],
              selected: {s.headphoneMode},
              onSelectionChanged: (v) => setState(() => s.headphoneMode = v.first),
            ),
            const SizedBox(height: 8),
            Text(s.headphones
                ? 'Modo con audífonos: clic normal por ambos oídos.'
                : 'Modo sin audífonos: clic suave por la bocina más lejana del micrófono, '
                    'y la app lo borra antes de detectar notas.'),
            const SizedBox(height: 16),
            Text('Guía', style: t.titleMedium),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Clic'),
              value: s.clickOn,
              onChanged: (v) => setState(() => s.clickOn = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Vibración en cada tiempo'),
              value: s.vibrationOn,
              onChanged: (v) => setState(() => s.vibrationOn = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Pulso visual'),
              value: s.visualOn,
              onChanged: (v) => setState(() => s.visualOn = v),
            ),
            if (s.clickOn && !s.headphones) ...[
              Row(children: [
                const Text('Volumen del clic'),
                Expanded(
                  child: Slider(
                    value: s.clickVolume,
                    min: 0.1,
                    max: 1,
                    onChanged: (v) => setState(() => s.clickVolume = v),
                  ),
                ),
              ]),
              Row(children: [
                const Text('Bocina del clic'),
                const Spacer(),
                DropdownButton<ClickSide>(
                  value: s.clickSide,
                  items: const [
                    DropdownMenuItem(value: ClickSide.auto, child: Text('Automática')),
                    DropdownMenuItem(value: ClickSide.izquierda, child: Text('Izquierda')),
                    DropdownMenuItem(value: ClickSide.derecha, child: Text('Derecha')),
                  ],
                  onChanged: (v) => setState(() => s.clickSide = v ?? ClickSide.auto),
                ),
              ]),
              OutlinedButton.icon(
                onPressed: _busy ? null : _calibrate,
                icon: const Icon(Icons.tune),
                label: const Text('Calibrar bocina'),
              ),
              if (_calibInfo != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_calibInfo!, style: t.bodySmall),
                ),
            ],
            if (s.bluetooth) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final lat = await showDialog<double>(
                      context: context, builder: (_) => const _LatencyDialog());
                  if (lat != null) setState(() => s.bluetoothLatency = lat);
                },
                icon: const Icon(Icons.bluetooth_audio),
                label: Text(s.bluetoothLatency > 0
                    ? 'Retraso Bluetooth: ${(s.bluetoothLatency * 1000).round()} ms'
                    : 'Medir retraso Bluetooth'),
              ),
            ],
          ],
          const Divider(height: 32),
          OutlinedButton.icon(
            onPressed: () => showDialog(
                context: context, builder: (_) => const _LevelDialog()),
            icon: const Icon(Icons.graphic_eq),
            label: const Text('Prueba de nivel (5 s)'),
          ),
          const SizedBox(height: 8),
          Text(
            'Consejo: canta a 15–30 cm del teléfono, apóyalo en una superficie '
            'firme y no tapes el micrófono.',
            style: t.bodySmall,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.large(
        onPressed: _busy ? null : _record,
        child: _busy ? const CircularProgressIndicator() : const Icon(Icons.mic, size: 40),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
    );
  }
}

/// Prueba de nivel: el usuario canta su parte más fuerte durante 5 s.
class _LevelDialog extends StatefulWidget {
  const _LevelDialog();
  @override
  State<_LevelDialog> createState() => _LevelDialogState();
}

class _LevelDialogState extends State<_LevelDialog> {
  double _db = -60;
  double _maxDb = -60;
  bool _done = false;
  StreamSubscription? _sub;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final a = AudioService.instance;
    if (!await a.hasPermission()) return;
    await a.startRecording('level.wav');
    _sub = a.amplitude().listen((amp) {
      if (!mounted) return;
      setState(() {
        _db = amp.current.isFinite ? amp.current : -60;
        _maxDb = math.max(_maxDb, _db);
      });
    });
    _timer = Timer(const Duration(seconds: 5), _finish);
  }

  Future<void> _finish() async {
    await _sub?.cancel();
    final bytes = await AudioService.instance.stopRecording();
    if (bytes != null) {
      final a = decodeWav(bytes);
      final p = peakAbs(a.samples);
      _maxDb = p > 0 ? 20 * math.log(p) / math.ln10 : -90;
    }
    if (mounted) setState(() => _done = true);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sub?.cancel();
    if (!_done) AudioService.instance.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final level = ((_db + 60) / 60).clamp(0.0, 1.0);
    String verdict;
    Color color;
    if (_maxDb > -1) {
      verdict = 'Saturando: aléjate un poco del teléfono.';
      color = Colors.redAccent;
    } else if (_maxDb < -24) {
      verdict = 'Muy bajo: acércate o canta más fuerte.';
      color = Colors.orangeAccent;
    } else {
      verdict = 'Nivel correcto.';
      color = Colors.greenAccent;
    }
    return AlertDialog(
      title: const Text('Prueba de nivel'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(_done ? verdict : 'Canta la parte más fuerte de tu melodía…'),
        const SizedBox(height: 16),
        LinearProgressIndicator(
          value: _done ? ((_maxDb + 60) / 60).clamp(0.0, 1.0) : level,
          minHeight: 14,
          color: _done ? color : null,
        ),
        const SizedBox(height: 8),
        Text('Pico: ${_maxDb.toStringAsFixed(1)} dB'),
      ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: const Text('Cerrar')),
      ],
    );
  }
}

/// Medición del retraso Bluetooth: suena un clic y el usuario toca al oírlo.
class _LatencyDialog extends StatefulWidget {
  const _LatencyDialog();
  @override
  State<_LatencyDialog> createState() => _LatencyDialogState();
}

class _LatencyDialogState extends State<_LatencyDialog> {
  static const period = 0.75;
  static const count = 10;
  final _sw = Stopwatch();
  final _taps = <double>[];
  bool _running = false;
  Timer? _end;

  Future<void> _start() async {
    final times = [for (var i = 0; i < count; i++) 0.5 + i * period];
    final wav = buildClickTrack(
      times: times,
      beatsPerBar: 1,
      totalSec: 0.5 + count * period + 0.5,
      channel: ClickChannel.ambos,
      freq: 2000,
      volume: 0.7,
    );
    final path = await AudioService.instance.writePlayable('lat', wav);
    await AudioService.instance.configure();
    _taps.clear();
    _sw
      ..reset()
      ..start();
    await AudioService.instance.playClick(path);
    setState(() => _running = true);
    _end = Timer(Duration(milliseconds: ((0.5 + count * period + 0.6) * 1000).round()),
        _finish);
  }

  void _finish() {
    _sw.stop();
    final diffs = <double>[];
    for (final tap in _taps) {
      final k = ((tap - 0.5) / period).round();
      if (k < 2 || k >= count) continue; // los primeros sirven para entrar en ritmo
      diffs.add(tap - (0.5 + k * period));
    }
    final lat = diffs.isEmpty ? 0.0 : median(diffs).clamp(0.0, 0.5);
    if (mounted) Navigator.pop(context, lat);
  }

  @override
  void dispose() {
    _end?.cancel();
    AudioService.instance.stopClick();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Retraso Bluetooth'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(_running
            ? 'Toca el botón justo cuando oigas cada clic.'
            : 'Sonarán 10 clics por tus audífonos.'),
        const SizedBox(height: 16),
        SizedBox(
          width: 140,
          height: 140,
          child: FilledButton(
            style: FilledButton.styleFrom(shape: const CircleBorder()),
            onPressed: _running
                ? () => _taps.add(_sw.elapsedMicroseconds / 1e6)
                : _start,
            child: Text(_running ? '¡Toca!' : 'Empezar'),
          ),
        ),
      ]),
    );
  }
}
