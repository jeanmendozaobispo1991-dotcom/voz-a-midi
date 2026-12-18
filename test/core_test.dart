import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voz_a_midi/core/analyzer.dart';
import 'package:voz_a_midi/core/audio_utils.dart';
import 'package:voz_a_midi/core/autotune.dart';
import 'package:voz_a_midi/core/click.dart';
import 'package:voz_a_midi/core/key_detect.dart';
import 'package:voz_a_midi/core/leveler.dart';
import 'package:voz_a_midi/core/midi_writer.dart';
import 'package:voz_a_midi/core/models.dart';
import 'package:voz_a_midi/core/onsets.dart';
import 'package:voz_a_midi/core/pitch.dart';
import 'package:voz_a_midi/core/segmenter.dart';
import 'package:voz_a_midi/core/synth.dart';
import 'package:voz_a_midi/state/editor_state.dart';

/// "Voz" sintética: armónicos, vibrato y desafinación global.
Float32List synthMelody(List<int> notes, double noteSec, int sr,
    {double detuneCents = 20, double gapSec = 0.06}) {
  final rnd = math.Random(1);
  final total = notes.length * (noteSec + gapSec) + 0.3;
  final x = Float32List((total * sr).ceil());
  var phase = 0.0;
  var t = 0.15;
  for (final n in notes) {
    final i0 = (t * sr).round();
    final len = (noteSec * sr).round();
    for (var k = 0; k < len; k++) {
      final tt = k / sr;
      final vib = 0.25 * math.sin(2 * math.pi * 5.5 * tt); // ±25 cents
      final f = midiToHz(n + detuneCents / 100 + vib);
      phase += f / sr;
      final env = math.min(1.0, math.min(tt / 0.02, (noteSec - tt) / 0.03));
      var s = 0.0;
      for (var h = 1; h <= 5; h++) {
        s += math.sin(2 * math.pi * phase * h) / h;
      }
      x[i0 + k] = (0.3 * env * s + 0.002 * (rnd.nextDouble() - 0.5)).toDouble();
    }
    t += noteSec + gapSec;
  }
  return x;
}

/// Tarareo "mmm" grave y suave grabado con micrófono de celular: casi todo en
/// la nota base, graves recortados, volumen desigual y golpe final.
Uint8List phoneHumWav(List<int> notes, List<double> amps, int sr) {
  final rnd = math.Random(5);
  const noteSec = 0.45, gap = 0.08;
  final total = 0.6 + notes.length * (noteSec + gap) + 0.5;
  var x = Float32List((total * sr).ceil());
  var phase = 0.0;
  var t = 0.6;
  for (var n = 0; n < notes.length; n++) {
    final i0 = (t * sr).round();
    final len = (noteSec * sr).round();
    for (var k = 0; k < len; k++) {
      final tt = k / sr;
      final f = midiToHz(notes[n] + 0.15 * math.sin(2 * math.pi * 5 * tt));
      phase += f / sr;
      final env = math.min(1.0, math.min(tt / 0.03, (noteSec - tt) / 0.04));
      var s = 0.0;
      for (var h = 1; h <= 4; h++) {
        s += math.sin(2 * math.pi * phase * h) / (h * h);
      }
      x[i0 + k] = amps[n] * env * s;
    }
    t += noteSec + gap;
  }
  // Micrófono de celular: corta fuerte por debajo de ~200 Hz.
  x = applyChain(x, [Biquad.highpass(200, sr), Biquad.highpass(200, sr)]);
  for (var i = 0; i < x.length; i++) {
    x[i] += 0.0004 * (rnd.nextDouble() - 0.5);
  }
  // Golpe del botón de detener.
  final hit = x.length - (0.15 * sr).round();
  for (var k = 0; k < 0.01 * sr; k++) {
    x[hit + k] += 0.9 * math.exp(-k / (0.002 * sr)) * (k.isEven ? 1 : -1);
  }
  return encodeWav16(x, sr);
}

/// Voz con o sin consonante ("ta-ta-ta" vs "mmm") en la misma nota, sin
/// silencios entre sílabas.
Uint8List syllablesWav(int midi, int count, {required bool consonant}) {
  const sr = 48000;
  const syl = 0.35;
  final rnd = math.Random(9);
  final x = Float32List(((0.5 + count * syl + 0.6) * sr).round());
  var phase = 0.0;
  final start = (0.5 * sr).round();
  final total = (count * syl * sr).round();
  for (var k = 0; k < total; k++) {
    final t = k / sr;
    final inSyl = t % syl;
    phase += midiToHz(midi + 0.1 * math.sin(2 * math.pi * 5 * t)) / sr;
    var amp = 0.1 * (1 + 0.15 * math.sin(2 * math.pi * 4 * t));
    if (consonant && inSyl < 0.03) amp *= 0.75; // cierre corto de la "t"
    var v = 0.0;
    for (var h = 1; h <= 5; h++) {
      v += math.sin(2 * math.pi * phase * h) / h;
    }
    v *= amp;
    if (consonant && inSyl >= 0.03 && inSyl < 0.04) {
      v += 0.12 * (rnd.nextDouble() * 2 - 1); // chasquido de la "t"
    }
    x[start + k] = v;
  }
  for (var i = 0; i < x.length; i++) {
    x[i] += 0.0003 * (rnd.nextDouble() - 0.5);
  }
  return encodeWav16(x, sr);
}

void main() {
  test('WAV: codificar y decodificar', () {
    final x = Float32List.fromList([0, 0.5, -0.5, 0.25]);
    final a = decodeWav(encodeWav16(x, 16000));
    expect(a.sampleRate, 16000);
    expect(a.samples.length, 4);
    expect(a.samples[1], closeTo(0.5, 0.001));
  });

  test('YIN detecta un La 440', () {
    const sr = 16000;
    final x = Float32List(sr);
    for (var i = 0; i < sr; i++) {
      x[i] = 0.5 * math.sin(2 * math.pi * 440 * i / sr);
    }
    final t = computePitchTrack(x, sr);
    final mid = t.midi[t.length ~/ 2];
    expect(mid, closeTo(69, 0.05));
    expect(t.conf[t.length ~/ 2], greaterThan(0.9));
  });

  test('Detecta notas de una melodía cantada con vibrato y desafinación', () {
    const sr = 16000;
    final melody = [60, 62, 64, 65, 67];
    final x = normalize(synthMelody(melody, 0.4, sr));
    var track = computePitchTrack(x, sr);
    final off = estimateTuningOffset(track);
    expect(off, closeTo(0.2, 0.08));
    track = applyTuning(track, off);
    final notes = detectNotes(
            track, DetectParams.fromDetail(0.5, VoiceMode.canto, 0.001))
        .where((n) => !n.ghost)
        .toList();
    expect(notes.map((n) => n.pitch.round()).toList(), melody);
    for (final n in notes) {
      expect(n.duration, closeTo(0.4, 0.08));
    }
  });

  test('Notas repetidas se separan', () {
    const sr = 16000;
    final x = normalize(synthMelody([64, 64, 64], 0.3, sr, gapSec: 0.03));
    final track = computePitchTrack(x, sr);
    final notes = detectNotes(
            track, DetectParams.fromDetail(0.6, VoiceMode.canto, 0.001))
        .where((n) => !n.ghost)
        .toList();
    expect(notes.length, 3);
  });

  Note mk(int id, double s, double e, double p) => Note(
        id: id,
        start: s,
        end: e,
        pitch: p,
        detectedPitch: p,
        curve: const [],
        curveStart: s,
        frameRate: 100,
        velocity: 100,
      );

  test('Detector de escala: Sol mayor', () {
    // Sol Si Re Sol La Si Do Re Fa# Sol
    final seq = [67, 71, 74, 67, 69, 71, 72, 74, 66, 67];
    final durs = [0.8, 0.4, 0.6, 0.8, 0.3, 0.4, 0.3, 0.6, 0.3, 1.0];
    var t = 0.0;
    final notes = <Note>[];
    for (var i = 0; i < seq.length; i++) {
      notes.add(mk(i, t, t + durs[i], seq[i].toDouble()));
      t += durs[i];
    }
    final ranked = detectKey(notes);
    expect(ranked.first.key, const KeyChoice(7, false));
    expect(ranked.first.confidence, greaterThan(0.3));
  });

  test('Autotune lleva a la nota de la escala más cercana', () {
    const c = KeyChoice(0, false);
    expect(nearestInScale(61.2, c), 62);
    expect(nearestInScale(60.4, c), 60);
    expect(nearestInScale(66.4, c), 67); // Fa# -> Sol
  });

  test('Cuantización y MIDI', () {
    const corr = Correction(
      key: KeyChoice(0, false),
      strength: 1,
      naturalness: 1,
      transpose: 0,
      bpm: 120,
      beatsPerBar: 4,
      t0: 1.0,
      gridBeats: 0.5,
      quantize: 1,
    );
    final n = mk(1, 1.27, 1.74, 61.3);
    expect(corr.startOf(n), closeTo(1.25, 1e-9));
    expect(corr.midiOf(n), 62);

    final bytes = buildMidi([n, mk(2, 1.76, 2.2, 64)], corr);
    expect(String.fromCharCodes(bytes.sublist(0, 4)), 'MThd');
    var tracks = 0, noteOns = 0;
    for (var i = 0; i + 4 <= bytes.length; i++) {
      if (String.fromCharCodes(bytes.sublist(i, i + 4)) == 'MTrk') tracks++;
    }
    for (var i = 0; i + 2 < bytes.length; i++) {
      if (bytes[i] == 0x90 && (bytes[i + 1] == 62 || bytes[i + 1] == 64)) {
        noteOns++;
      }
    }
    expect(tracks, 2);
    expect(noteOns, 2);
  });

  test('Ubica el clic en la grabación', () {
    const sr = 48000;
    const lag = 0.123;
    final times = [0.3, 0.8, 1.3, 1.8];
    final rec = Float32List((2.5 * sr).round());
    final rnd = math.Random(2);
    for (var i = 0; i < rec.length; i++) {
      rec[i] = 0.01 * (rnd.nextDouble() - 0.5);
    }
    for (final t in times) {
      final i0 = ((t + lag) * sr).round();
      for (var k = 0; k < 0.008 * sr; k++) {
        final tt = k / sr;
        rec[i0 + k] +=
            0.2 * math.sin(2 * math.pi * 4000 * tt) * math.exp(-tt / 0.0025);
      }
    }
    final got = alignClicks(rec, sr, times, 4000);
    expect(got, isNotNull);
    expect(got!, closeTo(lag, 0.003));
  });

  test('Sin clic audible no inventa un desfase', () {
    const sr = 48000;
    final rec = Float32List(sr * 2);
    final rnd = math.Random(3);
    for (var i = 0; i < rec.length; i++) {
      rec[i] = 0.01 * (rnd.nextDouble() - 0.5);
    }
    expect(alignClicks(rec, sr, [0.3, 0.8, 1.3], 4000), isNull);
  });

  test('Estimación de tempo', () {
    final onsets = [for (var i = 0; i < 12; i++) 0.7 + i * 0.5];
    final r = estimateTempo(onsets);
    expect(r.bpm, closeTo(120, 1));
  });

  test('Compresor: sube lo bajito y no sube el silencio', () {
    const sr = 16000;
    final x = Float32List(sr * 2);
    for (var i = 0; i < sr; i++) {
      x[i] = 0.01 * math.sin(2 * math.pi * 200 * i / sr); // voz bajita
    }
    final rnd = math.Random(4);
    for (var i = sr; i < 2 * sr; i++) {
      x[i] = 0.0005 * (rnd.nextDouble() - 0.5); // silencio con ruido
    }
    final y = levelVoice(x, sr);
    expect(rmsOf(y, 2000, 14000), greaterThan(0.1));
    expect(rmsOf(y, sr + 2000, 2 * sr), lessThan(0.01));
  });

  test('Tarareo grave, suave y desparejo grabado con celular', () {
    const sr = 48000;
    final melody = [45, 47, 48, 50, 52, 50, 48];
    final amps = [0.03, 0.008, 0.02, 0.005, 0.03, 0.01, 0.02];
    final res = analyzeRecording(AnalysisInput(
      wavBytes: phoneHumWav(melody, amps, sr),
      guided: false,
      clickInMic: false,
      clickFreq: 4000,
      beatTimes: const [],
      countInBeats: 0,
      estimatedOffset: 0,
    ));
    final notes = detectNotes(res.track,
            DetectParams.fromDetail(0.5, VoiceMode.tarareo, res.noiseFloor))
        .where((n) => !n.ghost)
        .toList();
    expect(notes.map((n) => n.pitch.round()).toList(), melody);
  });

  AnalysisResult analyzeFree(Uint8List wav) => analyzeRecording(AnalysisInput(
        wavBytes: wav,
        guided: false,
        clickInMic: false,
        clickFreq: 4000,
        beatTimes: const [],
        countInBeats: 0,
        estimatedOffset: 0,
      ));

  test('Ataques: "ta-ta-ta" en la misma nota da tres notas', () {
    final res = analyzeFree(syllablesWav(62, 3, consonant: true));
    final notes = detectNotes(
            res.track, DetectParams.fromDetail(0.5, VoiceMode.tarareo, res.noiseFloor),
            onsets: res.onsets)
        .where((n) => !n.ghost)
        .toList();
    expect(notes.length, 3);
    for (var i = 0; i < 3; i++) {
      expect(notes[i].pitch.round(), 62);
      expect(notes[i].start, closeTo(0.5 + i * 0.35 + 0.03, 0.04));
    }
  });

  test('Sin ataques: "mmm" sostenido sigue siendo una nota', () {
    final res = analyzeFree(syllablesWav(62, 3, consonant: false));
    final notes = detectNotes(
            res.track, DetectParams.fromDetail(0.5, VoiceMode.tarareo, res.noiseFloor),
            onsets: res.onsets)
        .where((n) => !n.ghost)
        .toList();
    expect(notes.length, 1);
    final strong = res.onsets.where((o) => o.time > 0.6).length;
    expect(strong, 0);
  });

  test('Detector de ataques directo', () {
    const sr = 48000;
    final a = decodeWav(syllablesWav(60, 4, consonant: true));
    final on = detectOnsets(a.samples, sr).where((o) => o.strength >= 8).toList();
    expect(on.length, 4);
  });

  test('Previsualización: suenan todas las notas hasta el final', () {
    const corr = Correction(
      key: null, strength: 0, naturalness: 1, transpose: 0, bpm: 120,
      beatsPerBar: 4, t0: 0.5, gridBeats: 0.25, quantize: 0,
    );
    final notes = [mk(1, 0.6, 1.0, 60), mk(2, 1.0, 2.4, 64), mk(3, 2.5, 3.6, 67)];
    for (final inst in Instrument.values) {
      final prev = renderPreview(notes, corr, inst, minEnd: 4.0);
      final a = decodeWav(prev.wav);
      expect(prev.startTime + a.duration, greaterThanOrEqualTo(4.0));
      for (final n in notes) {
        // Se oye al principio y casi al final de cada nota.
        for (final t in [n.start + 0.05, n.end - 0.08]) {
          final i = ((t - prev.startTime) * a.sampleRate).round();
          expect(rmsOf(a.samples, i, i + 480), greaterThan(0.01),
              reason: '${inst.label} nota ${n.id} en $t');
        }
      }
    }
  });

  test('Proyecto: guardar y restaurar el estado del editor', () {
    final input = AnalysisInput(
      wavBytes: syllablesWav(62, 3, consonant: true),
      guided: false,
      clickInMic: false,
      clickFreq: 4000,
      beatTimes: const [],
      countInBeats: 0,
      estimatedOffset: 0,
    );
    final res = analyzeRecording(input);
    EditorState make() => EditorState(
        res: res, input: input, mode: VoiceMode.tarareo, guided: false,
        bpm: 100, beatsPerBar: 4);
    final a = make();
    a.select(a.realNotes.first.id);
    a.shiftPitch(2);
    a.update(() {
      a.quantize = 0.3;
      a.instrument = Instrument.bajo;
      a.transpose = -12;
    });
    final json = jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>;
    final b = make()..applyJson(json);
    expect(b.notes.length, a.notes.length);
    expect(b.realNotes.first.pitch, a.realNotes.first.pitch);
    expect(b.realNotes.first.manual, isTrue);
    expect(b.quantize, 0.3);
    expect(b.instrument, Instrument.bajo);
    expect(b.transpose, -12);
    expect(b.dirty, isFalse);
  });
}
