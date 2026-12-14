import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_utils.dart';
import 'autotune.dart';
import 'midi_writer.dart';
import 'models.dart';

const previewRate = 24000;

class _Voice {
  final List<double> harmonics;
  final double attack, decay, sustain, release;
  final double octave;
  const _Voice(this.harmonics, this.attack, this.decay, this.sustain,
      this.release, [this.octave = 0]);
}

const _voices = {
  Instrument.piano: _Voice([1, 0.5, 0.3, 0.18, 0.1, 0.06], 0.005, 0.6, 0.25, 0.15),
  Instrument.sinte: _Voice([1, 0.5, 0.33, 0.25, 0.2, 0.16, 0.14, 0.12], 0.01, 0.1, 0.8, 0.08),
  Instrument.bajo: _Voice([1, 0.6, 0.2, 0.08], 0.005, 0.3, 0.6, 0.06, -12),
  Instrument.flauta: _Voice([1, 0.15, 0.05], 0.06, 0.1, 0.9, 0.1),
  Instrument.cuerdas: _Voice([1, 0.7, 0.5, 0.35, 0.25, 0.18], 0.15, 0.2, 0.85, 0.25),
};

/// Resultado de la previsualización: WAV y el instante (s) de la grabación
/// que corresponde al inicio del WAV.
class Preview {
  final Uint8List wav;
  final double startTime;
  const Preview(this.wav, this.startTime);
}

/// Trabajo de previsualización para ejecutar en segundo plano con compute().
class PreviewJob {
  final List<Note> notes;
  final Correction corr;
  final Instrument instrument;
  final PcmAudio? original;
  final double originalGain;
  final bool expressive;

  /// Reproducir al menos hasta este instante (fin de la grabación).
  final double minEnd;
  const PreviewJob(this.notes, this.corr, this.instrument, this.original,
      this.originalGain, this.expressive, [this.minEnd = 0]);
}

Preview renderPreviewJob(PreviewJob j) => renderPreview(
      j.notes,
      j.corr,
      j.instrument,
      original: j.original,
      originalGain: j.originalGain,
      expressive: j.expressive,
      minEnd: j.minEnd,
    );

/// Sintetiza las notas (y opcionalmente la voz original) en un WAV mono.
Preview renderPreview(
  List<Note> notes,
  Correction corr,
  Instrument instrument, {
  PcmAudio? original,
  double originalGain = 0.0,
  bool expressive = false,
  double minEnd = 0,
}) {
  final real = notes.where((n) => !n.ghost).toList();
  var startT = corr.t0;
  var endT = corr.t0 + 1;
  for (final n in real) {
    startT = math.min(startT, corr.startOf(n));
    endT = math.max(endT, corr.endOf(n));
  }
  startT = math.max(0, startT - 0.2);
  endT = math.max(endT + 0.6, minEnd);
  final len = ((endT - startT) * previewRate).ceil();
  final out = Float32List(len);
  final v = _voices[instrument]!;

  for (final n in real) {
    final s = corr.startOf(n);
    final e = corr.endOf(n);
    final key = corr.midiOf(n) + v.octave;
    final amp = 0.25 * (n.velocity / 127);
    final i0 = ((s - startT) * previewRate).round();
    final noteLen = ((e - s) * previewRate).round();
    final relLen = (v.release * previewRate).round();
    var phase = 0.0;
    for (var k = 0; k < noteLen + relLen; k++) {
      final idx = i0 + k;
      if (idx < 0 || idx >= len) continue;
      final t = k / previewRate;
      var pitch = key.toDouble();
      if (expressive) {
        final c = corr.curveAt(n, n.start + t);
        if (!c.isNaN) pitch = c + v.octave;
      }
      phase += midiToHz(pitch) / previewRate;
      double env;
      if (t < v.attack) {
        env = t / v.attack;
      } else if (k < noteLen) {
        final td = t - v.attack;
        env = v.sustain + (1 - v.sustain) * math.exp(-td / v.decay);
      } else {
        final tr = (k - noteLen) / previewRate;
        final atEnd = v.sustain +
            (1 - v.sustain) * math.exp(-(noteLen / previewRate - v.attack) / v.decay);
        env = atEnd * math.exp(-tr / (v.release / 4));
      }
      var sample = 0.0;
      for (var h = 0; h < v.harmonics.length; h++) {
        sample += v.harmonics[h] * math.sin(2 * math.pi * phase * (h + 1));
      }
      out[idx] += sample * env * amp;
    }
  }

  if (original != null && originalGain > 0) {
    final src = resampleLinear(original.samples, original.sampleRate, previewRate);
    final off = (startT * previewRate).round();
    final g = originalGain * 0.9 / math.max(peakAbs(src), 1e-6);
    for (var i = 0; i < len; i++) {
      final j = i + off;
      if (j < src.length) out[i] += src[j] * g;
    }
  }

  final p = peakAbs(out);
  if (p > 0.98) {
    for (var i = 0; i < len; i++) {
      out[i] *= 0.98 / p;
    }
  }
  return Preview(encodeWav16(out, previewRate), startT);
}
