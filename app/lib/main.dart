import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/settings.dart';
import 'ui/boot_gate.dart';
import 'ui/debug/look_gallery.dart';
import 'ui/theme/talk_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  runApp(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: const TalkApp(),
    ),
  );
}

class TalkApp extends ConsumerWidget {
  const TalkApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    // The system's setting counts too. Asked here, above the app, because the
    // theme decides about pages and ripples.
    final reduceMotion =
        settings.reduceMotion ||
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context);
    return MaterialApp(
      title: 'Novrin Talk',
      theme: talkTheme(
        settings.style,
        Brightness.light,
        reduceMotion: reduceMotion,
      ),
      darkTheme: talkTheme(
        settings.style,
        Brightness.dark,
        reduceMotion: reduceMotion,
      ),
      themeAnimationDuration: reduceMotion
          ? Duration.zero
          : kThemeAnimationDuration,
      themeMode: settings.themeMode,
      // One switch for the whole app: widgets only ask MediaQuery, through
      // TalkMotion, and never need to know about the setting.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      // Sample screens for judging the look, as in `flutter run --route=/look`.
      // kDebugMode is constant, so release builds drop the whole gallery.
      routes: {if (kDebugMode) '/look': (_) => const LookGallery()},
      home: const BootGate(),
    );
  }
}
