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
      Future<void> scrollThrough(Finder within) async {
        for (var i = 0; i < 6; i++) {
          await tester.drag(within, const Offset(0, -400), warnIfMissed: false);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: 'at $size');
        }
      }

      final hero = find.text('Marlow family').hitTestable().first;
      await tester.tap(hero);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'chat at $size');
      if (find.text('About this chat').hitTestable().evaluate().isEmpty) {
        await tester.tap(find.text('5 people, 3 here now').hitTestable());
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull, reason: 'info at $size');
      await scrollThrough(find.byType(ListView).hitTestable().last);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('comes to rest', (tester) async {
    await open(tester, const Size(1200, 800));
    await tester.tap(find.text('Marlow family'));
    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
