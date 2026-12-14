import 'dart:typed_data';

/// Qué tipo de sonido se graba.
enum VoiceMode {
  canto('Canto'),
  tarareo('Tarareo'),
  silbido('Silbido');

  final String label;
  const VoiceMode(this.label);
}

/// Resultado del detector de altura: un valor por cuadro (~100 por segundo).
class PitchTrack {
  final double frameRate;

  /// Tiempo (s) del centro del primer cuadro.
  final double timeOffset;

  /// Altura en MIDI con decimales (NaN = sin altura).
  final Float32List midi;

  /// Confianza 0..1 del detector.
  final Float32List conf;

  /// Volumen RMS del cuadro (audio normalizado).
  final Float32List rms;

  const PitchTrack({
    required this.frameRate,
    required this.timeOffset,
    required this.midi,
    required this.conf,
    required this.rms,
  });

  int get length => midi.length;
  double timeOf(int i) => timeOffset + i / frameRate;
  int frameAt(double t) =>
      ((t - timeOffset) * frameRate).round().clamp(0, length == 0 ? 0 : length - 1);
}

/// Una nota (una "burbuja" del editor).
class Note {
  final int id;
  double start;
  double end;

  /// Centro de la nota en MIDI con decimales (tras corregir afinación global).
  double pitch;

  /// Centro detectado originalmente (referencia para la curva).
  final double detectedPitch;

  /// Curva de afinación real: un valor MIDI por cuadro desde [curveStart].
  final List<double> curve;
  final double curveStart;
  final double frameRate;

  int velocity;

  /// Fijada: no cambia al re-detectar.
  bool pinned;

  /// Altura puesta a mano: el autotune no la toca.
  bool manual;

  /// Nota fantasma (candidata bajo el umbral).
  bool ghost;

  Note({
    required this.id,
    required this.start,
    required this.end,
    required this.pitch,
    required this.detectedPitch,
    required this.curve,
    required this.curveStart,
    required this.frameRate,
    required this.velocity,
    this.pinned = false,
    this.manual = false,
    this.ghost = false,
  });

  /// Cuánto se movió la nota en el tiempo respecto a la detección.
  double timeShift = 0;

  double get duration => end - start;

  Note copy({int? id}) => Note(
        id: id ?? this.id,
        start: start,
        end: end,
        pitch: pitch,
        detectedPitch: detectedPitch,
        curve: curve,
        curveStart: curveStart,
        frameRate: frameRate,
        velocity: velocity,
        pinned: pinned,
        manual: manual,
        ghost: ghost,
      )..timeShift = timeShift;

  /// Valor de la curva en el instante [t] (NaN si no hay dato).
  /// Si la nota se movió en el tiempo, la curva se mueve con ella.
  double curveAt(double t) {
    final i = ((t - timeShift - curveStart) * frameRate).round();
    if (i < 0 || i >= curve.length) return double.nan;
    return curve[i];
  }
}

/// Tonalidad: tónica 0..11 (Do = 0) y modo.
class KeyChoice {
  final int tonic;
  final bool minor;
  const KeyChoice(this.tonic, this.minor);

  static const names = [
    'Do', 'Do#', 'Re', 'Mi♭', 'Mi', 'Fa', 'Fa#', 'Sol', 'La♭', 'La', 'Si♭', 'Si'
  ];

  String get label => '${names[tonic]} ${minor ? 'menor' : 'mayor'}';

  @override
  bool operator ==(Object other) =>
      other is KeyChoice && other.tonic == tonic && other.minor == minor;

  @override
  int get hashCode => tonic * 2 + (minor ? 1 : 0);
}

class KeyCandidate {
  final KeyChoice key;
  final double confidence; // 0..1
  final double correlation;
  const KeyCandidate(this.key, this.confidence, this.correlation);
}
