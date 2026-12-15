import 'dart:math' as math;
import 'dart:typed_data';

/// Audio mono en coma flotante (-1..1).
class PcmAudio {
  final Float32List samples;
  final int sampleRate;
  const PcmAudio(this.samples, this.sampleRate);
  double get duration => samples.length / sampleRate;
}

/// Lee un WAV PCM (8/16/24/32 bits enteros o 32 bits float) y lo mezcla a mono.
PcmAudio decodeWav(Uint8List bytes) {
  if (bytes.length < 44 ||
      String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF' ||
      String.fromCharCodes(bytes.sublist(8, 12)) != 'WAVE') {
    throw const FormatException('No es un archivo WAV');
  }
  final bd = ByteData.sublistView(bytes);
  var pos = 12;
  var channels = 1, rate = 44100, bits = 16, format = 1;
  var dataStart = -1, dataLen = 0;
  while (pos + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(pos, pos + 4));
    var size = bd.getUint32(pos + 4, Endian.little);
    final body = pos + 8;
    if (id == 'fmt ') {
      format = bd.getUint16(body, Endian.little);
      channels = bd.getUint16(body + 2, Endian.little);
      rate = bd.getUint32(body + 4, Endian.little);
      bits = bd.getUint16(body + 14, Endian.little);
      if (format == 0xFFFE && size >= 26) {
        format = bd.getUint16(body + 24, Endian.little);
      }
    } else if (id == 'data') {
      // Algunos grabadores dejan el tamaño en 0 o 0xFFFFFFFF.
      if (size == 0 || body + size > bytes.length) size = bytes.length - body;
      dataStart = body;
      dataLen = size;
      break;
    }
    pos = body + size + (size & 1);
  }
  if (dataStart < 0) throw const FormatException('WAV sin datos');
  final bytesPerSample = bits ~/ 8;
  final frameBytes = bytesPerSample * channels;
  final frames = dataLen ~/ frameBytes;
  final out = Float32List(frames);
  for (var f = 0; f < frames; f++) {
    var acc = 0.0;
    for (var c = 0; c < channels; c++) {
      final o = dataStart + f * frameBytes + c * bytesPerSample;
      double v;
      if (format == 3 && bits == 32) {
        v = bd.getFloat32(o, Endian.little);
      } else if (bits == 16) {
        v = bd.getInt16(o, Endian.little) / 32768.0;
      } else if (bits == 24) {
        var x = bytes[o] | (bytes[o + 1] << 8) | (bytes[o + 2] << 16);
        if (x & 0x800000 != 0) x -= 0x1000000;
        v = x / 8388608.0;
      } else if (bits == 32) {
        v = bd.getInt32(o, Endian.little) / 2147483648.0;
      } else {
        v = (bytes[o] - 128) / 128.0;
      }
      acc += v;
    }
    out[f] = acc / channels;
  }
  return PcmAudio(out, rate);
}

/// Escribe un WAV PCM 16 bits. Si [right] es null, sale en mono.
Uint8List encodeWav16(Float32List left, int sampleRate, {Float32List? right}) {
  final channels = right == null ? 1 : 2;
  final frames = left.length;
  final dataLen = frames * channels * 2;
  final b = ByteData(44 + dataLen);
  void str(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  b.setUint32(4, 36 + dataLen, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, channels, Endian.little);
  b.setUint32(24, sampleRate, Endian.little);
  b.setUint32(28, sampleRate * channels * 2, Endian.little);
  b.setUint16(32, channels * 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  str(36, 'data');
  b.setUint32(40, dataLen, Endian.little);
  var o = 44;
  int q(double v) => (v.clamp(-1.0, 1.0) * 32767).round();
  for (var i = 0; i < frames; i++) {
    b.setInt16(o, q(left[i]), Endian.little);
    o += 2;
    if (right != null) {
      b.setInt16(o, q(right[i]), Endian.little);
      o += 2;
    }
  }
  return b.buffer.asUint8List();
}

/// Filtro biquad (fórmulas del "Audio EQ Cookbook" de R. Bristow-Johnson).
class Biquad {
  final double b0, b1, b2, a1, a2;
  double _x1 = 0, _x2 = 0, _y1 = 0, _y2 = 0;

  Biquad._(double b0, double b1, double b2, double a0, double a1, double a2)
      : b0 = b0 / a0,
        b1 = b1 / a0,
        b2 = b2 / a0,
        a1 = a1 / a0,
        a2 = a2 / a0;

  static ({double cosw, double alpha}) _p(double f, int sr, double q) {
    final w = 2 * math.pi * f / sr;
    return (cosw: math.cos(w), alpha: math.sin(w) / (2 * q));
  }

  factory Biquad.lowpass(double f, int sr, [double q = 0.7071]) {
    final p = _p(f, sr, q);
    return Biquad._((1 - p.cosw) / 2, 1 - p.cosw, (1 - p.cosw) / 2, 1 + p.alpha,
        -2 * p.cosw, 1 - p.alpha);
  }

  factory Biquad.highpass(double f, int sr, [double q = 0.7071]) {
    final p = _p(f, sr, q);
    return Biquad._((1 + p.cosw) / 2, -(1 + p.cosw), (1 + p.cosw) / 2,
        1 + p.alpha, -2 * p.cosw, 1 - p.alpha);
  }

  factory Biquad.bandpass(double f, int sr, [double q = 4]) {
    final p = _p(f, sr, q);
    return Biquad._(
        p.alpha, 0, -p.alpha, 1 + p.alpha, -2 * p.cosw, 1 - p.alpha);
  }

  /// Realce (o corte) de graves por debajo de [f], en [db] decibeles.
  factory Biquad.lowShelf(double f, int sr, double db) {
    final a = math.pow(10, db / 40).toDouble();
    final w = 2 * math.pi * f / sr;
    final cosw = math.cos(w);
    final alpha = math.sin(w) / 2 * math.sqrt2;
    final sa = 2 * math.sqrt(a) * alpha;
    return Biquad._(
      a * ((a + 1) - (a - 1) * cosw + sa),
      2 * a * ((a - 1) - (a + 1) * cosw),
      a * ((a + 1) - (a - 1) * cosw - sa),
      (a + 1) + (a - 1) * cosw + sa,
      -2 * ((a - 1) + (a + 1) * cosw),
      (a + 1) + (a - 1) * cosw - sa,
    );
  }

  factory Biquad.notch(double f, int sr, [double q = 3]) {
    final p = _p(f, sr, q);
    return Biquad._(1, -2 * p.cosw, 1, 1 + p.alpha, -2 * p.cosw, 1 - p.alpha);
  }

  double process(double x) {
    final y = b0 * x + b1 * _x1 + b2 * _x2 - a1 * _y1 - a2 * _y2;
    _x2 = _x1;
    _x1 = x;
    _y2 = _y1;
    _y1 = y;
    return y;
  }

  /// Aplica el filtro sobre una copia.
  Float32List apply(Float32List x) {
    final out = Float32List(x.length);
    for (var i = 0; i < x.length; i++) {
      out[i] = process(x[i]);
    }
    return out;
  }
}

Float32List applyChain(Float32List x, List<Biquad> chain) {
  var y = x;
  for (final f in chain) {
    y = f.apply(y);
  }
  return y;
}

/// Toma una muestra de cada [factor] (filtrar antes para evitar aliasing).
Float32List pick(Float32List x, int factor) {
  final out = Float32List(x.length ~/ factor);
  for (var i = 0; i < out.length; i++) {
    out[i] = x[i * factor];
  }
  return out;
}

/// Remuestreo lineal sencillo (para previsualización).
Float32List resampleLinear(Float32List x, int from, int to) {
  if (from == to) return Float32List.fromList(x);
  final n = (x.length * to / from).floor();
  final out = Float32List(n);
  final r = from / to;
  for (var i = 0; i < n; i++) {
    final p = i * r;
    final j = p.floor();
    final f = p - j;
    final a = j < x.length ? x[j] : 0.0;
    final b = j + 1 < x.length ? x[j + 1] : a;
    out[i] = a + (b - a) * f;
  }
  return out;
}

double peakAbs(Float32List x) {
  var p = 0.0;
  for (final v in x) {
    final a = v.abs();
    if (a > p) p = a;
  }
  return p;
}

/// Normaliza a [target] de pico. Devuelve la misma lista modificada.
Float32List normalize(Float32List x, [double target = 0.9]) {
  final p = peakAbs(x);
  if (p < 1e-6) return x;
  final g = target / p;
  for (var i = 0; i < x.length; i++) {
    x[i] *= g;
  }
  return x;
}

double rmsOf(Float32List x, int start, int end) {
  start = start.clamp(0, x.length);
  end = end.clamp(start, x.length);
  if (end <= start) return 0;
  var s = 0.0;
  for (var i = start; i < end; i++) {
    s += x[i] * x[i];
  }
  return math.sqrt(s / (end - start));
}

double lerp(double a, double b, double t) => a + (b - a) * t;

double median(List<double> v) {
  if (v.isEmpty) return double.nan;
  final s = List<double>.from(v)..sort();
  final m = s.length ~/ 2;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

double percentile(List<double> v, double p) {
  if (v.isEmpty) return 0;
  final s = List<double>.from(v)..sort();
  final i = ((s.length - 1) * p).round().clamp(0, s.length - 1);
  return s[i];
}

double hzToMidi(double hz) => 69 + 12 * math.log(hz / 440) / math.ln2;
double midiToHz(double m) => 440 * math.pow(2, (m - 69) / 12).toDouble();
