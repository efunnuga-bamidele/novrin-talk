import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// The sky behind every screen: a soft gradient with coloured glows.
///
/// The contrast test in `test/theme_test.dart` checks text against exactly
/// these pairings of glow and gradient; change both together.
class TalkBackdrop extends StatelessWidget {
  const TalkBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      RepaintBoundary(child: CustomPaint(painter: _SkyPainter(context.talk))),
      child,
    ],
  );
}

class _SkyPainter extends CustomPainter {
  _SkyPainter(this.t);

  final TalkTokens t;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.clipRect(rect);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: const Alignment(-.14, -1),
          end: const Alignment(.14, 1),
          colors: [t.sky0, t.sky1, t.sky2],
          stops: const [0, .46, 1],
        ).createShader(rect),
    );

    // Centre and radii as fractions of the size, as in the mockup.
    void glow(Color color, double x, double y, double rx, double ry) => _oval(
      canvas,
      Offset(size.width * x, size.height * y),
      Size(size.width * rx, size.height * ry),
      [color, color.withValues(alpha: 0)],
    );
    glow(t.glow2, .84, -.04, .60 * .72, .40 * .72);
    glow(t.glow1, 1.06, 1.04, .90 * .66, .58 * .66);
    glow(t.glow0, 0, -.04, .95 * .68, .62 * .68);

    final radius = size.width * .23;
    void halo(Color color, double alpha, double x, double y) => _oval(
      canvas,
      Offset(size.width * x, size.height * y + radius),
      Size.square(radius + 60),
      [
        color.withValues(alpha: alpha),
        color.withValues(alpha: alpha * .6),
        color.withValues(alpha: 0),
      ],
    );
    halo(t.halo0, .20, .11, .34);
    halo(t.halo1, .12, .91, .22);
  }

  @override
  bool shouldRepaint(_SkyPainter old) => old.t != t;
}

/// Fills an ellipse with a gradient from its centre outwards.
void _oval(Canvas canvas, Offset centre, Size radii, List<Color> colors) {
  if (radii.isEmpty) return;
  final unit = Rect.fromCircle(center: Offset.zero, radius: 1);
  canvas
    ..save()
    ..translate(centre.dx, centre.dy)
    ..scale(radii.width, radii.height)
    ..drawRect(
      unit,
      Paint()
        ..shader = RadialGradient(
          radius: .5,
          colors: colors,
        ).createShader(unit),
    )
    ..restore();
}

/// A rounded surface whose shadow falls only outside it.
///
/// [BoxDecoration] also paints the shadow underneath the box, which shows
/// through glass and turns it grey.
class SurfaceDecoration extends Decoration {
  const SurfaceDecoration({
    required this.borderRadius,
    this.gradient,
    this.borderTop,
    this.border,
    this.shadows = const [],
  });

  /// Plain glass, for cards and panes.
  factory SurfaceDecoration.glass(TalkTokens t, {required double radius}) =>
      SurfaceDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: t.glassFill,
        border: t.glassBorder,
        shadows: glassShadows(t),
      );

  final BorderRadiusGeometry borderRadius;
  final Gradient? gradient;

  /// The border at the top edge, where light catches it. Same as [border] when
  /// null.
  final Color? borderTop;
  final Color? border;
  final List<BoxShadow> shadows;

  static List<BoxShadow> glassShadows(TalkTokens t) => t.isDark
      ? const [
          BoxShadow(
            color: Color(0xB3000000),
            offset: Offset(0, 18),
            blurRadius: 40,
            spreadRadius: -26,
          ),
        ]
      : const [
          BoxShadow(
            color: Color(0x4D1E2864),
            offset: Offset(0, 14),
            blurRadius: 34,
            spreadRadius: -20,
          ),
          BoxShadow(color: Color(0x1A1E2864), spreadRadius: .5),
        ];

  @override
  bool get isComplex => true;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _SurfacePainter(this);

  @override
  bool operator ==(Object other) =>
      other is SurfaceDecoration &&
      other.borderRadius == borderRadius &&
      other.gradient == gradient &&
      other.borderTop == borderTop &&
      other.border == border &&
      listEquals(other.shadows, shadows);

  @override
  int get hashCode => Object.hash(
    borderRadius,
    gradient,
    borderTop,
    border,
    Object.hashAll(shadows),
  );
}

class _SurfacePainter extends BoxPainter {
  _SurfacePainter(this.d);

  final SurfaceDecoration d;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final rect = offset & configuration.size!;
    final direction = configuration.textDirection;
    final box = d.borderRadius.resolve(direction).toRRect(rect);

    if (d.shadows.isNotEmpty) {
      final reach = d.shadows.fold<double>(0, (most, s) {
        final own = s.offset.distance + s.blurRadius * 2 + s.spreadRadius.abs();
        return own > most ? own : most;
      });
      canvas
        ..save()
        ..clipPath(
          Path()
            ..fillType = PathFillType.evenOdd
            ..addRect(rect.inflate(reach))
            ..addRRect(box),
        );
      for (final shadow in d.shadows) {
        final shape = box.shift(shadow.offset).inflate(shadow.spreadRadius);
        if (!shape.isEmpty) canvas.drawRRect(shape, shadow.toPaint());
      }
      canvas.restore();
    }

    if (d.gradient case final gradient?) {
      canvas.drawRRect(
        box,
        Paint()..shader = gradient.createShader(rect, textDirection: direction),
      );
    }

    if (d.border case final border?) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1;
      if (d.borderTop case final top?) {
        paint.shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [top, border],
          stops: const [0, .5],
        ).createShader(rect);
      } else {
        paint.color = border;
      }
      canvas.drawRRect(box.deflate(.5), paint);
    }
  }
}

/// A glass tile, or the frame around a group of rows.
///
/// It does not blur what is behind it: only the backdrop is, and that has no
/// detail to blur. Use [GlassBar] where content scrolls underneath.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(13),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: SurfaceDecoration.glass(context.talk, radius: TalkRadii.card),
    // Lets rows inside show their ink, cut to the rounded corners.
    child: Material(
      type: MaterialType.transparency,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(TalkRadii.card),
      child: Padding(padding: padding, child: child),
    ),
  );
}

/// A bar that floats over scrolling content and blurs it: the chat header and
/// the composer.
///
/// The only widget here with a [BackdropFilter]. Blur is costly on phones, so
/// keep to these two per screen and never put one in a list.
class GlassBar extends StatelessWidget {
  const GlassBar({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(8),
    this.radius = TalkRadii.card,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    final corners = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: SurfaceDecoration(
        borderRadius: corners,
        shadows: const [
          BoxShadow(
            color: Color(0x73000000),
            offset: Offset(0, 16),
            blurRadius: 34,
            spreadRadius: -20,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: corners,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 11, sigmaY: 11),
          child: DecoratedBox(
            decoration: SurfaceDecoration(
              borderRadius: corners,
              gradient: t.barFill,
              border: t.glassBorder,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: Padding(padding: padding, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// The glowing round button for the one main action on a screen.
class OrbButton extends StatefulWidget {
  const OrbButton({
    super.key,
    required this.label,
    required this.onPressed,
    required this.child,
    this.size = 84,
  });

  /// Read out by screen readers instead of [child].
  final String label;

  /// Null switches the button off.
  final VoidCallback? onPressed;

  /// A short word or an icon; shrunk to fit when the text size is large.
  final Widget child;
  final double size;

  @override
  State<OrbButton> createState() => _OrbButtonState();
}

class _OrbButtonState extends State<OrbButton>
    with SingleTickerProviderStateMixin {
  late final _breath = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  late final _breathCurve = CurvedAnimation(
    parent: _breath,
    curve: Curves.easeInOut,
  );
  var _breathes = false;
  late final _states = WidgetStatesController({
    if (widget.onPressed == null) WidgetState.disabled,
  });

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncBreath();
  }

  @override
  void didUpdateWidget(OrbButton old) {
    super.didUpdateWidget(old);
    // Before the ink well does the same: it would do so in the middle of the
    // build, when the listeners above it can no longer rebuild.
    final disabled = widget.onPressed == null;
    if (disabled) {
      _states
        ..update(WidgetState.pressed, false)
        ..update(WidgetState.hovered, false);
    }
    _states.update(WidgetState.disabled, disabled);
    _syncBreath();
  }

  /// Two breaths each time the button appears or is switched on, then rest:
  /// an endless animation would keep the whole app drawing frames.
  void _syncBreath() {
    final breathes = widget.onPressed != null && !TalkMotion.reduced(context);
    if (breathes == _breathes) return;
    _breathes = breathes;
    if (breathes) {
      _breath.repeat(reverse: true, count: 4);
    } else {
      _breath.value = 0;
    }
  }

  @override
  void dispose() {
    _breathCurve.dispose();
    _breath.dispose();
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    final d = widget.size;
    final enabled = widget.onPressed != null;
    final face = SizedBox.square(
      dimension: d,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          if (enabled)
            RepaintBoundary(
              child: CustomPaint(painter: _Glow(t, _breathCurve)),
            ),
          ListenableBuilder(
            listenable: _states,
            builder: (context, child) => CustomPaint(
              painter: _Orb(
                t,
                focused: _states.value.contains(WidgetState.focused),
              ),
              child: child,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                statesController: _states,
                customBorder: const CircleBorder(),
                onTap: widget.onPressed,
                child: Padding(
                  padding: EdgeInsets.all(d * .16),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: IconTheme.merge(
                      data: IconThemeData(color: Colors.white, size: d * .36),
                      child: DefaultTextStyle.merge(
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.labelLarge!.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          height: 16 / 14,
                        ),
                        child: ExcludeSemantics(child: widget.child),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: enabled,
        label: widget.label,
        child: Opacity(
          opacity: enabled ? 1 : .5,
          child: ListenableBuilder(
            listenable: _states,
            builder: (context, child) => AnimatedScale(
              scale: switch (_states.value) {
                final s when s.contains(WidgetState.pressed) => .94,
                final s when s.contains(WidgetState.hovered) => 1.05,
                _ => 1,
              },
              duration: TalkMotion.duration(context, TalkMotion.press),
              curve: TalkMotion.spring,
              child: child,
            ),
            child: face,
          ),
        ),
      ),
    );
  }
}

class _Glow extends CustomPainter {
  _Glow(this.t, this.breath) : super(repaint: breath);

  final TalkTokens t;
  final Animation<double> breath;

  @override
  void paint(Canvas canvas, Size size) {
    final strength = (t.isDark ? 1 : .6) * (1 - .2 * breath.value);
    final radius = size.width * .67 * (1 + .07 * breath.value);
    final unit = Rect.fromCircle(
      center: size.center(Offset.zero),
      radius: radius,
    );
    canvas.drawCircle(
      unit.center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            t.halo0.withValues(alpha: .75 * strength),
            t.halo1.withValues(alpha: .26 * strength),
            t.halo1.withValues(alpha: 0),
          ],
          stops: const [0, .707, 1],
        ).createShader(unit),
    );
  }

  @override
  bool shouldRepaint(_Glow old) => old.t != t || old.breath != breath;
}

class _Orb extends CustomPainter {
  _Orb(this.t, {required this.focused});

  final TalkTokens t;
  final bool focused;

  @override
  void paint(Canvas canvas, Size size) {
    final d = size.width;
    final centre = size.center(Offset.zero);
    final line = d * .034;
    canvas.drawCircle(
      centre,
      (d - line) / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = line
        ..color = focused ? t.focus : t.track,
    );

    final ball = Rect.fromCircle(center: centre, radius: d * .425);
    canvas
      ..drawCircle(
        centre + Offset(0, d * .1),
        ball.width / 2,
        Paint()
          ..color = t.halo0.withValues(alpha: .4)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, d * .1),
      )
      ..drawCircle(
        centre,
        ball.width / 2,
        Paint()
          ..shader = LinearGradient(
            begin: const Alignment(-.4, -1),
            end: const Alignment(.4, 1),
            colors: [t.orb0, t.orb1, t.orb2],
            stops: const [0, .27, 1],
          ).createShader(ball),
      )
      ..save()
      ..clipPath(Path()..addOval(ball));
    _oval(
      canvas,
      ball.topLeft + Offset(ball.width * .42, ball.height * .11),
      Size(ball.width * .5, ball.height * .19),
      const [Color(0xA8FFFFFF), Color(0x00FFFFFF)],
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Orb old) => old.t != t || old.focused != focused;
}

/// The bubble around one message. The row around it, with the time and the
/// delivery arc, belongs to the chat screen.
class MessageBubble extends StatelessWidget {
  /// A message this account sent.
  const MessageBubble.mine({super.key, required this.child})
    : mine = true,
      senderId = null,
      senderName = null,
      showName = false;

  /// A message from somebody else. Turn [showName] off when the chat has only
  /// one other person in it; screen readers hear [senderName] either way.
  const MessageBubble.theirs({
    super.key,
    required String this.senderId,
    required String this.senderName,
    this.showName = true,
    required this.child,
  }) : mine = false;

  /// What screen readers call the sender of [MessageBubble.mine].
  static const String you = 'You';

  final bool mine;
  final String? senderId;
  final String? senderName;
  final bool showName;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    final text = Theme.of(context).textTheme;
    final color = mine ? Colors.white : t.text;
    const round = Radius.circular(TalkRadii.bubble);
    const tail = Radius.circular(TalkRadii.bubbleTail);
    // Sides and colours say who sent it only to those who can see them.
    return Semantics(
      container: true,
      label: senderName ?? you,
      child: DecoratedBox(
        decoration: SurfaceDecoration(
          borderRadius: BorderRadiusDirectional.only(
            topStart: mine ? round : tail,
            topEnd: mine ? tail : round,
            bottomStart: round,
            bottomEnd: round,
          ),
          gradient: mine ? t.mineFill : t.theirsFill,
          borderTop: mine ? const Color(0x5CFFFFFF) : null,
          border: mine ? const Color(0x33FFFFFF) : t.glassBorder,
          shadows: mine
              ? [
                  BoxShadow(
                    color: t.halo0.withValues(alpha: .9),
                    offset: const Offset(0, 14),
                    blurRadius: 28,
                    spreadRadius: -18,
                  ),
                ]
              : SurfaceDecoration.glassShadows(t),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(13, 9, 13, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showName)
                ExcludeSemantics(
                  child: Text(
                    senderName!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleSmall!.copyWith(
                      color: t.nameColor(senderId!),
                    ),
                  ),
                ),
              IconTheme.merge(
                data: IconThemeData(color: color),
                child: DefaultTextStyle.merge(
                  style: text.bodyLarge!.copyWith(color: color),
                  child: child,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A person or a group, as initials on a colour that is theirs everywhere.
///
/// Screen readers hear nothing but the online state: the name is always
/// written next to it.
class TalkAvatar extends StatelessWidget {
  const TalkAvatar({
    super.key,
    required this.userId,
    required this.name,
    this.size = 44,
    this.online = false,
  });

  final String userId;
  final String name;
  final double size;
  final bool online;

  /// The first letters of the first and last word.
  @visibleForTesting
  static String initials(String name) {
    final words = name.trim().split(RegExp(r'\s+'));
    if (words.first.isEmpty) return '?';
    return [
      words.first,
      if (words.length > 1) words.last,
    ].map((word) => word.characters.first.toUpperCase()).join();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    const all = TalkTokens.avatarGradients;
    final (top, bottom) = all[TalkTokens.stableIndex(userId, all.length)];
    final dot = size * .3;
    return Semantics(
      label: online ? 'Here now' : null,
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            DecoratedBox(
              decoration: SurfaceDecoration(
                borderRadius: BorderRadius.circular(size * .36),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [top, bottom],
                ),
                border: const Color(0x4DFFFFFF),
                shadows: const [
                  BoxShadow(
                    color: Color(0x80000000),
                    offset: Offset(0, 6),
                    blurRadius: 14,
                    spreadRadius: -6,
                  ),
                ],
              ),
              child: Center(
                child: ExcludeSemantics(
                  child: Text(
                    initials(name),
                    // The square does not grow with the text size.
                    textScaler: TextScaler.noScaling,
                    maxLines: 1,
                    style: Theme.of(context).textTheme.labelLarge!.copyWith(
                      color: Colors.white,
                      fontSize: size * .36,
                      height: 1.2,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
            if (online)
              PositionedDirectional(
                end: -2,
                bottom: -2,
                width: dot,
                height: dot,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.online,
                    shape: BoxShape.circle,
                    border: Border.all(color: t.sky1, width: 2.5),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
