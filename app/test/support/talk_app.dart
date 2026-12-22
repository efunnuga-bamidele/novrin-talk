import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:novrin_talk/core/settings.dart';
import 'package:novrin_talk/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The whole app over whatever is in the mock preferences.
Future<ProviderScope> talkApp() async {
  final prefs = await SharedPreferences.getInstance();
  return ProviderScope(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    child: const TalkApp(),
  );
}
