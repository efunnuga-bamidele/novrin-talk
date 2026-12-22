import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/settings.dart';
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
      theme: talkTheme(settings.style, Brightness.light),
      darkTheme: talkTheme(settings.style, Brightness.dark),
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
      home: const Scaffold(body: Center(child: Text('Novrin Talk'))),
    );
  }
}
