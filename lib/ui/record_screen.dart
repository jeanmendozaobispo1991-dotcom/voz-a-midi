import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../core/analyzer.dart';
import '../core/click.dart';
import '../services/audio_service.dart';
import '../state/editor_state.dart';
import '../state/settings.dart';
import 'editor_screen.dart';

class RecordScreen extends StatefulWidget {
  const RecordScreen({super.key});

  @override
  State<RecordScreen> createState() => _RecordScreenState();
}

enum _Phase { preparing, recording, analyzing, error }

class _RecordScreenState extends State<RecordScreen>
    with SingleTickerProviderStateMixin {
  static const maxSec = 120.0;

  _Phase _phase = _Phase.preparing;
  String _error = '';
  late final Ticker _ticker;
  final _sw = Stopwatch();
  double _recStarted = 0;
  double _playStarted = 0;
  List<double> _beats = [];
  int _lastBeat = -1;
  double _pulse = 0;
  double _db = -60;
  StreamSubscription? _ampSub;

  RecordSettings get s => settings;
  int get _countInBeats => s.guided ? s.countInBars * s.beatsPerBar : 0;

  /// Retraso de lo que el usuario oye respecto a la pista de clic.
  double get _heardDelay => s.bluetooth ? s.bluetoothLatency : 0;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _start();
  }

  Future<void> _start() async {
    try {
      final a = AudioService.instance;
      await a.configure();
      String? clickPath;
      if (s.guided) {
        _beats = beatTimes(
          bpm: s.bpm,
          beatsPerBar: s.beatsPerBar,
          countInBars: s.countInBars,
          totalSec: maxSec + 2,
        );
        if (s.clickOn) {
          final wav = buildClickTrack(
            times: _beats,
            beatsPerBar: s.beatsPerBar,
            totalSec: maxSec + 2,
            channel: s.channel,
            freq: s.clickFreq,
            volume: s.effectiveClickVolume,
          );
          clickPath = await a.writePlayable('click', wav);
        }
      }
      _sw.start();
      await a.startRecording('toma.wav');
      _recStarted = _sw.elapsedMicroseconds / 1e6;
      if (clickPath != null) await a.playClick(clickPath);
      _playStarted = _sw.elapsedMicroseconds / 1e6;
      _ampSub = a.amplitude().listen((amp) {
        _db = amp.current.isFinite ? amp.current : -60;
      });
      setState(() => _phase = _Phase.recording);
      _ticker.start();
    } catch (e) {
      setState(() {
        _phase = _Phase.error;
        _error = '$e';
      });
    }
  }

  void _onTick(Duration _) {
    final now = _sw.elapsedMicroseconds / 1e6;
    final sincePlay = now - _playStarted - _heardDelay;
    if (s.guided && _beats.isNotEmpty) {
      var k = -1;
      for (var i = 0; i < _beats.length; i++) {
        if (_beats[i] <= sincePlay) {
          k = i;
        } else {
          break;
        }
      }
      if (k != _lastBeat && k >= 0) {
        _lastBeat = k;
        _pulse = 1;
        if (s.vibrationOn) {
          if (k % s.beatsPerBar == 0) {
            HapticFeedback.heavyImpact();
          } else {
            HapticFeedback.mediumImpact();
          }
        }
      }
    }
    _pulse = math.max(0, _pulse - 0.08);
    if (now - _recStarted >= maxSec) _stop();
    if (mounted) setState(() {});
  }

  Future<void> _stop() async {
    if (_phase != _Phase.recording) return;
    _ticker.stop();
    await _ampSub?.cancel();
    setState(() => _phase = _Phase.analyzing);
    final bytes = await AudioService.instance.stopRecording();
    if (bytes == null) {
      setState(() {
        _phase = _Phase.error;
        _error = 'No se pudo leer la grabación.';
      });
      return;
    }
    final input = AnalysisInput(
      wavBytes: bytes,
      guided: s.guided,
      clickInMic: s.guided && s.clickOn && !s.headphones,
      clickFreq: s.clickFreq,
      beatTimes: _beats,
      countInBeats: _countInBeats,
      estimatedOffset: _playStarted - _recStarted + _heardDelay,
    );
    try {
      final res = await compute(analyzeRecording, input);
      if (!mounted) return;
      final st = EditorState(
        res: res,
        input: input,
        mode: s.mode,
        guided: s.guided,
        bpm: s.bpm,
        beatsPerBar: s.beatsPerBar,
      );
      Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => EditorScreen(state: st)));
    } catch (e) {
      setState(() {
        _phase = _Phase.error;
        _error = 'Error al analizar: $e';
      });
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _ampSub?.cancel();
    if (_phase == _Phase.recording || _phase == _Phase.preparing) {
      AudioService.instance.cancel();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final elapsed = _phase == _Phase.recording
        ? _sw.elapsedMicroseconds / 1e6 - _recStarted
        : 0.0;

    Widget center;
    switch (_phase) {
      case _Phase.preparing:
        center = const CircularProgressIndicator();
      case _Phase.analyzing:
        center = Column(mainAxisSize: MainAxisSize.min, children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text('Detectando notas y escala…', style: t.titleMedium),
        ]);
      case _Phase.error:
        center = Padding(
          padding: const EdgeInsets.all(24),
          child: Text(_error, textAlign: TextAlign.center),
        );
      case _Phase.recording:
        String big;
        String small;
        if (!s.guided) {
          big = '●';
          small = 'Grabando libre';
        } else if (_lastBeat < _countInBeats) {
          big = _lastBeat < 0 ? '…' : '${_countInBeats - _lastBeat}';
          small = 'Prepárate… canta cuando diga ¡CANTA!';
        } else {
          final b = _lastBeat - _countInBeats;
          big = '${b % s.beatsPerBar + 1}';
          small = '¡CANTA!  ·  Compás ${b ~/ s.beatsPerBar + 1}';
        }
        final accent = s.guided && _lastBeat >= 0 && _lastBeat % s.beatsPerBar == 0;
        final size = 160 + (s.visualOn ? _pulse * 40 : 0.0);
        center = Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: (accent ? scheme.secondary : scheme.primary)
                  .withValues(alpha: 0.25 + (s.visualOn ? _pulse * 0.6 : 0.0)),
            ),
            child: Text(big, style: t.displayLarge),
          ),
          const SizedBox(height: 16),
          Text(small, style: t.titleMedium),
          const SizedBox(height: 24),
          const Text('Tu voz (si no se mueve, el micrófono no capta)'),
          const SizedBox(height: 6),
          SizedBox(
            width: 220,
            child: LinearProgressIndicator(
              value: ((_db + 60) / 60).clamp(0.0, 1.0),
              minHeight: 10,
              color: _db > -1 ? Colors.redAccent : null,
            ),
          ),
          const SizedBox(height: 8),
          Text('${elapsed.toStringAsFixed(1)} s'),
        ]);
    }

    return Scaffold(
      appBar: AppBar(title: Text(s.guided ? '${s.bpm.round()} BPM' : 'Grabación libre')),
      body: Center(child: center),
      floatingActionButton: _phase == _Phase.recording
          ? FloatingActionButton.large(
              onPressed: _stop,
              backgroundColor: Colors.redAccent,
              child: const Icon(Icons.stop, size: 40),
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
    );
  }
}
