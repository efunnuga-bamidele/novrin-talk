import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/core/settings.dart';
import 'package:novrin_talk/ui/theme/talk_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/talk_app.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// A new container over freshly read preferences, as after a restart.
  Future<ProviderContainer> start() async {
    SharedPreferences.resetStatic();
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('starts navy, following the system, with motion', () async {
    final settings = (await start()).read(settingsProvider);
    expect(settings.style, TalkStyle.navyTeal);
    expect(settings.themeMode, ThemeMode.system);
    expect(settings.reduceMotion, isFalse);
  });

  test('settings survive a restart', () async {
    final notifier = (await start()).read(settingsProvider.notifier);
    await notifier.setStyle(TalkStyle.ember);
    await notifier.setThemeMode(ThemeMode.light);
    await notifier.setReduceMotion(true);

    final settings = (await start()).read(settingsProvider);
    expect(settings.style, TalkStyle.ember);
    expect(settings.themeMode, ThemeMode.light);
    expect(settings.reduceMotion, isTrue);
  });

  test('an unknown stored name falls back to the default', () async {
    SharedPreferences.setMockInitialValues({'look.style': 'plaid'});
    final settings = (await start()).read(settingsProvider);
    expect(settings.style, TalkStyle.navyTeal);
  });

  testWidgets('the app follows the system and the settings', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(await talkApp());
    BuildContext context() => tester.element(find.text('Novrin Talk'));
    expect(context().talk.brightness, Brightness.dark);
    expect(TalkMotion.reduced(context()), isFalse);

    final container = ProviderScope.containerOf(context());
    final notifier = container.read(settingsProvider.notifier);
    await notifier.setThemeMode(ThemeMode.light);
    await notifier.setStyle(TalkStyle.violetMagenta);
    await notifier.setReduceMotion(true);
    await tester.pumpAndSettle();
    expect(context().talk.brightness, Brightness.light);
    expect(context().talk.style, TalkStyle.violetMagenta);
    expect(TalkMotion.reduced(context()), isTrue);
  });

  testWidgets('the system can ask for less motion too', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(await talkApp());
    final context = tester.element(find.text('Novrin Talk'));
    expect(TalkMotion.reduced(context), isTrue);
  });
}
