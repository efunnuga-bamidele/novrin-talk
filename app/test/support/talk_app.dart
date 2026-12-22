import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:novrin_talk/core/boot.dart';
import 'package:novrin_talk/core/settings.dart';
import 'package:novrin_talk/main.dart';
import 'package:novrin_talk/ui/screens/onboarding/onboarding_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_session.dart';

/// The whole app over whatever is in the mock preferences, not signed in
/// unless [source] says otherwise. Pump once more after it: the session opens
/// after the first frame.
Future<ProviderScope> talkApp({
  FakeSource? source,
  String offeredServer = '',
}) async {
  final prefs = await SharedPreferences.getInstance();
  return ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      sessionSourceProvider.overrideWithValue(source ?? FakeSource()),
      offeredServerProvider.overrideWithValue(offeredServer),
      clockProvider.overrideWithValue(() => DateTime(2026, 1, 1, 18, 42)),
    ],
    child: const TalkApp(),
  );
}
