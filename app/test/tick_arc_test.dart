import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/core/tick.dart';
import 'package:novrin_talk/ui/theme/talk_theme.dart';
import 'package:novrin_talk/ui/theme/tick_arc.dart';

import 'support/look.dart';

void main() {
  /// The painted arc, at ten times the 28 by 14 grid it was drawn on.
  Future<Pixels> paint(WidgetTester tester, Tick tick) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      themed(
        RepaintBoundary(key: key, child: TickArc(tick, width: 280)),
        reduceMotion: true,
      ),
    );
    await tester.pumpAndSettle();
    return Pixels.of(tester, find.byKey(key));
  }

  final t = TalkTokens.of(TalkStyle.navyTeal, Brightness.dark);

  Matcher near(Color wanted) => predicate<Color>(
    (c) =>
        c.a > .98 &&
        (c.r - wanted.r).abs() < .02 &&
        (c.g - wanted.g).abs() < .02 &&
        (c.b - wanted.b).abs() < .02,
    'is about $wanted',
  );

  testWidgets('every state starts at your dot', (tester) async {
    for (final tick in Tick.values) {
      final pixels = await paint(tester, tick);
      expect(pixels.at(45, 113), near(TickArc.colorOf(t, tick)));
    }
  });

  testWidgets('sending is dotted all the way across', (tester) async {
    final pixels = await paint(tester, Tick.sending);
    // Walk along the curve and count the dots.
    var dots = 0;
    var inside = false;
    for (var i = 150; i <= 1000; i++) {
      final s = i / 1000;
      double curve(double a, double b, double c, double d) =>
          a * pow(1 - s, 3) +
          3 * b * s * pow(1 - s, 2) +
          3 * c * s * s * (1 - s) +
          d * pow(s, 3);
      final on =
          pixels.alpha(
            curve(4.5, 7.5, 20.5, 23.5) * 10,
            curve(11.5, 1.5, 1.5, 11.5) * 10,
          ) >
          .5;
      if (on && !inside) dots++;
      inside = on;
    }
    expect(dots, inInclusiveRange(4, 6));
  });

  testWidgets('sent stops halfway', (tester) async {
    final pixels = await paint(tester, Tick.sent);
    expect(pixels.at(140, 40), near(TickArc.colorOf(t, Tick.sent)));
    for (var x = 170.0; x < 280; x += 5) {
      for (var y = 0.0; y < 140; y += 5) {
        expect(pixels.alpha(x, y), 0, reason: 'at $x, $y');
      }
    }
  });

  testWidgets('delivered ends in a hollow ring', (tester) async {
    final pixels = await paint(tester, Tick.delivered);
    expect(pixels.alpha(235, 113), 0, reason: 'the middle');
    expect(pixels.alpha(262, 113), 1, reason: 'the ring');
  });

  testWidgets('read ends in a lit dot with a ring around it', (tester) async {
    final pixels = await paint(tester, Tick.read);
    expect(pixels.at(230, 96), near(t.accentText));
    expect(pixels.alpha(230 - 38, 96), 0, reason: 'between dot and ring');
    expect(pixels.alpha(230 - 51, 96), 1, reason: 'the ring');
  });

  testWidgets('failed breaks off and ends in a cross', (tester) async {
    final pixels = await paint(tester, Tick.failed);
    expect(pixels.alpha(137, 45), 0, reason: 'the gap');
    expect(pixels.at(200, 85), near(t.dangerText));
    expect(pixels.alpha(175, 60), 1, reason: 'top left arm');
    expect(pixels.alpha(225, 60), 1, reason: 'top right arm');
    expect(pixels.alpha(200, 60), 0, reason: 'between the arms');
  });

  testWidgets('says its state', (tester) async {
    final semantics = tester.ensureSemantics();
    for (final tick in Tick.values) {
      await tester.pumpWidget(themed(TickArc(tick), reduceMotion: true));
      expect(
        tester.getSemantics(find.byType(TickArc)),
        isSemantics(label: tick.label, isImage: true),
      );
    }
    semantics.dispose();
  });

  testWidgets('the states differ at the size of a chat row', (tester) async {
    for (final scale in [1.0, 2.0]) {
      final painted = <Tick, List<int>>{};
      for (final tick in Tick.values) {
        final key = GlobalKey();
        await tester.pumpWidget(
          themed(
            RepaintBoundary(key: key, child: TickArc(tick, width: 26)),
            reduceMotion: true,
            textScale: scale,
          ),
        );
        await tester.pumpAndSettle();
        // It grows with the text it stands beside.
        expect(
          tester.getSize(find.byType(TickArc)),
          Size(26 * scale, 13 * scale),
        );
        painted[tick] = (await Pixels.of(tester, find.byKey(key))).bytes;
      }
      for (final a in Tick.values) {
        for (final b in Tick.values.skip(a.index + 1)) {
          // By how much each pixel's coverage differs, so colour alone does
          // not count.
          var differing = 0;
          for (var i = 3; i < painted[a]!.length; i += 4) {
            if ((painted[a]![i] - painted[b]![i]).abs() > 90) differing++;
          }
          expect(
            differing,
            greaterThanOrEqualTo(12 * scale),
            reason: '${a.name} and ${b.name} at $scale',
          );
        }
      }
    }
  });

  test('every colour stands out from the sky', () {
    for (final style in TalkStyle.values) {
      for (final brightness in Brightness.values) {
        final t = TalkTokens.of(style, brightness);
        for (final tick in Tick.values) {
          for (final sky in [t.sky0, t.sky1, t.sky2]) {
            final a = TickArc.colorOf(t, tick).computeLuminance() + .05;
            final b = sky.computeLuminance() + .05;
            expect(
              max(a, b) / min(a, b),
              greaterThanOrEqualTo(4.5),
              reason: '$style $brightness $tick',
            );
          }
        }
      }
    }
  });

  testWidgets('the dots travel for a while, then rest', (tester) async {
    await tester.pumpWidget(themed(const TickArc(Tick.sending)));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pump(const Duration(seconds: 15));
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(themed(const TickArc(Tick.sent)));
    await tester.pumpAndSettle();
    await tester.pumpWidget(themed(const TickArc(Tick.sending)));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.hasRunningAnimations, isTrue, reason: 'sent again');

    await tester.pumpWidget(themed(const TickArc(Tick.sent)));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.hasRunningAnimations, isFalse, reason: 'has arrived');
  });

  testWidgets('the dots hold still with reduced motion', (tester) async {
    await tester.pumpWidget(
      themed(const TickArc(Tick.sending), reduceMotion: true),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(tester.hasRunningAnimations, isFalse);
  });
}
