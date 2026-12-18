import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_utils.dart';
import 'click.dart';
import 'leveler.dart';
import 'onsets.dart';
import 'models.dart';
import 'pitch.dart';

/// Datos de una toma, para analizarla en segundo plano (isolate).
class AnalysisInput {
  final Uint8List wavBytes;
  final bool guided;

  /// El clic sonó por la bocina (sin audífonos): hay que limpiarlo.
  final bool clickInMic;
  final double clickFreq;

  /// Tiempos de cada clic, contados desde el inicio de la pista de clic.
  final List<double> beatTimes;
  final int countInBeats;

  /// Desfase estimado por reloj entre la pista de clic y la grabación (s).
  final double estimatedOffset;

  const AnalysisInput({
    required this.wavBytes,
    required this.guided,
    required this.clickInMic,
    required this.clickFreq,
    required this.beatTimes,
    required this.countInBeats,
    required this.estimatedOffset,
  });
}

class AnalysisResult {
  final PcmAudio audio;
  final PitchTrack track;
  final double tuningOffset;
  final double noiseFloor;

  /// Instantes de cada clic dentro de la grabación (s).
  final List<double> clickTimes;

  /// El desfase del clic se midió en el audio (no solo por reloj).
  final bool clickAligned;

  /// Inicio del compás 1 dentro de la grabación (NaN en grabación libre).
  final double t0;

  /// Pico de la grabación original en dB (muy bajo = salió en silencio).
  final double peakDb;

  /// Ataques detectados en la grabación original.
  final List<Onset> onsets;

  const AnalysisResult({
    required this.audio,
    required this.track,
    required this.tuningOffset,
    required this.noiseFloor,
    required this.clickTimes,
    required this.clickAligned,
    required this.t0,
    required this.peakDb,
    this.onsets = const [],
  });
}

/// Limpia el audio y lo prepara para el detector (~16 kHz).
({Float32List x, int sr}) prepareForPitch(PcmAudio a,
    {double? notchFreq, double trimEndSec = 0.35, double parallelMix = 0.0}) {
  final sr = a.sampleRate;
  final chain = <Biquad>[
    Biquad.highpass(60, sr),
    // El micrófono del celular capta poco los graves: se realzan un poco.
    Biquad.lowShelf(220, sr, 6),
  ];
  if (notchFreq != null && notchFreq < sr / 2) {
    chain
      ..add(Biquad.notch(notchFreq, sr, 2))
      ..add(Biquad.notch(notchFreq, sr, 2));
  }
  final factor = math.max(1, (sr / 16000).round());
  final cutoff = math.min(3000.0, sr / factor * 0.45);
  chain
    ..add(Biquad.lowpass(cutoff, sr))
    ..add(Biquad.lowpass(cutoff, sr));
  var x = applyChain(a.samples, chain);
  x = pick(x, factor);
  final sr2 = sr ~/ factor;
  // El final suele traer el golpe del botón de detener: se silencia.
  final trim = (trimEndSec * sr2).round();
  for (var i = math.max(0, x.length - trim); i < x.length; i++) {
    x[i] = 0;
  }
  // Compresión en paralelo: la señal comprimida (tarareo parejo, lo bajito
  // sube) se mezcla con la original, que conserva lo fuerte y las bajadas de
  // volumen entre notas repetidas.
  // (Desactivada por defecto: con voz real detectaba peor que la
  // compresión normal de la versión 6.)
  final wet = levelVoice(x, sr2);
  if (parallelMix <= 0) return (x: wet, sr: sr2);
  final dry = normalize(Float32List.fromList(x), 0.5);
  for (var i = 0; i < x.length; i++) {
    wet[i] += dry[i] * parallelMix;
  }
  if (peakAbs(wet) > 0.95) normalize(wet, 0.95);
  return (x: wet, sr: sr2);
}

AnalysisResult analyzeRecording(AnalysisInput input) {
  final audio = decodeWav(input.wavBytes);
  final sr = audio.sampleRate;
  final peak = peakAbs(audio.samples);
  final peakDb = peak > 0 ? 20 * math.log(peak) / math.ln10 : -120.0;

  // 1. Ubicar el clic en la grabación.
  var offset = input.estimatedOffset;
  var aligned = false;
  if (input.guided && input.clickInMic && input.countInBeats > 0) {
    final countIn = input.beatTimes.take(input.countInBeats).toList();
    final lag = alignClicks(audio.samples, sr, countIn, input.clickFreq);
    if (lag != null) {
      offset = lag;
      aligned = true;
    }
  }
  final clickTimes = [for (final t in input.beatTimes) t + offset];
  final t0 = input.guided && clickTimes.length > input.countInBeats
      ? clickTimes[input.countInBeats]
      : double.nan;

  // 2. Limpieza y detección de altura.
  final prep = prepareForPitch(audio,
      notchFreq: input.clickInMic ? input.clickFreq : null);
  var track = computePitchTrack(prep.x, prep.sr);

  // 2b. Ataques, sobre la grabación original (sin comprimir).
  final onsets = detectOnsets(
    audio.samples,
    sr,
    notchFreq: input.clickInMic ? input.clickFreq : null,
    excludeTimes: input.clickInMic ? clickTimes : const [],
  );

  // 3. Ruido de fondo: durante la cuenta previa o, si no hay, lo más bajo.
  final rmsList = <double>[];
  for (var i = 0; i < track.length; i++) {
    final t = track.timeOf(i);
    if (!t0.isNaN) {
      if (t > 0.15 && t < t0 - 0.15) rmsList.add(track.rms[i]);
    } else {
      rmsList.add(track.rms[i]);
    }
  }
  // Si el usuario ya cantaba en la cuenta previa, no hay que confundir su voz
  // con ruido: se usa un percentil bajo y un tope respecto a toda la toma.
  final all = [for (var i = 0; i < track.length; i++) track.rms[i].toDouble()];
  var noise = t0.isNaN ? percentile(rmsList, 0.1) : percentile(rmsList, 0.3);
  noise = math.max(1e-4, math.min(noise, percentile(all, 0.3)));

  // 4. Afinación global.
  final tuning = estimateTuningOffset(track);
  track = applyTuning(track, tuning);

  return AnalysisResult(
    audio: audio,
    track: track,
    tuningOffset: tuning,
    noiseFloor: noise,
    clickTimes: clickTimes,
    clickAligned: aligned,
    t0: t0,
    peakDb: peakDb,
    onsets: onsets,
  );
}

/// Estima tempo e inicio a partir de los ataques (grabación libre).
({double bpm, double t0}) estimateTempo(List<double> onsets) {
  if (onsets.length < 3) {
    return (bpm: 100, t0: onsets.isEmpty ? 0 : onsets.first);
  }
  final t0 = onsets.first;
  var bestBpm = 100.0, bestScore = -double.infinity;
  for (var bpm = 60.0; bpm <= 180; bpm += 0.5) {
    final p = 60 / bpm / 2; // corcheas
    var s = 0.0;
    for (final t in onsets) {
      s += math.cos(2 * math.pi * (t - t0) / p);
    }
    s /= onsets.length;
    // Preferencia suave por tempos cercanos a 110.
    final prior = math.exp(-math.pow(math.log(bpm / 110) / 0.5, 2) / 2);
    s = s * 0.8 + prior * 0.2;
    if (s > bestScore) {
      bestScore = s;
      bestBpm = bpm;
    }
  }
  return (bpm: bestBpm, t0: t0);
}
