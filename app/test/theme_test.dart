import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/core/tick.dart';
import 'package:novrin_talk/ui/theme/talk_theme.dart';

double contrast(Color ink, Color paper) {
  final a = Color.alphaBlend(ink, paper).computeLuminance();
  final b = paper.computeLuminance();
  return (math.max(a, b) + .05) / (math.min(a, b) + .05);
}

/// The worst contrast of [ink] over any of [papers].
double worst(Color ink, Iterable<Color> papers) =>
    papers.map((p) => contrast(ink, p)).reduce(math.min);

/// The backdrop's colours: its three stops, each also under the glow that
/// peaks beside it, then up to two layers of glass on top.
List<Color> surfaces(TalkTokens t) {
  final sky = [
    t.sky0,
    t.sky1,
    t.sky2,
    Color.alphaBlend(t.glow0, t.sky0),
    Color.alphaBlend(t.glow2, t.sky0),
    Color.alphaBlend(t.glow1, t.sky2),
    Color.alphaBlend(t.halo0.withValues(alpha: .2), t.sky1),
    Color.alphaBlend(t.halo1.withValues(alpha: .12), t.sky1),
  ];
  List<Color> glass(List<Color> under) => [
    for (final u in under)
      for (final g in [t.glass0, t.glass1]) Color.alphaBlend(g, u),
  ];
  final pane = glass(sky);
  return [...sky, ...pane, ...glass(pane), t.sheet];
}

void main() {
  final palettes = [
    for (final s in TalkStyle.values)
      for (final b in Brightness.values) TalkTokens.of(s, b),
  ];

  test('each style has its own primary colour', () {
    for (final b in Brightness.values) {
      final primaries = {
        for (final s in TalkStyle.values) talkTheme(s, b).colorScheme.primary,
      };
      expect(primaries, hasLength(TalkStyle.values.length));
    }
  });

  test('the theme carries its own palette and brightness', () {
    for (final t in palettes) {
      final theme = talkTheme(t.style, t.brightness);
      expect(theme.extension<TalkTokens>(), same(t));
      expect(theme.brightness, t.brightness);
    }
  });

  for (final t in palettes) {
    group('${t.style.name} ${t.brightness.name}', () {
      test('keeps clear of messenger green', () {
        final scheme = talkTheme(t.style, t.brightness).colorScheme;
        final colours = {
          ...t.all,
          for (final (i, c) in t.nameColors.indexed) 'name $i': c,
          for (final (i, (a, b)) in TalkTokens.avatarGradients.indexed) ...{
            'avatar $i top': a,
            'avatar $i bottom': b,
          },
          'primary': scheme.primary,
          'primaryContainer': scheme.primaryContainer,
          'secondary': scheme.secondary,
          'secondaryContainer': scheme.secondaryContainer,
          'tertiary': scheme.tertiary,
          'tertiaryContainer': scheme.tertiaryContainer,
        };
        for (final MapEntry(key: name, value: colour) in colours.entries) {
          final hsl = HSLColor.fromColor(colour);
          final green = hsl.hue >= 100 && hsl.hue <= 164 && hsl.saturation > .4;
          expect(green, isFalse, reason: '$name is $hsl');
        }
      });

      test('text reads on every surface', () {
        final inks = {
          'text': t.text,
          'textSoft': t.textSoft,
          'textFaint': t.textFaint,
          'accentText': t.accentText,
          'dangerText': t.dangerText,
        };
        for (final MapEntry(key: name, value: ink) in inks.entries) {
          expect(
            worst(ink, surfaces(t)),
            greaterThanOrEqualTo(4.5),
            reason: name,
          );
        }
      });

      test('names and text read in their bubble', () {
        final bubble = [t.theirs0, t.theirs1];
        expect(bubble.every((c) => c.a == 1), isTrue);
        for (final ink in [t.text, t.textSoft, ...t.nameColors]) {
          expect(worst(ink, bubble), greaterThanOrEqualTo(4.5), reason: '$ink');
        }
      });

      test('white reads on your bubbles, the hero tile and the orb', () {
        final papers = [
          ...[t.mine0, t.mine1, t.mine2],
          ...[t.hero0, t.hero1, t.hero2],
          // The orb's label sits on its middle; orb0 is only the top edge.
          ...[t.orb1, t.orb2],
        ];
        expect(worst(Colors.white, papers), greaterThanOrEqualTo(4.5));
      });
    });
  }

  test('white initials read on every avatar', () {
    for (final (a, b) in TalkTokens.avatarGradients) {
      // The initials cover about this much of the diagonal.
      for (final at in [.3, .5, .7]) {
        expect(
          contrast(Colors.white, Color.lerp(a, b, at)!),
          greaterThanOrEqualTo(4.5),
          reason: '$a to $b at $at',
        );
      }
    }
  });

  group('colour slot', () {
    int slot(String name) =>
        TalkTokens.stableIndex('@$name:talk.example.org', 6);

    test('is the same on every device and every run', () {
      // Worked out by a separate program, so a change of hash shows up here:
      // it would give everybody another colour.
      expect(['nana', 'ada', 'tobias', 'juno', 'zoë'].map(slot), [
        0,
        3,
        2,
        5,
        3,
      ]);
      final dark = TalkTokens.of(TalkStyle.ember, Brightness.dark);
      expect(
        dark.nameColor('@ada:talk.example.org'),
        dark.nameColors[slot('ada')],
      );
    });

    test('spreads people evenly', () {
      for (final length in [2, 6, 8]) {
        final counts = List.filled(length, 0);
        for (var i = 0; i < 6000; i++) {
          // The digits always add up to 36, which a hash that only sums the
          // letters puts into one slot.
          final id = '@${'$i'.padLeft(4, '0')}.${9999 - i}:talk.example.org';
          counts[TalkTokens.stableIndex(id, length)]++;
        }
        final even = 6000 / length;
        for (final count in counts) {
          expect(count, closeTo(even, even * .1), reason: '$counts');
        }
      }
    });

    test('depends on the order of the letters', () {
      final slots = {
        for (final id in ['abe', 'aeb', 'bae', 'bea']) slot(id),
      };
      expect(slots, {5, 3, 2});
    });
  });

  testWidgets('durations are zero when animations are off', (tester) async {
    for (final off in [false, true]) {
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(disableAnimations: off),
          child: const SizedBox(),
        ),
      );
      final context = tester.element(find.byType(SizedBox));
      for (final full in [TalkMotion.press, TalkMotion.pane]) {
        expect(full, greaterThan(Duration.zero));
        expect(TalkMotion.duration(context, full), off ? Duration.zero : full);
      }
    }
  });

  test('each tick says something different', () {
    expect({for (final t in Tick.values) t.label}, hasLength(5));
  });
}
