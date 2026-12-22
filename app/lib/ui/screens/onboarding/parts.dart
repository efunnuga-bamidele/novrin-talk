import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/emblem.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';

/// A page of its own under the sky: one column, with a few words beside it
/// where there is room.
class StartPage extends StatelessWidget {
  const StartPage({
    super.key,
    required this.title,
    required this.children,
    this.lead,
    this.onBack,
    this.canGoBack = true,
  });

  final String title;
  final String? lead;

  /// Null on a page with nothing before it.
  final VoidCallback? onBack;

  /// Whether the button for [onBack] works right now.
  final bool canGoBack;
  final List<Widget> children;

  static const double _wide = 900;

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    final text = Theme.of(context).textTheme;
    return TalkBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= _wide;
              final framed = constraints.maxWidth >= 600;
              // The page keeps the same widgets around it at every size, so
              // turning the phone keeps the keyboard open.
              return Row(
                children: [
                  if (wide) const Expanded(child: _Poster()),
                  Expanded(
                    key: const ValueKey('page'),
                    child: Center(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.all(framed ? 24 : 16),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 440),
                          child: DecoratedBox(
                            decoration: framed
                                ? SurfaceDecoration.glass(
                                    t,
                                    radius: TalkRadii.pane,
                                  )
                                : const BoxDecoration(),
                            child: Padding(
                              padding: EdgeInsets.all(framed ? 28 : 0),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  if (onBack != null)
                                    Align(
                                      alignment: AlignmentDirectional.topStart,
                                      child: IconButton(
                                        tooltip: MaterialLocalizations.of(
                                          context,
                                        ).backButtonTooltip,
                                        onPressed: canGoBack ? onBack : null,
                                        color: t.textSoft,
                                        icon: const BackButtonIcon(),
                                      ),
                                    ),
                                  if (!wide) ...[
                                    Center(
                                      child: TalkEmblem(
                                        size: onBack == null ? 104 : 72,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                  ],
                                  Semantics(
                                    header: true,
                                    child: Text(
                                      title,
                                      textAlign: TextAlign.center,
                                      style: text.headlineMedium,
                                    ),
                                  ),
                                  if (lead != null) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      lead!,
                                      textAlign: TextAlign.center,
                                      style: text.bodyLarge!.copyWith(
                                        color: t.textSoft,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 22),
                                  ...children,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _Poster extends StatelessWidget {
  const _Poster();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          children: [
            const TalkEmblem(size: 148),
            const SizedBox(height: 20),
            Text(
              'Talk with your own people',
              textAlign: TextAlign.center,
              style: text.displaySmall,
            ),
            const SizedBox(height: 10),
            Text(
              'A messenger for family and friends, on a server run by someone you '
              'know.',
              textAlign: TextAlign.center,
              style: text.bodyLarge!.copyWith(color: context.talk.textSoft),
            ),
          ],
        ),
      ),
    );
  }
}

/// Something worth knowing, with an icon.
class Fact extends StatelessWidget {
  const Fact(this.icon, this.text, {super.key});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: context.talk.accentText),
        const SizedBox(width: 12),
        Expanded(
          child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
        ),
      ],
    ),
  );
}

/// A message about the whole page that screen readers say at once.
class Notice extends StatefulWidget {
  const Notice(this.message, {super.key, this.isError = true});

  final String message;
  final bool isError;

  @override
  State<Notice> createState() => _NoticeState();
}

class _NoticeState extends State<Notice> {
  @override
  void initState() {
    super.initState();
    _say();
  }

  @override
  void didUpdateWidget(Notice old) {
    super.didUpdateWidget(old);
    if (old.message != widget.message) _say();
  }

  void _say() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) announce(context, widget.message);
  });

  @override
  Widget build(BuildContext context) {
    final t = context.talk;
    return Semantics(
      container: true,
      liveRegion: !MediaQuery.supportsAnnounceOf(context),
      child: Text(
        widget.message,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyLarge!
            .copyWith(color: widget.isError ? t.dangerText : t.textSoft),
      ),
    );
  }
}

/// Has a screen reader say [message], where the system lets apps do so. The
/// others read live regions, so mark the text as one there.
void announce(BuildContext context, String message) {
  if (!MediaQuery.supportsAnnounceOf(context)) return;
  SemanticsService.sendAnnouncement(
    View.of(context),
    message,
    Directionality.of(context),
    assertiveness: Assertiveness.assertive,
  );
}

/// Asks before everything on this device is deleted. Anything but [action]
/// keeps it.
Future<bool> confirmDeleting(
  BuildContext context, {
  required String title,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      animationStyle: TalkMotion.style(context),
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return AlertDialog(
          scrollable: true,
          constraints: const BoxConstraints(minWidth: 280, maxWidth: 460),
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'This deletes from this device:',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const Fact(
                Icons.forum_outlined,
                'every chat, with its messages and pictures',
              ),
              const Fact(Icons.key_outlined, 'the keys that open them'),
              const Fact(Icons.person_outline, 'your sign-in'),
              const SizedBox(height: 8),
              const Text(
                "Messages that only this device can open are lost for good. "
                "Nobody can bring them back, not even the person who runs the "
                'server. Your account and your other devices stay as they are.',
              ),
            ],
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep everything'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        );
      },
    ) ??
    false;
