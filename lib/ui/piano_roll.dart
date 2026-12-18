import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/autotune.dart';
import '../core/models.dart';
import '../state/editor_state.dart';

const _names = ['Do', 'Do#', 'Re', 'Mi♭', 'Mi', 'Fa', 'Fa#', 'Sol', 'La♭', 'La', 'Si♭', 'Si'];
String noteName(int midi) => '${_names[midi % 12]}${midi ~/ 12 - 1}';

/// Editor de notas estilo Melodyne: burbujas con la curva de afinación.
///
/// Arrastrar desplaza la vista. Tocar selecciona. Mantener presionado y
/// arrastrar mueve la nota. Doble toque: activa una nota fantasma o agrega
/// una nota en un espacio vacío.
class PianoRoll extends StatefulWidget {
  final EditorState state;
  final double playhead; // s (NaN = oculto)
  final ValueChanged<double>? onTapTime;

  const PianoRoll({
    super.key,
    required this.state,
    this.playhead = double.nan,
    this.onTapTime,
  });

  @override
  State<PianoRoll> createState() => _PianoRollState();
}

class _PianoRollState extends State<PianoRoll> {
  static const rowH = 18.0;
  static const gutter = 44.0;
  double pxPerSec = 120;
  final _h = ScrollController();
  final _v = ScrollController();
  bool _centered = false;

  Note? _dragNote;
  Offset _dragStartLocal = Offset.zero;
  double _dragStartTime = 0;
  double _dragStartPitch = 0;

  EditorState get s => widget.state;

  @override
  void didUpdateWidget(covariant PianoRoll old) {
    super.didUpdateWidget(old);
    // La vista sigue a la línea de reproducción.
    final t = widget.playhead;
    if (t.isNaN || !_h.hasClients) return;
    final x = gutter + t * pxPerSec;
    final pos = _h.position;
    if (x < pos.pixels + gutter || x > pos.pixels + pos.viewportDimension - 60) {
      _h.jumpTo((x - pos.viewportDimension * 0.25)
          .clamp(0.0, pos.maxScrollExtent));
    }
  }

  ({int low, int high}) _range() {
    var lo = 200.0, hi = -200.0;
    final c = s.correction;
    for (final n in s.notes) {
      final p = c.pitchOf(n);
      lo = math.min(lo, p);
      hi = math.max(hi, p);
    }
    if (lo > hi) {
      lo = 55;
      hi = 72;
    }
    return (low: (lo - 6).floor().clamp(0, 120), high: (hi + 6).ceil().clamp(12, 127));
  }

  double _duration() {
    var end = s.res.audio.duration;
    for (final n in s.notes) {
      end = math.max(end, s.correction.endOf(n));
    }
    return end + 1;
  }

  Note? _hit(Offset p, ({int low, int high}) r) {
    final c = s.correction;
    Note? best;
    for (final n in s.notes.reversed) {
      final x0 = gutter + c.startOf(n) * pxPerSec;
      final x1 = gutter + c.endOf(n) * pxPerSec;
      final y = (r.high - c.pitchOf(n)) * rowH + rowH / 2;
      if (p.dx >= x0 - 6 && p.dx <= x1 + 6 && (p.dy - y).abs() <= rowH * 0.9) {
        if (best == null || (!n.ghost && best.ghost)) best = n;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final r = _range();
      final width = gutter + _duration() * pxPerSec;
      final height = (r.high - r.low + 1) * rowH + 40;
      if (!_centered && s.notes.isNotEmpty) {
        _centered = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_v.hasClients) return;
          final c = s.correction;
          final avg = s.realNotes.isEmpty
              ? (r.low + r.high) / 2
              : s.realNotes.map(c.pitchOf).reduce((a, b) => a + b) /
                  s.realNotes.length;
          final y = (r.high - avg) * rowH - box.maxHeight / 2;
          _v.jumpTo(y.clamp(0, _v.position.maxScrollExtent));
        });
      }
      return Stack(children: [
        SingleChildScrollView(
          controller: _h,
          scrollDirection: Axis.horizontal,
          child: SingleChildScrollView(
            controller: _v,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                final n = _hit(d.localPosition, r);
                s.select(n?.id);
                widget.onTapTime?.call((d.localPosition.dx - gutter) / pxPerSec);
              },
              onDoubleTapDown: (d) {
                final n = _hit(d.localPosition, r);
                if (n != null && n.ghost) {
                  s.activateGhost(n.id);
                } else if (n == null) {
                  final t = (d.localPosition.dx - gutter) / pxPerSec;
                  final p = r.high - (d.localPosition.dy - rowH / 2) / rowH;
                  if (t >= 0) s.addNote(t, p);
                }
              },
              onDoubleTap: () {},
              onLongPressStart: (d) {
                final n = _hit(d.localPosition, r);
                if (n == null) return;
                s.select(n.id);
                s.beginDrag();
                _dragNote = n;
                _dragStartLocal = d.localPosition;
                _dragStartTime = n.start;
                _dragStartPitch = s.correction.pitchOf(n) - s.transpose;
              },
              onLongPressMoveUpdate: (d) {
                final n = _dragNote;
                if (n == null) return;
                final dx = d.localPosition.dx - _dragStartLocal.dx;
                final dy = d.localPosition.dy - _dragStartLocal.dy;
                s.dragTo(n, math.max(0, _dragStartTime + dx / pxPerSec),
                    _dragStartPitch - dy / rowH);
              },
              onLongPressEnd: (_) {
                if (_dragNote != null) s.endDrag();
                _dragNote = null;
              },
              child: CustomPaint(
                size: Size(math.max(width, box.maxWidth), height),
                painter: _RollPainter(
                  state: s,
                  low: r.low,
                  high: r.high,
                  pxPerSec: pxPerSec,
                  playhead: widget.playhead,
                  scheme: Theme.of(context).colorScheme,
                ),
              ),
            ),
          ),
        ),
        Positioned(
          right: 8,
          bottom: 8,
          child: Column(children: [
            _zoomBtn(Icons.zoom_in, () => setState(() => pxPerSec = math.min(600, pxPerSec * 1.4))),
            const SizedBox(height: 6),
            _zoomBtn(Icons.zoom_out, () => setState(() => pxPerSec = math.max(30, pxPerSec / 1.4))),
          ]),
        ),
      ]);
    });
  }

  Widget _zoomBtn(IconData icon, VoidCallback onTap) => Material(
        color: Colors.black54,
        shape: const CircleBorder(),
        child: IconButton(icon: Icon(icon, size: 20), onPressed: onTap),
      );
}

class _RollPainter extends CustomPainter {
  final EditorState state;
  final int low, high;
  final double pxPerSec;
  final double playhead;
  final ColorScheme scheme;

  _RollPainter({
    required this.state,
    required this.low,
    required this.high,
    required this.pxPerSec,
    required this.playhead,
    required this.scheme,
  });

  static const rowH = _PianoRollState.rowH;
  static const gutter = _PianoRollState.gutter;

  double x(double t) => gutter + t * pxPerSec;
  double y(double p) => (high - p) * rowH + rowH / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final c = state.correction;
    final key = state.key;
    final rows = high - low + 1;
    final gridH = rows * rowH;

    // Filas: teclas negras más oscuras, notas de la escala resaltadas.
    for (var m = low; m <= high; m++) {
      final top = (high - m) * rowH;
      final pc = m % 12;
      final black = const [1, 3, 6, 8, 10].contains(pc);
      var color = black ? const Color(0xFF15181E) : const Color(0xFF1C2029);
      if (inScale(m, key)) color = Color.alphaBlend(scheme.primary.withValues(alpha: 0.07), color);
      canvas.drawRect(Rect.fromLTWH(0, top, size.width, rowH), Paint()..color = color);
      if (pc == 0) {
        canvas.drawLine(Offset(0, top + rowH), Offset(size.width, top + rowH),
            Paint()..color = Colors.white24);
      }
    }

    // Compases y tiempos.
    final beat = 60 / c.bpm;
    if (beat > 0.05) {
      final firstBeat = c.t0 - (c.t0 / beat).floor() * beat;
      var k = -((c.t0 - firstBeat) / beat).round();
      for (var t = firstBeat; t < size.width / pxPerSec; t += beat, k++) {
        final bar = k % c.beatsPerBar == 0;
        canvas.drawLine(
          Offset(x(t), 0),
          Offset(x(t), gridH),
          Paint()
            ..color = bar ? Colors.white30 : Colors.white10
            ..strokeWidth = bar ? 1.2 : 1,
        );
      }
    }

    // Energía de la grabación (abajo).
    final tr = state.res.track;
    final envPath = Path()..moveTo(x(0), gridH + 38);
    for (var i = 0; i < tr.length; i += 2) {
      final v = math.min(1.0, tr.rms[i] * 4);
      envPath.lineTo(x(tr.timeOf(i)), gridH + 38 - v * 34);
    }
    envPath.lineTo(x(tr.timeOf(math.max(0, tr.length - 1))), gridH + 38);
    canvas.drawPath(envPath, Paint()..color = Colors.white24);

    // Notas.
    for (final n in state.notes) {
      final s = c.startOf(n), e = c.endOf(n);
      final p = c.pitchOf(n);
      final thick = 8 + n.velocity / 127 * 10;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTRB(x(s), y(p) - thick / 2, math.max(x(e), x(s) + 4), y(p) + thick / 2),
        Radius.circular(thick / 2),
      );
      final selected = n.id == state.selectedId;
      Color fill;
      if (n.ghost) {
        fill = Colors.white.withValues(alpha: 0.08);
      } else if (n.manual) {
        fill = const Color(0xFF9C7CF4);
      } else if (c.wasCorrected(n)) {
        fill = const Color(0xFFF2B33D);
      } else {
        fill = const Color(0xFF3CC8B4);
      }
      canvas.drawRRect(rect, Paint()..color = n.ghost ? fill : fill.withValues(alpha: 0.85));
      if (n.ghost) {
        canvas.drawRRect(
            rect,
            Paint()
              ..style = PaintingStyle.stroke
              ..color = Colors.white38
              ..strokeWidth = 1);
      }
      if (selected) {
        canvas.drawRRect(
            rect.inflate(2),
            Paint()
              ..style = PaintingStyle.stroke
              ..color = Colors.white
              ..strokeWidth = 2);
      }

      // Curva de afinación dentro de la burbuja.
      if (n.curve.isNotEmpty && !n.ghost) {
        final path = Path();
        var started = false;
        for (var t = s; t <= e; t += 0.01) {
          final v = c.curveAt(n, t - (s - n.start));
          if (v.isNaN) {
            started = false;
            continue;
          }
          final pt = Offset(x(t), y(v));
          if (!started) {
            path.moveTo(pt.dx, pt.dy);
            started = true;
          } else {
            path.lineTo(pt.dx, pt.dy);
          }
        }
        canvas.drawPath(
            path,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4
              ..color = Colors.black.withValues(alpha: 0.6));
      }

      if (n.pinned && !n.ghost) {
        canvas.drawCircle(Offset(x(s) + 5, y(p) - thick / 2 - 3), 3,
            Paint()..color = Colors.white);
      }
    }

    // Línea de reproducción.
    if (!playhead.isNaN) {
      canvas.drawLine(Offset(x(playhead), 0), Offset(x(playhead), gridH + 40),
          Paint()
            ..color = scheme.secondary
            ..strokeWidth = 2);
    }

    // Columna de nombres de nota.
    canvas.drawRect(Rect.fromLTWH(0, 0, gutter, gridH),
        Paint()..color = const Color(0xFF0F1115));
    for (var m = low; m <= high; m++) {
      final pc = m % 12;
      final isC = pc == 0;
      final tp = TextPainter(
        text: TextSpan(
          text: isC ? noteName(m) : _names[pc],
          style: TextStyle(
            fontSize: 10,
            color: inScale(m, key) ? Colors.white : Colors.white38,
            fontWeight: isC ? FontWeight.bold : FontWeight.normal,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: gutter - 4);
      tp.paint(canvas, Offset(4, (high - m) * rowH + (rowH - tp.height) / 2));
    }
  }

  @override
  bool shouldRepaint(covariant _RollPainter old) => true;
}
