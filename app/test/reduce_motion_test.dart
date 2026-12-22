import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/ui/debug/look_gallery.dart';
import 'package:novrin_talk/ui/theme/tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/look.dart';
import 'support/talk_app.dart';

void main() {
  testWidgets('in-app reduce motion stops theme fades, routes and ripples', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'look.reduceMotion': true});
    await tester.pumpWidget(await talkApp());
    await tester.pump();
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeAnimationDuration, Duration.zero);
    final theme = Theme.of(tester.element(find.text('Novrin Talk')));
    expect(theme.splashFactory, NoSplash.splashFactory);

    await tester.ensureVisible(find.text('See the look'));
    await tester.tap(find.text('See the look'));
    await tester.pump();
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.byType(LookGallery)))!;
    expect(route.animation!.isCompleted, isTrue);
  });

  testWidgets("the system's reduce motion stops the same", (tester) async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    for (final features in const [
      FakeAccessibilityFeatures(disableAnimations: true),
      // What Apple's systems set instead.
      FakeAccessibilityFeatures(reduceMotion: true),
    ]) {
      tester.platformDispatcher.accessibilityFeaturesTestValue = features;
      await tester.pumpWidget(await talkApp());
      await tester.pump();
      final context = tester.element(find.text('Novrin Talk'));
      expect(Theme.of(context).splashFactory, NoSplash.splashFactory);
      expect(TalkMotion.reduced(context), isTrue);

      Navigator.pushNamed(context, '/look');
      await tester.pump();
      await tester.pump();
      final route = ModalRoute.of(tester.element(find.byType(LookGallery)))!;
      expect(route.transitionDuration, Duration.zero);
      expect(route.animation!.isCompleted, isTrue);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('menus, dialogs and sheets open at once', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      themed(
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
        reduceMotion: true,
      ),
    );
    final style = TalkMotion.style(context);
    final opens = <String, void Function()>{
      'dialog': () => showDialog<void>(
        context: context,
        animationStyle: style,
        builder: (_) => const Text('open'),
      ),
      'sheet': () => showModalBottomSheet<void>(
        context: context,
        sheetAnimationStyle: style,
        builder: (_) => const Text('open'),
      ),
      'menu': () => showMenu<void>(
        context: context,
        popUpAnimationStyle: style,
        position: RelativeRect.fill,
        items: const [PopupMenuItem(child: Text('open'))],
      ),
    };
    for (final MapEntry(key: name, value: open) in opens.entries) {
      open();
      await tester.pump();
      await tester.pump();
      final route = ModalRoute.of(tester.element(find.text('open')))!;
      expect(route.animation!.isCompleted, isTrue, reason: name);
      Navigator.pop(context);
      await tester.pumpAndSettle();
    }
  });

  test('everything that opens over a page asks for reduced motion', () {
    final opener = RegExp(
      r'\b(showDialog|showAdaptiveDialog|showGeneralDialog|showMenu|'
      r'showModalBottomSheet|showBottomSheet|PopupMenuButton)(<.*?>)?\(',
    );
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      for (final match in opener.allMatches(source)) {
        var end = match.end;
        for (var depth = 1; depth > 0; end++) {
          if (source[end] == '(') depth++;
          if (source[end] == ')') depth--;
        }
        expect(
          source.substring(match.start, end),
          contains('TalkMotion.style('),
          reason: '${file.path}: ${match[0]}',
        );
      }
    }
  });
}
