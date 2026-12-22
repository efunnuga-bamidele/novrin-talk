import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// The app's shield. Decoration only: its name is always written next to it.
class TalkEmblem extends StatelessWidget {
  const TalkEmblem({super.key, this.size = 104});

  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _EmblemPainter(context.talk),
  );
}

/// Drawn on a square of 120 by 120.
class _EmblemPainter extends CustomPainter {
  _EmblemPainter(this.t);

  final TalkTokens t;

  static final _shield = Path()
    ..moveTo(60, 9)
    ..cubicTo(74, 19, 89, 23, 104, 24)
    ..lineTo(104, 58)
    ..cubicTo(104, 85, 86, 103, 60, 113)
    ..cubicTo(34, 103, 16, 85, 16, 58)
    ..lineTo(16, 24)
    ..cubicTo(31, 23, 46, 19, 60, 9)
    ..close();

  static final _petal = Path()
    ..moveTo(56, 87)
    ..cubicTo(40, 77, 30, 65, 30, 51.5)
    ..cubicTo(30, 42, 36.5, 36, 44, 36)
    ..cubicTo(51.5, 36, 56, 41.5, 56, 49.5)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    const box = Rect.fromLTWH(0, 0, 120, 120);
    const gloss = Rect.fromLTRB(-18, -15, 110, 51);
    final petals = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.white, Color(0xFFD4E0FF)],
      ).createShader(const Rect.fromLTRB(30, 34, 90, 88));
    canvas
      ..save()
      ..scale(size.width / 120)
      ..drawPath(
        _shield.shift(const Offset(0, 5)),
        Paint()
          ..color = t.halo1.withValues(alpha: .5)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 11),
      )
      ..drawPath(
        _shield,
        Paint()
          ..shader = LinearGradient(
            begin: const Alignment(-.7, -1),
            end: const Alignment(.7, 1),
            colors: [t.emblem0, t.emblem1, t.emblem2],
            stops: const [0, .48, 1],
          ).createShader(box),
      )
      ..save()
      ..clipPath(_shield)
      ..drawOval(
        gloss,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xC7FFFFFF), Color(0x00FFFFFF)],
          ).createShader(gloss),
      )
      ..restore()
      ..drawPath(
        _shield,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = const Color(0x59FFFFFF),
      )
      ..drawPath(_petal, petals)
      ..translate(120, 0)
      ..scale(-1, 1)
      ..drawPath(_petal, petals..color = const Color(0xB8000000))
      ..restore();
  }

  @override
  bool shouldRepaint(_EmblemPainter old) => old.t != t;
}
