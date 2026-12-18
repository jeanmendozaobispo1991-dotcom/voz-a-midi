import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart' as asess;
import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../core/audio_utils.dart';
import '../core/click.dart';

enum HeadphoneKind { ninguno, cable, bluetooth }

/// Grabación y reproducción. Configura el micrófono sin el procesamiento
/// de llamadas del teléfono (sin control de ganancia ni supresión de ruido).
class AudioService {
  AudioService._();
  static final instance = AudioService._();

  final AudioRecorder _rec = AudioRecorder();
  final ap.AudioPlayer _clickPlayer = ap.AudioPlayer();
  final ap.AudioPlayer _previewPlayer = ap.AudioPlayer();
  bool _configured = false;

  static const recordRate = 48000;

  ap.AudioPlayer get previewPlayer => _previewPlayer;

  Future<void> configure() async {
    if (_configured) return;
    final session = await asess.AudioSession.instance;
    await session.configure(asess.AudioSessionConfiguration(
      avAudioSessionCategory: asess.AVAudioSessionCategory.playAndRecord,
      avAudioSessionCategoryOptions:
          asess.AVAudioSessionCategoryOptions.defaultToSpeaker |
              asess.AVAudioSessionCategoryOptions.allowBluetoothA2dp,
      // "measurement" desactiva el procesamiento de voz de iOS.
      avAudioSessionMode: asess.AVAudioSessionMode.measurement,
      androidAudioAttributes: const asess.AndroidAudioAttributes(
        contentType: asess.AndroidAudioContentType.music,
        usage: asess.AndroidAudioUsage.media,
      ),
      androidAudioFocusGainType: asess.AndroidAudioFocusGainType.gainTransient,
    ));

    // Que el reproductor no cambie la sesión de audio al sonar.
    final ctx = ap.AudioContext(
      iOS: ap.AudioContextIOS(
        category: ap.AVAudioSessionCategory.playAndRecord,
        options: const {
          ap.AVAudioSessionOptions.defaultToSpeaker,
          ap.AVAudioSessionOptions.allowBluetoothA2DP,
          ap.AVAudioSessionOptions.mixWithOthers,
        },
      ),
      android: const ap.AudioContextAndroid(
        isSpeakerphoneOn: false,
        stayAwake: false,
        contentType: ap.AndroidContentType.music,
        usageType: ap.AndroidUsageType.media,
        audioFocus: ap.AndroidAudioFocus.none,
      ),
    );
    await ap.AudioPlayer.global.setAudioContext(ctx);
    await _clickPlayer.setReleaseMode(ap.ReleaseMode.stop);
    await _previewPlayer.setReleaseMode(ap.ReleaseMode.stop);
    _configured = true;
  }

  Future<bool> hasPermission() => _rec.hasPermission();

  /// Detecta audífonos conectados.
  Future<HeadphoneKind> detectHeadphones() async {
    try {
      final session = await asess.AudioSession.instance;
      final devices = await session.getDevices(includeInputs: false);
      var kind = HeadphoneKind.ninguno;
      for (final d in devices) {
        final name = d.type.name.toLowerCase();
        if (name.contains('bluetooth') && !name.contains('sco')) {
          kind = HeadphoneKind.bluetooth;
        } else if ((name.contains('wired') ||
                name.contains('headphone') ||
                name.contains('headset') ||
                name.contains('usb')) &&
            kind == HeadphoneKind.ninguno) {
          kind = HeadphoneKind.cable;
        }
      }
      return kind;
    } catch (_) {
      return HeadphoneKind.ninguno;
    }
  }

  Future<String> _tmp(String name) async {
    final dir = await getTemporaryDirectory();
    return '${dir.path}/$name';
  }

  Future<String> writeTemp(String name, Uint8List bytes) async {
    final path = await _tmp(name);
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  int _serial = 0;
  final Map<String, String> _lastPlayable = {};

  /// Escribe un audio para reproducir con un nombre NUEVO cada vez.
  /// El reproductor de Android no recarga un archivo si la ruta es la misma,
  /// y seguía tocando la versión anterior (cortada o distinta).
  Future<String> writePlayable(String base, Uint8List bytes) async {
    final old = _lastPlayable[base];
    final path = await writeTemp(
        '${base}_${DateTime.now().millisecondsSinceEpoch}_${_serial++}.wav', bytes);
    _lastPlayable[base] = path;
    if (old != null) {
      try {
        await File(old).delete();
      } catch (_) {}
    }
    return path;
  }

  RecordConfig get _config => const RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: recordRate,
        numChannels: 1,
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
        // Por defecto el grabador se PAUSA cuando otro sonido toma el audio
        // (por ejemplo, nuestro propio clic). Eso dejaba la toma en silencio.
        audioInterruption: AudioInterruptionMode.none,
        androidConfig: AndroidRecordConfig(
          // "unprocessed" sale en silencio en algunos teléfonos; reconocimiento de
          // voz funciona en casi todos y procesa poco.
          audioSource: AndroidAudioSource.voiceRecognition,
        ),
        iosConfig: IosRecordConfig(manageAudioSession: false),
      );

  StreamSubscription<RecordState>? _stateSub;

  /// Si el sistema pausa la grabación, se reanuda sola.
  void _watchState() {
    _stateSub ??= _rec.onStateChanged().listen((st) async {
      if (st == RecordState.pause) {
        try {
          await _rec.resume();
        } catch (_) {}
      }
    });
  }

  Stream<Amplitude> amplitude() =>
      _rec.onAmplitudeChanged(const Duration(milliseconds: 60));

  /// Empieza a grabar. Devuelve el instante (reloj) en que empezó.
  Future<void> startRecording(String fileName) async {
    await configure();
    final path = await _tmp(fileName);
    final f = File(path);
    if (await f.exists()) await f.delete();
    _watchState();
    await _rec.start(_config, path: path);
  }

  Future<Uint8List?> stopRecording() async {
    final path = await _rec.stop();
    await _clickPlayer.stop();
    if (path == null) return null;
    return File(path).readAsBytes();
  }

  Future<void> cancel() async {
    try {
      await _rec.cancel();
    } catch (_) {}
    await _clickPlayer.stop();
  }

  Future<void> playClick(String path) async {
    await _clickPlayer.stop();
    await _clickPlayer.play(ap.DeviceFileSource(path, mimeType: 'audio/wav'),
        volume: 1.0);
  }

  Future<void> stopClick() => _clickPlayer.stop();

  Future<void> playPreview(String path) async {
    await _previewPlayer.stop();
    await _previewPlayer.play(ap.DeviceFileSource(path, mimeType: 'audio/wav'));
  }

  Future<void> stopPreview() => _previewPlayer.stop();

  /// Calibración: suena un clic por cada bocina y se elige la que llega
  /// más baja al micrófono.
  Future<({ClickChannel channel, double left, double right})>
      calibrateSpeaker() async {
    await configure();
    const freq = 4000.0;
    final path = await writePlayable('calib', buildCalibrationTrack(freq));
    final sw = Stopwatch()..start();
    await startRecording('calib_rec.wav');
    final recStarted = sw.elapsedMilliseconds / 1000;
    await playClick(path);
    final playStarted = sw.elapsedMilliseconds / 1000;
    await Future<void>.delayed(const Duration(milliseconds: 2700));
    final bytes = await stopRecording();
    if (bytes == null) {
      return (channel: ClickChannel.derecha, left: 0.0, right: 0.0);
    }
    final a = decodeWav(bytes);
    final est = playStarted - recStarted;
    final lag = alignClicks(
            a.samples, a.sampleRate, [...calibLeft, ...calibRight], freq) ??
        est;
    final l = clickEnergyAt(
        a.samples, a.sampleRate, [for (final t in calibLeft) t + lag], freq);
    final r = clickEnergyAt(
        a.samples, a.sampleRate, [for (final t in calibRight) t + lag], freq);
    return (
      channel: l <= r ? ClickChannel.izquierda : ClickChannel.derecha,
      left: l,
      right: r,
    );
  }
}
