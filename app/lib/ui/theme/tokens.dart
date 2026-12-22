import 'dart:convert';

import 'package:material_ui/material_ui.dart';

/// The four colour styles. The default is [navyTeal].
enum TalkStyle {
  navyTeal('Novrin'),
  violetMagenta('Violet'),
  emeraldTeal('Emerald'),
  ember('Ember');

  const TalkStyle(this.label);

  /// The name shown in settings.
  final String label;
}

/// Corner radii, from the approved mockup.
abstract final class TalkRadii {
  static const double pane = 24;
  static const double hero = 22;
  static const double card = 20;
  static const double bubble = 20;

  /// The bubble corner that points at its sender.
  static const double bubbleTail = 7;
  static const double composer = 26;
  static const double control = 14;
}

/// Animation curves and durations.
///
/// Every duration goes through [duration], which is zero when the person asked
/// for less motion, in the system or in the app's own settings.
abstract final class TalkMotion {
  /// A quick settle with about 8% overshoot.
  static const Curve spring = Cubic(.32, 1.22, .48, 1);
  static const Curve ease = Cubic(.2, .8, .2, 1);

  static const Duration press = Duration(milliseconds: 350);
  static const Duration pane = Duration(milliseconds: 450);

  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  static Duration duration(BuildContext context, Duration full) =>
      reduced(context) ? Duration.zero : full;

  /// For everything that opens over the page: menus, dialogs and sheets take
  /// this as an argument, because no theme can set it for them.
  /// `test/reduce_motion_test.dart` checks that each one in the app does.
  static AnimationStyle? style(BuildContext context) =>
      reduced(context) ? AnimationStyle.noAnimation : null;
}

/// Every colour of one style in one brightness.
///
/// Read it with `context.talk`.
@immutable
class TalkTokens extends ThemeExtension<TalkTokens> {
  const TalkTokens._({
    required this.style,
    required this.brightness,
    required this.accent0,
    required this.accent1,
    required this.accent2,
    required this.mine0,
    required this.mine1,
    required this.mine2,
    required this.emblem0,
    required this.emblem1,
    required this.emblem2,
    required this.hero0,
    required this.hero1,
    required this.hero2,
    required this.orb0,
    required this.orb1,
    required this.orb2,
    required this.ring0,
    required this.ring1,
    required this.text,
    required this.textSoft,
    required this.textFaint,
    required this.hairline,
    required this.glass0,
    required this.glass1,
    required this.glassBorder,
    required this.field,
    required this.fieldBorder,
    required this.online,
    required this.danger,
    required this.dangerText,
    required this.scrim,
    required this.track,
    required this.focus,
    required this.sky0,
    required this.sky1,
    required this.sky2,
    required this.glow0,
    required this.glow1,
    required this.glow2,
    required this.selection,
    required this.accentText,
    required this.bar0,
    required this.bar1,
    required this.sheet,
    required this.halo0,
    required this.halo1,
    required this.theirs0,
    required this.theirs1,
  });

  factory TalkTokens.of(TalkStyle style, Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return switch (style) {
      TalkStyle.navyTeal => dark ? _navyTealDark : _navyTealLight,
      TalkStyle.violetMagenta =>
        dark ? _violetMagentaDark : _violetMagentaLight,
      TalkStyle.emeraldTeal => dark ? _emeraldTealDark : _emeraldTealLight,
      TalkStyle.ember => dark ? _emberDark : _emberLight,
    };
  }

  final TalkStyle style;
  final Brightness brightness;
  final Color accent0;
  final Color accent1;
  final Color accent2;
  final Color mine0;
  final Color mine1;
  final Color mine2;
  final Color emblem0;
  final Color emblem1;
  final Color emblem2;
  final Color hero0;
  final Color hero1;
  final Color hero2;
  final Color orb0;
  final Color orb1;
  final Color orb2;
  final Color ring0;
  final Color ring1;
  final Color text;
  final Color textSoft;
  final Color textFaint;
  final Color hairline;
  final Color glass0;
  final Color glass1;
  final Color glassBorder;
  final Color field;
  final Color fieldBorder;
  final Color online;
  final Color danger;
  final Color dangerText;
  final Color scrim;
  final Color track;
  final Color focus;
  final Color sky0;
  final Color sky1;
  final Color sky2;
  final Color glow0;
  final Color glow1;
  final Color glow2;
  final Color selection;
  final Color accentText;
  final Color bar0;
  final Color bar1;
  final Color sheet;
  final Color halo0;
  final Color halo1;
  final Color theirs0;
  final Color theirs1;

  bool get isDark => brightness == Brightness.dark;

  /// Every colour by name, for tests that check the whole palette.
  @visibleForTesting
  Map<String, Color> get all => {
    'accent0': accent0,
    'accent1': accent1,
    'accent2': accent2,
    'mine0': mine0,
    'mine1': mine1,
    'mine2': mine2,
    'emblem0': emblem0,
    'emblem1': emblem1,
    'emblem2': emblem2,
    'hero0': hero0,
    'hero1': hero1,
    'hero2': hero2,
    'orb0': orb0,
    'orb1': orb1,
    'orb2': orb2,
    'ring0': ring0,
    'ring1': ring1,
    'text': text,
    'textSoft': textSoft,
    'textFaint': textFaint,
    'hairline': hairline,
    'glass0': glass0,
    'glass1': glass1,
    'glassBorder': glassBorder,
    'field': field,
    'fieldBorder': fieldBorder,
    'online': online,
    'danger': danger,
    'dangerText': dangerText,
    'scrim': scrim,
    'track': track,
    'focus': focus,
    'sky0': sky0,
    'sky1': sky1,
    'sky2': sky2,
    'glow0': glow0,
    'glow1': glow1,
    'glow2': glow2,
    'selection': selection,
    'accentText': accentText,
    'bar0': bar0,
    'bar1': bar1,
    'sheet': sheet,
    'halo0': halo0,
    'halo1': halo1,
    'theirs0': theirs0,
    'theirs1': theirs1,
  };

  LinearGradient get glassFill => LinearGradient(
    begin: const Alignment(-.4, -1),
    end: const Alignment(.4, 1),
    colors: [glass0, glass1],
  );

  /// The flat fill for rows in long lists.
  Color get glassFlat => Color.lerp(glass0, glass1, .5)!;

  LinearGradient get barFill => LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [bar0, bar1],
  );

  /// Bubbles you sent, the unread count and pressed segments.
  LinearGradient get mineFill => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [mine0, mine1, mine2],
    stops: const [0, .6, 1],
  );

  /// Opaque, so names and text on it keep their contrast on any backdrop.
  LinearGradient get theirsFill => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [theirs0, theirs1],
  );

  LinearGradient get heroFill => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [hero0, hero1, hero2],
    stops: const [0, .55, 1],
  );

  /// A stable colour for a sender's name inside their bubble.
  Color nameColor(String userId) {
    final names = nameColors;
    return names[stableIndex(userId, names.length)];
  }

  List<Color> get nameColors => isDark ? _namesDark : _namesLight;

  static const _namesDark = [
    Color(0xFFA9C1FF),
    Color(0xFFFCD08A),
    Color(0xFF8FD3FF),
    Color(0xFFEFB5FF),
    Color(0xFFFFB8A8),
    Color(0xFF86EAD9),
  ];
  static const _namesLight = [
    Color(0xFF2B45B4),
    Color(0xFF8A4508),
    Color(0xFF0B5680),
    Color(0xFF7D1F98),
    Color(0xFFA12B3F),
    Color(0xFF0B655E),
  ];

  /// Avatar gradients. White initials sit on their middle.
  static const avatarGradients = [
    (Color(0xFF657FDF), Color(0xFF2F49B8)),
    (Color(0xFFC36F2F), Color(0xFF8C3B0C)),
    (Color(0xFF3D8EBF), Color(0xFF0F527A)),
    (Color(0xFFAA6ECF), Color(0xFF6F2BA8)),
    (Color(0xFFCB657D), Color(0xFF9C2748)),
    (Color(0xFF22948C), Color(0xFF0A5B5C)),
  ];

  /// Picks the same slot for the same text on every device and every run,
  /// which `String.hashCode` does not promise.
  ///
  /// 32-bit FNV-1a over the UTF-8 bytes, then MurmurHash3's final mix so that
  /// the remainder depends on every bit. Changing this changes everybody's
  /// colour.
  static int stableIndex(String text, int length) {
    const mask = 0xFFFFFFFF;
    var hash = 0x811C9DC5;
    for (final byte in utf8.encode(text)) {
      hash = ((hash ^ byte) * 0x01000193) & mask;
    }
    hash = ((hash ^ (hash >> 16)) * 0x85EBCA6B) & mask;
    hash = ((hash ^ (hash >> 13)) * 0xC2B2AE35) & mask;
    return (hash ^ (hash >> 16)) % length;
  }

  @override
  TalkTokens copyWith() => this;

  /// Styles switch at the halfway point; the palettes are fixed sets that were
  /// checked for contrast, so no in-between palette is made.
  @override
  TalkTokens lerp(covariant TalkTokens? other, double t) =>
      other == null || t < .5 ? this : other;
}

extension TalkTokensContext on BuildContext {
  TalkTokens get talk => Theme.of(this).extension<TalkTokens>()!;
}

// Values from the approved mockup. Dark glows are a little weaker and the soft
// text and accents a little stronger than drawn there, so that text keeps 4.5:1
// everywhere on the backdrop (see test/theme_test.dart).

const _navyTealDark = TalkTokens._(
  style: TalkStyle.navyTeal,
  brightness: Brightness.dark,
  accent0: Color(0xFF4A6CF0),
  accent1: Color(0xFF3554D1),
  accent2: Color(0xFF14A89A),
  mine0: Color(0xFF3D5BDD),
  mine1: Color(0xFF3049BD),
  mine2: Color(0xFF0F6F80),
  emblem0: Color(0xFFA8DCFF),
  emblem1: Color(0xFF3554D1),
  emblem2: Color(0xFF0F8A86),
  hero0: Color(0xFF2B46B8),
  hero1: Color(0xFF1D3391),
  hero2: Color(0xFF0D5F6C),
  orb0: Color(0xFF5A7CFF),
  orb1: Color(0xFF3554D1),
  orb2: Color(0xFF0C7D75),
  ring0: Color(0xFF7AA2FF),
  ring1: Color(0xFF2DD4BF),
  text: Color(0xFFEEF2FF),
  textSoft: Color(0xE6E6ECFF),
  textFaint: Color(0xDBE6ECFF),
  hairline: Color(0x1AFFFFFF),
  glass0: Color(0x16FFFFFF),
  glass1: Color(0x09FFFFFF),
  glassBorder: Color(0x1AFFFFFF),
  field: Color(0x12FFFFFF),
  fieldBorder: Color(0x24FFFFFF),
  online: Color(0xFF2DD4BF),
  danger: Color(0xFFF87171),
  dangerText: Color(0xFFFFD0D6),
  scrim: Color(0x80040612),
  track: Color(0x2EFFFFFF),
  focus: Color(0xFF7DD3FC),
  sky0: Color(0xFF131B4A),
  sky1: Color(0xFF0E1330),
  sky2: Color(0xFF0A0E25),
  glow0: Color(0x703554D1),
  glow1: Color(0x3B14B8A6),
  glow2: Color(0x306D5BD6),
  selection: Color(0x733554D1),
  accentText: Color(0xFFC3D3FF),
  bar0: Color(0xBD1E2862),
  bar1: Color(0xCC11173C),
  sheet: Color(0xFF182052),
  halo0: Color(0xFF3554D1),
  halo1: Color(0xFF14B8A6),
  theirs0: Color(0xFF333A62),
  theirs1: Color(0xFF222742),
);
const _navyTealLight = TalkTokens._(
  style: TalkStyle.navyTeal,
  brightness: Brightness.light,
  accent0: Color(0xFF4A6CF0),
  accent1: Color(0xFF3554D1),
  accent2: Color(0xFF14A89A),
  mine0: Color(0xFF3D5BDD),
  mine1: Color(0xFF3049BD),
  mine2: Color(0xFF0F6F80),
  emblem0: Color(0xFFA8DCFF),
  emblem1: Color(0xFF3554D1),
  emblem2: Color(0xFF0F8A86),
  hero0: Color(0xFF2B46B8),
  hero1: Color(0xFF1D3391),
  hero2: Color(0xFF0D5F6C),
  orb0: Color(0xFF5A7CFF),
  orb1: Color(0xFF3554D1),
  orb2: Color(0xFF0C7D75),
  ring0: Color(0xFF7AA2FF),
  ring1: Color(0xFF2DD4BF),
  text: Color(0xFF111A3C),
  textSoft: Color(0xD1111A3C),
  textFaint: Color(0xB8111A3C),
  hairline: Color(0x1F141E50),
  glass0: Color(0xBDFFFFFF),
  glass1: Color(0x75FFFFFF),
  glassBorder: Color(0xEBFFFFFF),
  field: Color(0xB8FFFFFF),
  fieldBorder: Color(0x331E2864),
  online: Color(0xFF0F8F84),
  danger: Color(0xFFC62838),
  dangerText: Color(0xFF96142A),
  scrim: Color(0x47141A3C),
  track: Color(0x29141E50),
  focus: Color(0xFF1D4ED8),
  sky0: Color(0xFFDBE4FF),
  sky1: Color(0xFFEAF0FD),
  sky2: Color(0xFFDCF2F1),
  glow0: Color(0x5C5A7CFF),
  glow1: Color(0x572DD4BF),
  glow2: Color(0x42A78BFA),
  selection: Color(0x2E4A6CF0),
  accentText: Color(0xFF263DA3),
  bar0: Color(0xCCFFFFFF),
  bar1: Color(0xBDF0F5FF),
  sheet: Color(0xFFF4F7FF),
  halo0: Color(0xFF3554D1),
  halo1: Color(0xFF14B8A6),
  theirs0: Color(0xFFFCFDFF),
  theirs1: Color(0xFFFAFBFF),
);
const _violetMagentaDark = TalkTokens._(
  style: TalkStyle.violetMagenta,
  brightness: Brightness.dark,
  accent0: Color(0xFF9D6BFF),
  accent1: Color(0xFF7C3AED),
  accent2: Color(0xFFC026D3),
  mine0: Color(0xFF7C3AED),
  mine1: Color(0xFF6A2BD6),
  mine2: Color(0xFFA01BB0),
  emblem0: Color(0xFFE9D5FF),
  emblem1: Color(0xFF8B5CF6),
  emblem2: Color(0xFF4A1772),
  hero0: Color(0xFF5B27BD),
  hero1: Color(0xFF461A92),
  hero2: Color(0xFF8A1779),
  orb0: Color(0xFFA57BFF),
  orb1: Color(0xFF7C3AED),
  orb2: Color(0xFFB31FC4),
  ring0: Color(0xFFB79BFF),
  ring1: Color(0xFFF08BDC),
  text: Color(0xFFEEF2FF),
  textSoft: Color(0xE6E6ECFF),
  textFaint: Color(0xDBE6ECFF),
  hairline: Color(0x1AFFFFFF),
  glass0: Color(0x16FFFFFF),
  glass1: Color(0x09FFFFFF),
  glassBorder: Color(0x1AFFFFFF),
  field: Color(0x12FFFFFF),
  fieldBorder: Color(0x24FFFFFF),
  online: Color(0xFF2DD4BF),
  danger: Color(0xFFF87171),
  dangerText: Color(0xFFFFD0D6),
  scrim: Color(0x80040612),
  track: Color(0x2EFFFFFF),
  focus: Color(0xFF7DD3FC),
  sky0: Color(0xFF26124A),
  sky1: Color(0xFF180D33),
  sky2: Color(0xFF100A26),
  glow0: Color(0x637C3AED),
  glow1: Color(0x3BDB2777),
  glow2: Color(0x384F46E5),
  selection: Color(0x737C3AED),
  accentText: Color(0xFFDDCBFF),
  bar0: Color(0xC2381E68),
  bar1: Color(0xD1201142),
  sheet: Color(0xFF2A1654),
  halo0: Color(0xFF7C3AED),
  halo1: Color(0xFFDB2777),
  theirs0: Color(0xFF433262),
  theirs1: Color(0xFF2C2244),
);
const _violetMagentaLight = TalkTokens._(
  style: TalkStyle.violetMagenta,
  brightness: Brightness.light,
  accent0: Color(0xFF9D6BFF),
  accent1: Color(0xFF7C3AED),
  accent2: Color(0xFFC026D3),
  mine0: Color(0xFF7C3AED),
  mine1: Color(0xFF6A2BD6),
  mine2: Color(0xFFA01BB0),
  emblem0: Color(0xFFE9D5FF),
  emblem1: Color(0xFF8B5CF6),
  emblem2: Color(0xFF4A1772),
  hero0: Color(0xFF5B27BD),
  hero1: Color(0xFF461A92),
  hero2: Color(0xFF8A1779),
  orb0: Color(0xFFA57BFF),
  orb1: Color(0xFF7C3AED),
  orb2: Color(0xFFB31FC4),
  ring0: Color(0xFFB79BFF),
  ring1: Color(0xFFF08BDC),
  text: Color(0xFF22103F),
  textSoft: Color(0xD122103F),
  textFaint: Color(0xB822103F),
  hairline: Color(0x1F141E50),
  glass0: Color(0xBDFFFFFF),
  glass1: Color(0x75FFFFFF),
  glassBorder: Color(0xEBFFFFFF),
  field: Color(0xB8FFFFFF),
  fieldBorder: Color(0x331E2864),
  online: Color(0xFF0F8F84),
  danger: Color(0xFFC62838),
  dangerText: Color(0xFF96142A),
  scrim: Color(0x47141A3C),
  track: Color(0x29141E50),
  focus: Color(0xFF1D4ED8),
  sky0: Color(0xFFEADFFF),
  sky1: Color(0xFFF4EEFE),
  sky2: Color(0xFFFBE4F3),
  glow0: Color(0x5C9D6BFF),
  glow1: Color(0x3DEC4899),
  glow2: Color(0x3D818CF8),
  selection: Color(0x297C3AED),
  accentText: Color(0xFF5A22B8),
  bar0: Color(0xCCFFFFFF),
  bar1: Color(0xBDF9F3FF),
  sheet: Color(0xFFFAF6FF),
  halo0: Color(0xFF7C3AED),
  halo1: Color(0xFFDB2777),
  theirs0: Color(0xFFFDFCFF),
  theirs1: Color(0xFFFCFBFF),
);
const _emeraldTealDark = TalkTokens._(
  style: TalkStyle.emeraldTeal,
  brightness: Brightness.dark,
  accent0: Color(0xFF2BCDB3),
  accent1: Color(0xFF069481),
  accent2: Color(0xFF0F6F7A),
  mine0: Color(0xFF0A7B6D),
  mine1: Color(0xFF08685E),
  mine2: Color(0xFF0B5A6B),
  emblem0: Color(0xFFA5F3E6),
  emblem1: Color(0xFF12B3A0),
  emblem2: Color(0xFF064E4A),
  hero0: Color(0xFF0A6F63),
  hero1: Color(0xFF07514B),
  hero2: Color(0xFF0A4C63),
  orb0: Color(0xFF35D0BA),
  orb1: Color(0xFF07776B),
  orb2: Color(0xFF0C5F70),
  ring0: Color(0xFF5EEAD4),
  ring1: Color(0xFF67E8F9),
  text: Color(0xFFEEF2FF),
  textSoft: Color(0xE6E6ECFF),
  textFaint: Color(0xDBE6ECFF),
  hairline: Color(0x1AFFFFFF),
  glass0: Color(0x16FFFFFF),
  glass1: Color(0x09FFFFFF),
  glassBorder: Color(0x1AFFFFFF),
  field: Color(0x12FFFFFF),
  fieldBorder: Color(0x24FFFFFF),
  online: Color(0xFF2DD4BF),
  danger: Color(0xFFF87171),
  dangerText: Color(0xFFFFD0D6),
  scrim: Color(0x80040612),
  track: Color(0x2EFFFFFF),
  focus: Color(0xFF7DD3FC),
  sky0: Color(0xFF082F30),
  sky1: Color(0xFF062326),
  sky2: Color(0xFF04171A),
  glow0: Color(0x38069481),
  glow1: Color(0x380E7490),
  glow2: Color(0x142DD4BF),
  selection: Color(0x73069481),
  accentText: Color(0xFFA2F0E4),
  bar0: Color(0xC70D403C),
  bar1: Color(0xD6072826),
  sheet: Color(0xFF0B3A37),
  halo0: Color(0xFF0CA08C),
  halo1: Color(0xFF22D3EE),
  theirs0: Color(0xFF294B4C),
  theirs1: Color(0xFF1B3638),
);
const _emeraldTealLight = TalkTokens._(
  style: TalkStyle.emeraldTeal,
  brightness: Brightness.light,
  accent0: Color(0xFF2BCDB3),
  accent1: Color(0xFF069481),
  accent2: Color(0xFF0F6F7A),
  mine0: Color(0xFF0A7B6D),
  mine1: Color(0xFF08685E),
  mine2: Color(0xFF0B5A6B),
  emblem0: Color(0xFFA5F3E6),
  emblem1: Color(0xFF12B3A0),
  emblem2: Color(0xFF064E4A),
  hero0: Color(0xFF0A6F63),
  hero1: Color(0xFF07514B),
  hero2: Color(0xFF0A4C63),
  orb0: Color(0xFF35D0BA),
  orb1: Color(0xFF07776B),
  orb2: Color(0xFF0C5F70),
  ring0: Color(0xFF5EEAD4),
  ring1: Color(0xFF67E8F9),
  text: Color(0xFF062B2C),
  textSoft: Color(0xD6062B2C),
  textFaint: Color(0xBD062B2C),
  hairline: Color(0x1F141E50),
  glass0: Color(0xBDFFFFFF),
  glass1: Color(0x75FFFFFF),
  glassBorder: Color(0xEBFFFFFF),
  field: Color(0xB8FFFFFF),
  fieldBorder: Color(0x331E2864),
  online: Color(0xFF0F8F84),
  danger: Color(0xFFC62838),
  dangerText: Color(0xFF96142A),
  scrim: Color(0x47141A3C),
  track: Color(0x29141E50),
  focus: Color(0xFF1D4ED8),
  sky0: Color(0xFFCBEFF0),
  sky1: Color(0xFFE4F5F8),
  sky2: Color(0xFFD6EDF6),
  glow0: Color(0x6128C6BE),
  glow1: Color(0x4238BDF8),
  glow2: Color(0x425EEAD4),
  selection: Color(0x2E069481),
  accentText: Color(0xFF075E55),
  bar0: Color(0xCCFFFFFF),
  bar1: Color(0xBDECF9FC),
  sheet: Color(0xFFF1FAFB),
  halo0: Color(0xFF0CA08C),
  halo1: Color(0xFF22D3EE),
  theirs0: Color(0xFFFBFEFE),
  theirs1: Color(0xFFF9FDFD),
);
const _emberDark = TalkTokens._(
  style: TalkStyle.ember,
  brightness: Brightness.dark,
  accent0: Color(0xFFFB923C),
  accent1: Color(0xFFEA580C),
  accent2: Color(0xFFD97706),
  mine0: Color(0xFFC2410C),
  mine1: Color(0xFFA8370A),
  mine2: Color(0xFF8F4A08),
  emblem0: Color(0xFFFED7AA),
  emblem1: Color(0xFFF97316),
  emblem2: Color(0xFF7C2D12),
  hero0: Color(0xFFAD3C0C),
  hero1: Color(0xFF862C09),
  hero2: Color(0xFF7C4606),
  orb0: Color(0xFFFB8B3A),
  orb1: Color(0xFFBD430A),
  orb2: Color(0xFFA35A07),
  ring0: Color(0xFFFDBA74),
  ring1: Color(0xFFFCD34D),
  text: Color(0xFFEEF2FF),
  textSoft: Color(0xE6E6ECFF),
  textFaint: Color(0xDBE6ECFF),
  hairline: Color(0x1AFFFFFF),
  glass0: Color(0x16FFFFFF),
  glass1: Color(0x09FFFFFF),
  glassBorder: Color(0x1AFFFFFF),
  field: Color(0x12FFFFFF),
  fieldBorder: Color(0x24FFFFFF),
  online: Color(0xFF2DD4BF),
  danger: Color(0xFFF87171),
  dangerText: Color(0xFFFFD0D6),
  scrim: Color(0x80040612),
  track: Color(0x2EFFFFFF),
  focus: Color(0xFF7DD3FC),
  sky0: Color(0xFF3A1A10),
  sky1: Color(0xFF26110B),
  sky2: Color(0xFF1A0C08),
  glow0: Color(0x42EA580C),
  glow1: Color(0x2BF59E0B),
  glow2: Color(0x2BBE283C),
  selection: Color(0x80C2410C),
  accentText: Color(0xFFFFD3AC),
  bar0: Color(0xC7522818),
  bar1: Color(0xD630160D),
  sheet: Color(0xFF46210F),
  halo0: Color(0xFFEA580C),
  halo1: Color(0xFFF59E0B),
  theirs0: Color(0xFF553930),
  theirs1: Color(0xFF382520),
);
const _emberLight = TalkTokens._(
  style: TalkStyle.ember,
  brightness: Brightness.light,
  accent0: Color(0xFFFB923C),
  accent1: Color(0xFFEA580C),
  accent2: Color(0xFFD97706),
  mine0: Color(0xFFC2410C),
  mine1: Color(0xFFA8370A),
  mine2: Color(0xFF8F4A08),
  emblem0: Color(0xFFFED7AA),
  emblem1: Color(0xFFF97316),
  emblem2: Color(0xFF7C2D12),
  hero0: Color(0xFFAD3C0C),
  hero1: Color(0xFF862C09),
  hero2: Color(0xFF7C4606),
  orb0: Color(0xFFFB8B3A),
  orb1: Color(0xFFBD430A),
  orb2: Color(0xFFA35A07),
  ring0: Color(0xFFFDBA74),
  ring1: Color(0xFFFCD34D),
  text: Color(0xFF2E1509),
  textSoft: Color(0xD62E1509),
  textFaint: Color(0xBD2E1509),
  hairline: Color(0x1F141E50),
  glass0: Color(0xBDFFFFFF),
  glass1: Color(0x75FFFFFF),
  glassBorder: Color(0xEBFFFFFF),
  field: Color(0xB8FFFFFF),
  fieldBorder: Color(0x331E2864),
  online: Color(0xFF0F8F84),
  danger: Color(0xFFC62838),
  dangerText: Color(0xFF96142A),
  scrim: Color(0x47141A3C),
  track: Color(0x29141E50),
  focus: Color(0xFF1D4ED8),
  sky0: Color(0xFFFFE3CF),
  sky1: Color(0xFFFFF1E6),
  sky2: Color(0xFFFFEFCB),
  glow0: Color(0x61FB923C),
  glow1: Color(0x52FBBF24),
  glow2: Color(0x3DFB7185),
  selection: Color(0x29EA580C),
  accentText: Color(0xFF8A300A),
  bar0: Color(0xCCFFFFFF),
  bar1: Color(0xBDFFF7F0),
  sheet: Color(0xFFFFF8F2),
  halo0: Color(0xFFEA580C),
  halo1: Color(0xFFF59E0B),
  theirs0: Color(0xFFFFFDFB),
  theirs1: Color(0xFFFFFCF9),
);
