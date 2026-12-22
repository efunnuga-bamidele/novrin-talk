import 'package:material_ui/material_ui.dart';

import 'theme/glass.dart';
import 'theme/tokens.dart';

/// Lays out the chat list, the open chat and the page about it: one at a time
/// on a phone, two beside each other from 600 wide, all three from 1100.
///
/// The caller keeps what is open; the shell says when to close it. The panes
/// stay mounted across every size, so a chat keeps its place and its draft
/// when the window is resized or the phone is turned.
class TalkShell extends StatelessWidget {
  const TalkShell({
    super.key,
    required this.list,
    required this.chatId,
    this.chat,
    this.info,
    this.infoOpen = false,
    this.onCloseChat,
    this.onCloseInfo,
  }) : assert((chatId == null) == (chat == null));

  final Widget list;

  /// Which chat is open, or null when none is. [chat] and [info] keep their
  /// state for as long as this stays the same and start afresh when it
  /// changes, so a draft never follows into another chat.
  final String? chatId;

  /// The open chat; null exactly when [chatId] is.
  final Widget? chat;

  /// About the open chat. Three panes always show it.
  final Widget? info;

  /// Whether [info] is wanted where there is no room for a third pane: over
  /// the chat on one pane, in place of the list on two.
  final bool infoOpen;

  /// Called by the back button and the system's back.
  final VoidCallback? onCloseChat;
  final VoidCallback? onCloseInfo;

  static const double twoPanes = 600;
  static const double threePanes = 1100;
  static const String noChat = 'Choose a chat to read it here.';

  static const double _gap = 12;

  @override
  Widget build(BuildContext context) => TalkBackdrop(
    child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final one = width < twoPanes;
        final three = width >= threePanes;
        final open = chatId != null;
        final hasInfo = open && info != null;
        final infoCovers = hasInfo && infoOpen && !three;
        final back = infoCovers
            ? onCloseInfo
            : one && open
            ? onCloseChat
            : null;

        final listWidth = three ? 308.0 : (width * .37).clamp(240.0, 296.0);
        final infoWidth = three ? 304.0 : (width * .4).clamp(240.0, 316.0);

        // Every pane keeps the same widgets around it at every size; only
        // their values change. Another widget in between would throw away the
        // state of the pane.
        return PopScope<Object?>(
          canPop: back == null,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) back?.call();
          },
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: SafeArea(
              child: Padding(
                padding: EdgeInsets.all(one ? 0 : _gap),
                child: Stack(
                  children: [
                    PositionedDirectional(
                      key: const ValueKey('list'),
                      top: 0,
                      bottom: 0,
                      start: 0,
                      end: one ? 0 : null,
                      width: one ? null : listWidth,
                      child: _Pane(
                        visible: three || !(one ? open : infoCovers),
                        framed: !one,
                        back: null,
                        child: list,
                      ),
                    ),
                    PositionedDirectional(
                      key: const ValueKey('chat'),
                      top: 0,
                      bottom: 0,
                      start: one || infoCovers ? 0 : listWidth + _gap,
                      end: !one && hasInfo && (three || infoCovers)
                          ? infoWidth + _gap
                          : 0,
                      child: _Pane(
                        visible: !one || (open && !infoCovers),
                        framed: !one,
                        back: one ? onCloseChat : null,
                        child: open
                            ? KeyedSubtree(
                                key: PageStorageKey('chat $chatId'),
                                child: chat!,
                              )
                            : const _NoChat(),
                      ),
                    ),
                    PositionedDirectional(
                      key: const ValueKey('info'),
                      top: 0,
                      bottom: 0,
                      start: one ? 0 : null,
                      end: 0,
                      width: one ? null : infoWidth,
                      child: _Pane(
                        visible: hasInfo && (three || infoOpen),
                        framed: !one,
                        back: three ? null : onCloseInfo,
                        // Mounted while hidden too, to keep its place.
                        child: hasInfo
                            ? KeyedSubtree(
                                key: PageStorageKey('info $chatId'),
                                child: info!,
                              )
                            : const SizedBox(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _Pane extends StatelessWidget {
  const _Pane({
    required this.visible,
    required this.framed,
    required this.back,
    required this.child,
  });

  /// A hidden pane stays mounted, but takes no focus and draws no frames.
  final bool visible;

  /// Phones have no glass around the pane: it is the whole screen.
  final bool framed;
  final VoidCallback? back;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = TalkMotion.duration(context, TalkMotion.pane);
    final corners = BorderRadius.circular(framed ? TalkRadii.pane : 0);
    return Offstage(
      offstage: !visible,
      child: AnimatedSlide(
        offset: Offset(visible ? 0 : .06, 0),
        duration: duration,
        curve: TalkMotion.ease,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: duration,
          curve: TalkMotion.ease,
          child: TickerMode(
            enabled: visible,
            child: ExcludeFocus(
              excluding: !visible,
              child: DecoratedBox(
                decoration: framed
                    ? SurfaceDecoration.glass(
                        context.talk,
                        radius: TalkRadii.pane,
                      )
                    : SurfaceDecoration(borderRadius: corners),
                child: ClipRRect(
                  borderRadius: corners,
                  clipBehavior: framed ? Clip.antiAlias : Clip.none,
                  // Tab finishes one pane before it goes on to the next.
                  child: FocusTraversalGroup(
                    child: _PaneBack(back: back, child: child),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NoChat extends StatelessWidget {
  const _NoChat();

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(
        TalkShell.noChat,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyLarge!
            .copyWith(color: context.talk.textSoft),
      ),
    ),
  );
}

class _PaneBack extends InheritedWidget {
  const _PaneBack({required this.back, required super.child});

  final VoidCallback? back;

  @override
  bool updateShouldNotify(_PaneBack old) => old.back != back;
}

/// Goes in the header of a chat or its info page. Takes no room where the
/// panes stand side by side and there is nothing to go back to.
class PaneBackButton extends StatelessWidget {
  const PaneBackButton({super.key});

  @override
  Widget build(BuildContext context) {
    final back = context.dependOnInheritedWidgetOfExactType<_PaneBack>()?.back;
    if (back == null) return const SizedBox.shrink();
    return IconButton(
      onPressed: back,
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      icon: const Icon(Icons.arrow_back_rounded),
    );
  }
}
