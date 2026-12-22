import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

export 'tokens.dart';

/// The app theme for one style and brightness. The full palette is on the
/// theme as [TalkTokens]; read it with `context.talk`.
/// With [reduceMotion], pages change at once and touches leave no ripple.
ThemeData talkTheme(
  TalkStyle style,
  Brightness brightness, {
  bool reduceMotion = false,
}) {
  final t = TalkTokens.of(style, brightness);
  final scheme =
      ColorScheme.fromSeed(
        seedColor: t.accent1,
        brightness: brightness,
      ).copyWith(
        primary: t.accentText,
        onPrimary: t.isDark ? t.sky2 : Colors.white,
        primaryContainer: t.mine1,
        onPrimaryContainer: Colors.white,
        secondary: t.accentText,
        onSecondary: t.isDark ? t.sky2 : Colors.white,
        surface: t.sheet,
        onSurface: t.text,
        onSurfaceVariant: t.textSoft,
        outline: t.fieldBorder,
        outlineVariant: t.hairline,
        error: t.dangerText,
        onError: t.isDark ? t.sky2 : Colors.white,
        surfaceTint: Colors.transparent,
      );
  // Android and macOS use their own system face; Linux has no fixed one.
  final linux = defaultTargetPlatform == TargetPlatform.linux;
  final base = ThemeData(
    colorScheme: scheme,
    fontFamily: linux ? 'Inter' : null,
    fontFamilyFallback: linux
        ? const ['Noto Sans', 'Roboto', 'Cantarell', 'Ubuntu', 'DejaVu Sans']
        : null,
  );

  TextStyle size(
    double size,
    double line, {
    FontWeight weight = FontWeight.w400,
    double spacing = 0,
    Color? color,
  }) => base.textTheme.bodyMedium!.copyWith(
    fontSize: size,
    height: line / size,
    fontWeight: weight,
    letterSpacing: spacing,
    color: color ?? t.text,
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  const bold = FontWeight.w700;
  final text = TextTheme(
    displaySmall: size(36, 44, weight: bold, spacing: -.7),
    headlineMedium: size(26, 32, weight: bold, spacing: -.5),
    headlineSmall: size(20, 26, weight: bold, spacing: -.2),
    titleLarge: size(17, 22, weight: bold, spacing: -.17),
    titleMedium: size(14.5, 20, weight: FontWeight.w600),
    titleSmall: size(12.5, 17, weight: bold),
    bodyLarge: size(14.5, 21),
    bodyMedium: size(13, 18, color: t.textSoft),
    bodySmall: size(12, 16, color: t.textSoft),
    labelLarge: size(14, 20, weight: FontWeight.w600),
    labelMedium: size(12, 16, weight: bold, spacing: .24, color: t.accentText),
    labelSmall: size(11.5, 16, weight: bold),
  );
  final fieldBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(17),
    borderSide: BorderSide(color: t.fieldBorder),
  );
  final controlShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(TalkRadii.control),
  );

  return base.copyWith(
    extensions: [t],
    scaffoldBackgroundColor: t.sky1,
    canvasColor: t.sheet,
    dividerTheme: DividerThemeData(color: t.hairline, thickness: 1, space: 1),
    textTheme: text,
    iconTheme: IconThemeData(color: t.textSoft, size: 20),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: t.mine1,
        foregroundColor: Colors.white,
        minimumSize: const Size(48, 48),
        shape: controlShape,
        textStyle: text.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: t.field,
        foregroundColor: t.text,
        side: BorderSide(color: t.fieldBorder),
        minimumSize: const Size(48, 48),
        shape: controlShape,
        textStyle: text.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: t.accentText,
        minimumSize: const Size(48, 48),
        shape: controlShape,
        textStyle: text.labelLarge,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: t.field,
      labelStyle: text.bodySmall,
      hintStyle: text.bodyLarge!.copyWith(color: t.textSoft),
      errorStyle: text.bodySmall!.copyWith(color: t.dangerText),
      enabledBorder: fieldBorder,
      border: fieldBorder,
      focusedBorder: fieldBorder.copyWith(
        borderSide: BorderSide(color: t.accentText, width: 2),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? t.accent1 : t.track,
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: t.sheet,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: t.sheet,
      modalBarrierColor: t.scrim,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    splashFactory: reduceMotion ? NoSplash.splashFactory : null,
    pageTransitionsTheme: reduceMotion
        ? PageTransitionsTheme(
            builders: {
              for (final platform in TargetPlatform.values)
                platform: const _NoTransition(),
            },
          )
        : null,
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: t.sheet,
      contentTextStyle: text.bodyLarge,
      shape: controlShape,
    ),
  );
}

class _NoTransition extends PageTransitionsBuilder {
  const _NoTransition();

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}
