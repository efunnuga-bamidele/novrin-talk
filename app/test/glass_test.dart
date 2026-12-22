import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/ui/theme/glass.dart';
import 'package:novrin_talk/ui/theme/talk_theme.dart';

import 'support/look.dart';

void main() {
  testWidgets('only bars blur, however long the list is', (tester) async {
    await tester.pumpWidget(
      themed(
        TalkBackdrop(
          child: SingleChildScrollView(
            child: Column(
              children: [
                const GlassBar(child: Text('Header')),
                for (var i = 0; i < 40; i++) ...[
                  GlassCard(child: Text('Row $i')),
                  MessageBubble.mine(child: Text('Mine $i')),
                  MessageBubble.theirs(
                    senderId: '@$i:talk.example.org',
                    senderName: 'Someone',
                    child: Text('Theirs $i'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.byType(GlassCard), findsNWidgets(40));
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('a shadow does not darken the glass it belongs to', (
    tester,
  ) async {
    final key = GlobalKey();
    debugDisableShadows = false;
    await tester.pumpWidget(
      themed(
        RepaintBoundary(
          key: key,
          child: const Padding(
            padding: EdgeInsets.all(40),
            child: DecoratedBox(
              decoration: SurfaceDecoration(
                borderRadius: BorderRadius.all(Radius.circular(20)),
                shadows: [BoxShadow(color: Colors.black, blurRadius: 20)],
              ),
              child: SizedBox(width: 100, height: 100),
            ),
          ),
        ),
      ),
    );

    final pixels = await Pixels.of(tester, find.byKey(key));
    debugDisableShadows = true;
    expect(pixels.alpha(90, 90), 0, reason: 'inside');
    expect(pixels.alpha(46, 90), 0, reason: 'just inside the edge');
    expect(pixels.alpha(36, 90), greaterThan(.1), reason: 'outside');
  });

  group('bubble', () {
    SurfaceDecoration surface(WidgetTester tester) =>
        tester
                .widget<DecoratedBox>(
                  find.descendant(
                    of: find.byType(MessageBubble),
                    matching: find.byType(DecoratedBox),
                  ),
                )
                .decoration
            as SurfaceDecoration;

    testWidgets('theirs is opaque and names the sender in their colour', (
      tester,
    ) async {
      await tester.pumpWidget(
        themed(
          MessageBubble.theirs(
            senderId: '@juno:talk.example.org',
            senderName: 'Juno',
            child: const Text('Hello'),
          ),
        ),
      );

      final t = TalkTokens.of(TalkStyle.navyTeal, Brightness.dark);
      expect(surface(tester).gradient!.colors.every((c) => c.a == 1), isTrue);
      expect(
        tester.widget<Text>(find.text('Juno')).style!.color,
        t.nameColor('@juno:talk.example.org'),
      );
    });

    testWidgets('screen readers hear who sent each one', (tester) async {
      final semantics = tester.ensureSemantics();
      String heard(Widget bubble) =>
          tester.getSemantics(find.text('Hello')).label;
      for (final (bubble, sender) in [
        (const MessageBubble.mine(child: Text('Hello')), 'You'),
        (
          const MessageBubble.theirs(
            senderId: '@juno:x',
            senderName: 'Juno',
            child: Text('Hello'),
          ),
          'Juno',
        ),
        (
          const MessageBubble.theirs(
            senderId: '@juno:x',
            senderName: 'Juno',
            showName: false,
            child: Text('Hello'),
          ),
          'Juno',
        ),
      ]) {
        await tester.pumpWidget(themed(bubble));
        expect(heard(bubble), '$sender\nHello');
      }
      expect(find.text('Juno'), findsNothing);
      semantics.dispose();
    });

    testWidgets('mine is the gradient with white text', (tester) async {
      await tester.pumpWidget(
        themed(const MessageBubble.mine(child: Text('Hello'))),
      );

      final t = TalkTokens.of(TalkStyle.navyTeal, Brightness.dark);
      expect(surface(tester).gradient, t.mineFill);
      expect(
        DefaultTextStyle.of(tester.element(find.text('Hello'))).style.color,
        Colors.white,
      );
    });
  });

  group('orb', () {
    testWidgets('is a named button that can be tapped or switched off', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      var taps = 0;
      Widget orb(VoidCallback? onPressed) => themed(
        OrbButton(
          label: 'Send',
          onPressed: onPressed,
          child: const Icon(Icons.send),
        ),
        reduceMotion: true,
      );
      await tester.pumpWidget(orb(() => taps++));
      expect(
        tester.getSemantics(find.byType(OrbButton)),
        isSemantics(
          label: 'Send',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      await tester.tap(find.byType(OrbButton));
      expect(taps, 1);

      await tester.pumpWidget(orb(null));
      expect(
        tester.getSemantics(find.byType(OrbButton)),
        isSemantics(label: 'Send', isButton: true, isEnabled: false),
      );
      await tester.tap(find.byType(OrbButton));
      expect(taps, 1);
      semantics.dispose();
    });

    testWidgets('can switch itself off under the pointer', (tester) async {
      var sent = false;
      await tester.pumpWidget(
        themed(
          StatefulBuilder(
            builder: (context, setState) => OrbButton(
              label: 'Send',
              onPressed: sent ? null : () => setState(() => sent = true),
              child: const Text('Send'),
            ),
          ),
          reduceMotion: true,
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      double scale() =>
          tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;

      await mouse.moveTo(tester.getCenter(find.byType(OrbButton)));
      await tester.pump();
      expect(scale(), 1.05);
      await mouse.down(tester.getCenter(find.byType(OrbButton)));
      await tester.pump(const Duration(milliseconds: 200));
      expect(scale(), .94);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(sent, isTrue);
      expect(scale(), 1);
    });

    testWidgets('keeps its size with large text', (tester) async {
      await tester.pumpWidget(
        themed(
          OrbButton(
            label: 'New chat',
            onPressed: () {},
            child: const Text('New\nchat'),
          ),
          reduceMotion: true,
          textScale: 2,
        ),
      );
      expect(tester.getSize(find.byType(OrbButton)), const Size(84, 84));
      expect(tester.takeException(), isNull);
    });

    Widget breathing({bool still = false, bool enabled = true}) => themed(
      OrbButton(
        label: 'New chat',
        onPressed: enabled ? () {} : null,
        child: const Text('N'),
      ),
      reduceMotion: still,
    );

    testWidgets('breathes for a moment, then rests', (tester) async {
      await tester.pumpWidget(breathing());
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isTrue);

      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // A rebuild is not a new appearance. (The theme animates for .2 s.)
      await tester.pumpWidget(breathing());
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);

      // Being switched on again is.
      await tester.pumpWidget(breathing(enabled: false));
      await tester.pumpAndSettle();
      await tester.pumpWidget(breathing());
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isTrue);
    });

    testWidgets('holds still with reduced motion', (tester) async {
      Duration press() =>
          tester.widget<AnimatedScale>(find.byType(AnimatedScale)).duration;

      await tester.pumpWidget(breathing());
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isTrue);
      expect(press(), TalkMotion.press);

      await tester.pumpWidget(breathing(still: true));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.hasRunningAnimations, isFalse);
      expect(press(), Duration.zero);
    });
  });

  group('avatar', () {
    test('initials', () {
      expect(TalkAvatar.initials('Nana Ife'), 'NI');
      expect(TalkAvatar.initials('  juno '), 'J');
      expect(TalkAvatar.initials('Ada Mary Marlow'), 'AM');
      expect(TalkAvatar.initials('👩‍🚀 Wren'), '👩‍🚀W');
      expect(TalkAvatar.initials(' '), '?');
    });

    testWidgets('says who is here now, and nothing otherwise', (tester) async {
      final semantics = tester.ensureSemantics();
      Widget avatar({required bool online}) =>
          themed(TalkAvatar(userId: '@n:x', name: 'Nana Ife', online: online));
      await tester.pumpWidget(avatar(online: true));
      expect(find.bySemanticsLabel('Here now'), findsOneWidget);
      await tester.pumpWidget(avatar(online: false));
      expect(find.bySemanticsLabel('Here now'), findsNothing);
      expect(find.bySemanticsLabel('NI'), findsNothing);
      semantics.dispose();
    });
  });
}
