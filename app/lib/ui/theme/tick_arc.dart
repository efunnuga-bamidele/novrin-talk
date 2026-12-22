import 'package:material_ui/material_ui.dart';

import '../../core/tick.dart';
import 'tokens.dart';

/// How far a message has got, drawn as an arc from you on the left to them on
/// the right.
///
/// It grows with the text size, because it always stands in a line of text.
class TickArc extends StatefulWidget {
  const TickArc(this.tick, {super.key, this.width = 28});

  final Tick tick;

  /// Before text scaling. The height is half of it.
  final double width;

  @visibleForTesting
  static Color colorOf(TalkTokens t, Tick tick) => switch (tick) {
    Tick.read => t.accentText,
    Tick.failed => t.dangerText,
    _ => Color.lerp(t.sky1, t.text, .84)!,
  };

  @override
  State<TickArc> createState() => _TickArcState();
}

class _TickArcState extends State<TickArc> with SingleTickerProviderStateMixin {
  late final _travel = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  var _travels = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTravel();
  }

  @override
  void didUpdateWidget(TickArc old) {
    super.didUpdateWidget(old);
    _syncTravel();
  }

  /// About ten seconds, then rest: without a connection a message can stay
  /// here for hours, and must not keep the app drawing frames.
  void _syncTravel() {
    final travels = widget.tick == Tick.sending && !TalkMotion.reduced(context);
    if (travels == _travels) return;
    _travels = travels;
    if (travels) {
      _travel.repeat(count: 9);
    } else {
      _travel.value = 0;
    }
  }

  @override
  void dispose() {
    _travel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // How much the small text beside it has grown.
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    return Semantics(
      image: true,
      label: widget.tick.label,
      child: CustomPaint(
        size: Size(widget.width, widget.width / 2) * scale,
        painter: _ArcPainter(
          widget.tick,
          TickArc.colorOf(context.talk, widget.tick),
          _travel,
        ),
      ),
    );
  }
}

/// Draws on the mockup's grid of 28 by 14.
class _ArcPainter extends CustomPainter {
  _ArcPainter(this.tick, this.color, this.travel) : super(repaint: travel);

  final Tick tick;
  final Color color;
  final Animation<double> travel;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 28);
    final fill = Paint()..color = color;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(const Offset(4.5, 11.3), 2.4, fill);

    switch (tick) {
      case Tick.sending:
        final arc = Path()
          ..moveTo(4.5, 11.5)
          ..cubicTo(7.5, 1.5, 20.5, 1.5, 23.5, 11.5);
        const dot = 1.2;
        const step = 5.0;
        final metric = arc.computeMetrics().single;
        // Two steps per round, so the end of one round is the start of the
        // next.
        final shift = travel.value * 2 * step % step;
        for (var at = shift - step; at < metric.length; at += step) {
          if (at + dot > 0) {
            canvas.drawPath(metric.extractPath(at, at + dot), line);
          }
        }
      case Tick.sent:
        canvas
          ..drawPath(
            Path()
              ..moveTo(4.5, 11.5)
              ..cubicTo(6, 6.5, 9.8, 4, 14, 4),
            line,
          )
          ..drawCircle(const Offset(14, 4), 2, fill);
      case Tick.delivered:
        canvas
          ..drawPath(
            Path()
              ..moveTo(4.5, 11.5)
              ..cubicTo(7.3, 2, 19.5, 1.3, 22.8, 8.6),
            line,
          )
          ..drawCircle(const Offset(23.5, 11.3), 2.7, line);
      case Tick.read:
        const end = Offset(23, 9.6);
        canvas
          ..drawPath(
            Path()
              ..moveTo(4.5, 11.3)
              ..cubicTo(7, 1.5, 17, .2, 21, 5.2),
            line,
          )
          ..drawCircle(end, 2.7, fill)
          ..drawCircle(end, 5.1, line..strokeWidth = 1.3);
      case Tick.failed:
        canvas.drawPath(
          Path()
            ..moveTo(4.5, 11.5)
            ..cubicTo(5.6, 7.8, 7.7, 5.4, 10.3, 4.4),
          line,
        );
        line.strokeWidth = 2;
        canvas
          ..drawLine(const Offset(17, 5.5), const Offset(23, 11.5), line)
          ..drawLine(const Offset(23, 5.5), const Offset(17, 11.5), line);
    }
  }

  @override
  bool shouldRepaint(_ArcPainter old) =>
      old.tick != tick || old.color != color || old.travel != travel;
}
