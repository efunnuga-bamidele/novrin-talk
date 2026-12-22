import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/ui/debug/look_gallery.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/talk_app.dart';

void main() {
  /// The real app, opened at the gallery.
  Future<void> open(WidgetTester tester, Size size, {double scale = 1}) async {
    SharedPreferences.setMockInitialValues({});
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(await talkApp());
    await tester.pump();
    await tester.ensureVisible(find.text('See the look'));
    await tester.tap(find.text('See the look'));
    await tester.pumpAndSettle();
  }

  testWidgets('chat list, chat and info work on a phone', (tester) async {
    await open(tester, const Size(400, 860));
    await tester.tap(find.text('Marlow family'));
    await tester.pumpAndSettle();
    expect(find.text(LookGallery.sampleMessage).hitTestable(), findsOneWidget);
    await tester.tap(find.text('5 people, 3 here now'));
    await tester.pumpAndSettle();
    expect(find.text('About this chat').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text(LookGallery.sampleMessage).hitTestable(), findsOneWidget);
  });

  testWidgets('nothing overflows with text twice the size', (tester) async {
    for (final size in const [
      Size(360, 740),
      Size(600, 900),
      Size(1100, 800),
    ]) {
      await open(tester, size, scale: 2);
      expect(tester.takeException(), isNull, reason: 'list at $size');

      /// Takes every scrollable on screen to its end, a page at a time so
      /// that everything in it gets built.
      Future<void> scrollThrough(String screen) async {
        final found = find.byType(Scrollable).evaluate().length;
        expect(found, isPositive, reason: '$screen at $size');
        for (var i = 0; i < found; i++) {
          final position = tester
              .state<ScrollableState>(find.byType(Scrollable).at(i))
              .position;
          while (position.pixels < position.maxScrollExtent) {
            position.jumpTo(
              min(
                position.pixels + position.viewportDimension / 2,
                position.maxScrollExtent,
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: '$screen at $size');
          }
        }
      }

      await scrollThrough('list');
      // The hero scrolled away with the list; go back to it.
      for (final list in tester.stateList<ScrollableState>(
        find.byType(Scrollable),
      )) {
        list.position.jumpTo(0);
      }
      await tester.pumpAndSettle();

      final hero = find.text('Marlow family').hitTestable().first;
      await tester.tap(hero);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'chat at $size');
      await scrollThrough('chat');
      if (find.text('About this chat').hitTestable().evaluate().isEmpty) {
        await tester.tap(find.text('5 people, 3 here now').hitTestable());
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull, reason: 'info at $size');
      await scrollThrough('info');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('avatar stacks say who is in them', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester, const Size(400, 860));
    expect(
      find.bySemanticsLabel(RegExp('Nana, Tobias, Juno, Wren')),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('comes to rest', (tester) async {
    await open(tester, const Size(1200, 800));
    await tester.tap(find.text('Marlow family'));
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
