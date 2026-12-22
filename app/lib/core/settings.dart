import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/theme/tokens.dart';

/// Loaded once in `main` and overridden there; tests override it too.
final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('override sharedPreferencesProvider'),
);

final settingsProvider = NotifierProvider<SettingsNotifier, TalkSettings>(
  SettingsNotifier.new,
);

@immutable
class TalkSettings {
  const TalkSettings({
    this.style = TalkStyle.navyTeal,
    this.themeMode = ThemeMode.system,
    this.reduceMotion = false,
  });

  final TalkStyle style;

  /// Light, dark or following the system.
  final ThemeMode themeMode;

  /// Less motion in this app. The system's own setting always applies too.
  final bool reduceMotion;

  TalkSettings copyWith({
    TalkStyle? style,
    ThemeMode? themeMode,
    bool? reduceMotion,
  }) => TalkSettings(
    style: style ?? this.style,
    themeMode: themeMode ?? this.themeMode,
    reduceMotion: reduceMotion ?? this.reduceMotion,
  );
}

class SettingsNotifier extends Notifier<TalkSettings> {
  static const _style = 'look.style';
  static const _themeMode = 'look.themeMode';
  static const _reduceMotion = 'look.reduceMotion';

  SharedPreferences get _prefs => ref.read(sharedPreferencesProvider);

  @override
  TalkSettings build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    const defaults = TalkSettings();
    // A name written by a newer version falls back to the default.
    return TalkSettings(
      style:
          TalkStyle.values.asNameMap()[prefs.getString(_style)] ??
          defaults.style,
      themeMode:
          ThemeMode.values.asNameMap()[prefs.getString(_themeMode)] ??
          defaults.themeMode,
      reduceMotion: prefs.getBool(_reduceMotion) ?? defaults.reduceMotion,
    );
  }

  Future<void> setStyle(TalkStyle style) async {
    state = state.copyWith(style: style);
    await _prefs.setString(_style, style.name);
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    state = state.copyWith(themeMode: mode);
    await _prefs.setString(_themeMode, mode.name);
  }

  Future<void> setReduceMotion(bool reduce) async {
    state = state.copyWith(reduceMotion: reduce);
    await _prefs.setBool(_reduceMotion, reduce);
  }
}
