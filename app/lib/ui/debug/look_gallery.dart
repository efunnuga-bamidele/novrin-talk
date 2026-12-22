import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/settings.dart';
import '../../core/tick.dart';
import '../shell.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import '../theme/tick_arc.dart';

/// Every part of the look with made-up people in it, to judge by eye.
///
/// Debug builds only: `main.dart` is the one place that may refer to it, behind
/// `kDebugMode`, so that release builds leave it out. `test/release_test.dart`
/// checks that they do.
class LookGallery extends StatefulWidget {
  const LookGallery({super.key, this.chatOpen = false});

  final bool chatOpen;

  /// Only here, so the release check has something to look for.
  static const String sampleMessage = 'Save me the seat by the water!';

  @override
  State<LookGallery> createState() => _LookGalleryState();
}

class _LookGalleryState extends State<LookGallery> {
  late var _chatOpen = widget.chatOpen;
  var _infoOpen = false;

  @override
  Widget build(BuildContext context) => TalkShell(
    list: _List(onOpen: () => setState(() => _chatOpen = true)),
    chatId: _chatOpen ? 'marlow' : null,
    chat: _chatOpen
        ? _Chat(onInfo: () => setState(() => _infoOpen = !_infoOpen))
        : null,
    info: const _Info(),
    infoOpen: _infoOpen,
    onCloseChat: () => setState(() => _chatOpen = false),
    onCloseInfo: () => setState(() => _infoOpen = false),
  );
}

String _id(String name) => '@$name:talk.example.org';

/// Whether there is too little room for words beside icons, because the pane is
/// narrow or the text is large.
bool _tight(BuildContext context, double width, double needed) =>
    width / (MediaQuery.textScalerOf(context).scale(14) / 14) < needed;

class _Emblem extends StatelessWidget {
  const _Emblem(this.icon, {this.size = 44});

  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    return Container(
      width: size,
      height: size,
      decoration: SurfaceDecoration(
        borderRadius: BorderRadius.circular(size * .32),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [t.emblem0, t.emblem1, t.emblem2],
          stops: const [0, .45, 1],
        ),
        border: const Color(0x66FFFFFF),
        shadows: [
          BoxShadow(
            color: t.halo1.withValues(alpha: .45),
            offset: Offset(0, size * .1),
            blurRadius: size * .4,
            spreadRadius: -size * .08,
          ),
        ],
      ),
      child: Icon(icon, color: Colors.white, size: size * .6),
    );
  }
}

class _Count extends StatelessWidget {
  const _Count(this.text, {this.onHero = false});

  final String text;
  final bool onHero;

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: onHero ? Colors.white : null,
        gradient: onHero ? null : t.mineFill,
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall!
            .copyWith(color: onHero ? t.hero1 : Colors.white),
      ),
    );
  }
}

class _Stack extends StatelessWidget {
  const _Stack(this.names);

  final List<String> names;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    label: names.join(', '),
    child: SizedBox(
      width: 30 + 20.0 * (names.length - 1),
      height: 30,
      child: Stack(
        children: [
          for (final (i, name) in names.indexed)
            PositionedDirectional(
              start: 20.0 * i,
              child: TalkAvatar(
                userId: _id(name.toLowerCase()),
                name: name,
                size: 30,
              ),
            ),
        ],
      ),
    ),
  );
}

class _Section extends StatelessWidget {
  const _Section(this.title, [this.count]);

  final String title;
  final int? count;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelMedium!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Row(
        children: [
          Expanded(child: Text(title, style: style)),
          if (count case final count?)
            Text(
              '$count',
              style: style.copyWith(color: context.talk.textFaint),
            ),
        ],
      ),
    );
  }
}

class _List extends ConsumerWidget {
  const _List({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.talk;
    final text = Theme.of(context).textTheme;
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);

    Widget row(
      Widget face,
      String name,
      String time,
      String preview, {
      Tick? tick,
      int unread = 0,
    }) => InkWell(
      onTap: onOpen,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        // With large text in a narrow pane there is no room for the time at
        // the side, so it goes under the preview.
        child: LayoutBuilder(
          builder: (context, constraints) {
            final below = _tight(context, constraints.maxWidth, 150);
            final when = Text(time, style: text.bodySmall);
            return Row(
              children: [
                face,
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleMedium,
                      ),
                      Row(
                        children: [
                          if (tick != null) ...[
                            TickArc(tick, width: 26),
                            const SizedBox(width: 6),
                          ],
                          Expanded(
                            child: Text(
                              preview,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tick == Tick.failed
                                  ? text.bodyMedium!.copyWith(
                                      color: t.dangerText,
                                      fontWeight: FontWeight.w600,
                                    )
                                  : text.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                      if (below)
                        Wrap(
                          spacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [when, if (unread > 0) _Count('$unread')],
                        ),
                    ],
                  ),
                ),
                if (!below) ...[
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      when,
                      // Keeps the time level with the name when there is no count.
                      if (unread > 0)
                        _Count('$unread')
                      else
                        const SizedBox(height: 22),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );

    Widget tile(
      String name,
      String preview,
      Widget end, {
      bool online = false,
    }) => Expanded(
      child: GlassCard(
        padding: EdgeInsets.zero,
        child: InkWell(
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TalkAvatar(
                      userId: _id(name.split(' ').first.toLowerCase()),
                      name: name,
                      size: 42,
                      online: online,
                    ),
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.topEnd,
                        child: end,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleMedium,
                ),
                Text(
                  preview,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
      child: Row(
        children: [
          const _Emblem(Icons.shield_rounded, size: 38),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Novrin Talk',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleLarge,
                ),
                Row(
                  children: [
                    Icon(Icons.circle, size: 8, color: t.online),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        'talk.example.org',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          PopupMenuButton<VoidCallback>(
            tooltip: 'Look',
            popUpAnimationStyle: TalkMotion.style(context),
            icon: const Icon(Icons.tune_rounded),
            onSelected: (change) => change(),
            itemBuilder: (context) => [
              for (final style in TalkStyle.values)
                CheckedPopupMenuItem(
                  value: () => notifier.setStyle(style),
                  checked: settings.style == style,
                  child: Text(style.label),
                ),
              const PopupMenuDivider(),
              for (final mode in ThemeMode.values)
                CheckedPopupMenuItem(
                  value: () => notifier.setThemeMode(mode),
                  checked: settings.themeMode == mode,
                  child: Text(mode.name),
                ),
            ],
          ),
        ],
      ),
    );

    final hero = DecoratedBox(
      decoration: SurfaceDecoration(
        borderRadius: BorderRadius.circular(TalkRadii.hero),
        gradient: t.heroFill,
        border: t.emblem0.withValues(alpha: .42),
        shadows: [
          BoxShadow(
            color: t.halo0.withValues(alpha: .7),
            offset: const Offset(0, 16),
            blurRadius: 34,
            spreadRadius: -20,
          ),
        ],
      ),
      child: Material(
        type: MaterialType.transparency,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(TalkRadii.hero),
        child: InkWell(
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: Colors.white),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Marlow family',
                              style: text.headlineSmall!.copyWith(
                                color: Colors.white,
                              ),
                            ),
                            Text(
                              'Nana Ife is typing',
                              style: text.bodyMedium!.copyWith(
                                color: Colors.white,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const _Emblem(Icons.home_outlined, size: 50),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text.rich(
                    const TextSpan(
                      children: [
                        TextSpan(
                          text: 'Juno: ',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        TextSpan(text: 'Listen, the owls are back'),
                      ],
                    ),
                    style: text.bodyLarge!.copyWith(color: Colors.white),
                  ),
                  const SizedBox(height: 12),
                  const Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _Stack(['Nana', 'Tobias', 'Juno', 'Wren']),
                      Flexible(child: _Count('1 new', onHero: true)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return Column(
      children: [
        header,
        Expanded(
          child: Stack(
            children: [
              ListView(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 130),
                children: [
                  hero,
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      tile(
                        'Nana Ife',
                        'Call me later?',
                        const _Count('1'),
                        online: true,
                      ),
                      const SizedBox(width: 10),
                      tile(
                        'Tobias',
                        'Keys on the hook',
                        Text('17:20', style: text.bodySmall),
                      ),
                    ],
                  ),
                  const _Section('Earlier'),
                  GlassCard(
                    padding: EdgeInsets.zero,
                    child: Column(
                      children: [
                        row(
                          TalkAvatar(userId: _id('ravi'), name: 'Ravi Anand'),
                          'Ravi Anand',
                          '16:04',
                          'See you Saturday',
                          tick: Tick.read,
                        ),
                        const Divider(),
                        row(
                          const _Emblem(Icons.eco_outlined),
                          'Allotment crew',
                          '14:31',
                          'Wren: The beans are up!',
                          unread: 2,
                        ),
                        const Divider(),
                        row(
                          TalkAvatar(
                            userId: _id('juno'),
                            name: 'Juno',
                            online: true,
                          ),
                          'Juno',
                          '12:10',
                          'Got your charger',
                          tick: Tick.delivered,
                        ),
                        const Divider(),
                        row(
                          const _Emblem(Icons.sports_soccer_rounded),
                          'Sunday football',
                          '09:46',
                          'Not sent. Retry',
                          tick: Tick.failed,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const PositionedDirectional(
                start: 0,
                end: 0,
                bottom: 0,
                child: _Dock(),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Dock extends StatelessWidget {
  const _Dock();

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    return LayoutBuilder(
      builder: (context, constraints) {
        final tight = _tight(context, constraints.maxWidth, 290);
        Widget pill(IconData icon, String label) => tight
            ? IconButton.outlined(
                onPressed: () {},
                tooltip: label,
                style: IconButton.styleFrom(
                  backgroundColor: t.bar0,
                  side: BorderSide(color: t.glassBorder),
                  minimumSize: const Size.square(48),
                ),
                icon: Icon(icon),
              )
            : OutlinedButton.icon(
                onPressed: () {},
                style: OutlinedButton.styleFrom(
                  backgroundColor: t.bar0,
                  side: BorderSide(color: t.glassBorder),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  shape: const StadiumBorder(),
                ),
                icon: Icon(icon, size: 18),
                label: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              );
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                t.sky2.withValues(alpha: 0),
                t.sky2.withValues(alpha: .88),
              ],
              stops: const [0, .62],
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 22, 12, 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(child: pill(Icons.search_rounded, 'Find')),
                const SizedBox(width: 10),
                OrbButton(
                  label: 'New chat',
                  size: constraints.maxWidth < 320 ? 78 : 84,
                  onPressed: () {},
                  child: const Text('New\nchat'),
                ),
                const SizedBox(width: 10),
                Flexible(child: pill(Icons.headset_mic_outlined, 'Calls')),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Chat extends StatelessWidget {
  const _Chat({required this.onInfo});

  final VoidCallback onInfo;

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    final text = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    final line = t.accentText.withValues(alpha: .4);

    Widget foot(String time, [Tick? tick, String? label]) => Padding(
      padding: const EdgeInsets.fromLTRB(5, 4, 5, 0),
      child: Wrap(
        spacing: 7,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(time, style: text.bodySmall),
          if (tick != null) TickArc(tick),
          if (label != null) Text(label, style: text.bodySmall),
        ],
      ),
    );
    Widget mine(Widget child, Widget foot) => Padding(
      padding: const EdgeInsetsDirectional.only(start: 48, bottom: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          MessageBubble.mine(child: child),
          foot,
        ],
      ),
    );
    Widget theirs(String name, Widget child, Widget foot) => Padding(
      padding: const EdgeInsetsDirectional.only(end: 40, bottom: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TalkAvatar(userId: _id(name.toLowerCase()), name: name, size: 30),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                MessageBubble.theirs(
                  senderId: _id(name.toLowerCase()),
                  senderName: name,
                  child: child,
                ),
                foot,
              ],
            ),
          ),
        ],
      ),
    );

    final messages = [
      Center(child: Text('Today', style: text.labelMedium)),
      const SizedBox(height: 9),
      theirs(
        'Tobias',
        const Text(
          'Cabin is booked for the long weekend. All the details are in here.',
        ),
        foot('16:52'),
      ),
      theirs('Nana', const Text('Good morning from the dock'), foot('17:15')),
      mine(
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 3, bottom: 6),
              padding: const EdgeInsets.fromLTRB(11, 6, 11, 7),
              decoration: BoxDecoration(
                color: const Color(0x33000000),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: 'Nana Ife\n',
                      style: text.titleSmall!.copyWith(color: Colors.white),
                    ),
                    const TextSpan(text: 'Good morning from the dock'),
                  ],
                ),
                style: text.bodyMedium!.copyWith(color: Colors.white),
              ),
            ),
            const Text(LookGallery.sampleMessage),
          ],
        ),
        foot('17:18', Tick.read, 'Read by 4'),
      ),
      theirs(
        'Tobias',
        const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.key_rounded, size: 20),
            SizedBox(width: 9),
            Flexible(child: Text('Waiting for this message’s key')),
          ],
        ),
        foot('18:21'),
      ),
      mine(
        const Text('Dinner is at six. Bring a jumper, it gets cold out there.'),
        foot('Edited, 18:34', Tick.delivered, 'Delivered'),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 11),
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              Expanded(child: Divider(color: line)),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth - 40,
                ),
                child: Text(
                  'New since you looked',
                  textAlign: TextAlign.center,
                  style: text.labelMedium,
                ),
              ),
              Expanded(child: Divider(color: line)),
            ],
          ),
        ),
      ),
      theirs('Juno', const Text('Listen, the owls are back'), foot('18:40')),
      mine(const Text('On my way'), foot('18:41', Tick.sending, 'Sending')),
    ];

    final header = LayoutBuilder(
      builder: (context, constraints) {
        final tight = _tight(context, constraints.maxWidth, 330);
        return Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
          child: GlassBar(
            child: Row(
              children: [
                const PaneBackButton(),
                Expanded(
                  child: InkWell(
                    onTap: onInfo,
                    borderRadius: BorderRadius.circular(TalkRadii.control),
                    child: Row(
                      children: [
                        if (constraints.maxWidth > 420) ...[
                          const _Emblem(Icons.home_outlined, size: 42),
                          const SizedBox(width: 12),
                        ] else
                          const SizedBox(width: 4),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Marlow family',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.titleLarge,
                              ),
                              Text(
                                '5 people, 3 here now',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodySmall,
                              ),
                            ],
                          ),
                        ),
                        if (!_tight(context, constraints.maxWidth, 390))
                          const _Stack(['Nana', 'Tobias', 'Juno']),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (tight)
                  IconButton(
                    onPressed: () {},
                    tooltip: 'Call',
                    icon: const Icon(Icons.headset_mic_outlined),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: () {},
                    icon: const Icon(Icons.headset_mic_outlined, size: 18),
                    label: const Text('Call'),
                  ),
              ],
            ),
          ),
        );
      },
    );

    final composer = Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: GlassBar(
        radius: TalkRadii.composer,
        padding: const EdgeInsetsDirectional.fromSTEB(8, 6, 10, 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    style: text.bodyLarge,
                    decoration: const InputDecoration(
                      hintText: 'Say something to everyone',
                      hintMaxLines: 1,
                      filled: false,
                      isDense: true,
                      contentPadding: EdgeInsets.fromLTRB(10, 10, 10, 4),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                  Row(
                    children: [
                      for (final (icon, label) in const [
                        (Icons.add_rounded, 'Add a file'),
                        (Icons.image_outlined, 'Add a photo'),
                        (Icons.mood_rounded, 'Reactions and faces'),
                        (Icons.mic_none_rounded, 'Record a voice note'),
                      ])
                        Flexible(
                          child: IconButton(
                            onPressed: () {},
                            tooltip: label,
                            icon: Icon(icon, size: 21),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            OrbButton(
              label: 'Send',
              size: 62,
              onPressed: () {},
              child: const Icon(Icons.redo_rounded),
            ),
          ],
        ),
      ),
    );

    // The bar is the taller of its button and two lines of text.
    final words = scaler.scale(17) * 22 / 17 + scaler.scale(12) * 16 / 12;
    final headerHeight = 10 + 16 + (words > 48 ? words : 48.0);
    return Scaffold(
      backgroundColor: Colors.transparent,
      extendBody: true,
      extendBodyBehindAppBar: true,
      appBar: PreferredSize(
        preferredSize: Size.fromHeight(headerHeight),
        child: header,
      ),
      bottomNavigationBar: composer,
      body: Builder(
        builder: (context) {
          // The Scaffold reports how much of the body its two bars cover.
          final bars = MediaQuery.paddingOf(context);
          return ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
              stops: [
                8 / rect.height,
                56 / rect.height,
                1 - 92 / rect.height,
                1 - 30 / rect.height,
              ],
            ).createShader(rect),
            child: ListView(
              reverse: true,
              padding: EdgeInsets.fromLTRB(
                12,
                bars.top + 12,
                12,
                bars.bottom + 8,
              ),
              children: messages.reversed.toList(),
            ),
          );
        },
      ),
    );
  }
}

class _Info extends StatelessWidget {
  const _Info();

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    final text = Theme.of(context).textTheme;

    Widget person(String name, String state, {bool admin = false}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
      child: Row(
        children: [
          TalkAvatar(
            userId: _id(name.split(' ').first.toLowerCase()),
            name: name,
            size: 36,
            online: state == 'Here now',
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleMedium,
                ),
                Text(state, style: text.bodyMedium),
              ],
            ),
          ),
          if (admin)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: ShapeDecoration(
                shape: const StadiumBorder(),
                color: t.selection,
              ),
              child: Text(
                'Admin',
                style: text.labelSmall!.copyWith(color: t.text),
              ),
            ),
        ],
      ),
    );
    Widget action(IconData icon, String label) => Expanded(
      child: GlassCard(
        padding: EdgeInsets.zero,
        child: InkWell(
          onTap: () {},
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 11),
            child: Column(
              children: [
                Icon(icon, color: t.text),
                const SizedBox(height: 5),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelLarge!.copyWith(fontSize: 13),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 16, 6),
          child: Row(
            children: [
              const PaneBackButton(),
              const SizedBox(width: 8),
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text('About this chat', style: text.titleLarge),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              const Center(child: _Emblem(Icons.home_outlined, size: 84)),
              const SizedBox(height: 20),
              Text(
                'Marlow family',
                textAlign: TextAlign.center,
                style: text.headlineSmall,
              ),
              Text(
                '5 people on talk.example.org',
                textAlign: TextAlign.center,
                style: text.bodyMedium,
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  action(Icons.headset_mic_outlined, 'Call'),
                  const SizedBox(width: 8),
                  action(Icons.notifications_none_rounded, 'Quiet'),
                  const SizedBox(width: 8),
                  action(Icons.group_outlined, 'Invite'),
                ],
              ),
              const _Section('Admins', 2),
              GlassCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    person('Ada Marlow', '@ada', admin: true),
                    const Divider(),
                    person('Nana Ife', 'Here now', admin: true),
                  ],
                ),
              ),
              const _Section('Members', 3),
              GlassCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    person('Tobias Marlow', '@tobias'),
                    const Divider(),
                    person('Juno Marlow', 'Here now'),
                    const Divider(),
                    person('Wren Marlow', 'Here now'),
                  ],
                ),
              ),
              const _Section('What the arcs mean'),
              GlassCard(
                child: Column(
                  children: [
                    for (final tick in Tick.values)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 5),
                        child: Row(
                          children: [
                            ExcludeSemantics(child: TickArc(tick, width: 36)),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: '${tick.label}. ',
                                      style: TextStyle(
                                        color: t.text,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    TextSpan(text: tick.meaning),
                                  ],
                                ),
                                style: text.bodyMedium,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
