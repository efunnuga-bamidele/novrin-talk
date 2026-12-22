import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/settings.dart';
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
    return MaterialApp(
      title: 'Novrin Talk',
      theme: talkTheme(
        settings.style,
        Brightness.light,
        reduceMotion: settings.reduceMotion,
      ),
      darkTheme: talkTheme(
        settings.style,
        Brightness.dark,
        reduceMotion: settings.reduceMotion,
      ),
      themeAnimationDuration: settings.reduceMotion
          ? Duration.zero
          : kThemeAnimationDuration,
      themeMode: settings.themeMode,
      // One switch for the whole app: widgets only ask MediaQuery, through
      // TalkMotion, and never need to know about the setting.
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            disableAnimations: media.disableAnimations || settings.reduceMotion,
          ),
          child: child!,
        );
      },
      // Sample screens for judging the look, as in `flutter run --route=/look`.
      // kDebugMode is constant, so release builds drop the whole gallery.
      routes: {if (kDebugMode) '/look': (_) => const LookGallery()},
      home: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Novrin Talk'),
              if (kDebugMode)
                Builder(
                  builder: (context) => TextButton(
                    onPressed: () => Navigator.pushNamed(context, '/look'),
                    child: const Text('See the look'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
