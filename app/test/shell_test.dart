import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/ui/shell.dart';
import 'package:novrin_talk/ui/theme/talk_theme.dart';

/// A shell over plain panes, with the state a real app would keep above it.
class _Host extends StatefulWidget {
  const _Host({this.chatOpen = false});

  final bool chatOpen;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late var chatOpen = widget.chatOpen;
  var infoOpen = false;

  var chatId = 'a';

  void openChat() => setState(() => chatOpen = true);
  void switchChat(String id) => setState(() => chatId = id);

  @override
  Widget build(BuildContext context) => TalkShell(
    list: ListView(
      children: [
        const Text('LIST'),
        TextButton(onPressed: openChat, child: const Text('Open chat')),
        for (var i = 0; i < 60; i++) Text('Row $i'),
      ],
    ),
    chatId: chatOpen ? chatId : null,
    chat: chatOpen
        ? Column(
            children: [
              const PaneBackButton(),
              const Text('CHAT'),
              TextButton(
                onPressed: () => setState(() => infoOpen = true),
                child: const Text('Open info'),
              ),
              Expanded(
                child: ListView(
                  key: const Key('messages'),
                  children: [
                    for (var i = 0; i < 90; i++)
                      SizedBox(height: 30, child: Text('Message $i')),
                  ],
                ),
              ),
              const TextField(),
            ],
          )
        : null,
    info: Column(
      children: [
        const PaneBackButton(),
        const Text('INFO'),
        Expanded(
          child: ListView(
            key: const Key('about'),
            children: [
              for (var i = 0; i < 90; i++)
                SizedBox(height: 30, child: Text('Fact $i')),
            ],
          ),
        ),
      ],
    ),
    infoOpen: infoOpen,
    onCloseChat: () => setState(() => chatOpen = false),
    onCloseInfo: () => setState(() => infoOpen = false),
  );
}

void main() {
  Future<void> resize(WidgetTester tester, double width, [double? height]) {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = Size(width, height ?? 800);
    return tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester,
    double width, {
    bool chatOpen = false,
  }) async {
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: talkTheme(TalkStyle.navyTeal, Brightness.dark),
        home: _Host(chatOpen: chatOpen),
      ),
    );
    await resize(tester, width);
  }

  Set<String> panes() => {
    for (final name in ['LIST', 'CHAT', 'INFO'])
      if (find.text(name).hitTestable().evaluate().isNotEmpty) name,
  };

  Future<void> systemBack(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  bool leavesApp(WidgetTester tester) =>
      tester.widget<PopScope<Object?>>(find.byType(PopScope<Object?>)).canPop;

  testWidgets('one, two or three panes by width', (tester) async {
    await open(tester, 400, chatOpen: true);
    for (final (width, expected) in [
      (400.0, {'CHAT'}),
      (599.0, {'CHAT'}),
      (600.0, {'LIST', 'CHAT'}),
      (800.0, {'LIST', 'CHAT'}),
      (1099.0, {'LIST', 'CHAT'}),
      (1100.0, {'LIST', 'CHAT', 'INFO'}),
      (1200.0, {'LIST', 'CHAT', 'INFO'}),
    ]) {
      await resize(tester, width);
      expect(panes(), expected, reason: 'at $width');
      expect(tester.takeException(), isNull, reason: 'at $width');
    }
  });

  testWidgets('panes stand side by side without overlapping', (tester) async {
    await open(tester, 1100, chatOpen: true);
    final list = tester.getRect(find.text('LIST'));
    final chat = tester.getRect(find.byKey(const Key('messages')));
    final info = tester.getRect(find.text('INFO'));
    expect(list.right, lessThan(chat.left));
    expect(chat.right, lessThan(info.left));
    expect(chat.width, greaterThan(400));
  });

  testWidgets('without a chat only the list has something to show', (
    tester,
  ) async {
    await open(tester, 400);
    expect(panes(), {'LIST'});
    expect(find.text(TalkShell.noChat).hitTestable(), findsNothing);
    for (final width in [800.0, 1200.0]) {
      await resize(tester, width);
      expect(panes(), {'LIST'});
      expect(find.text(TalkShell.noChat).hitTestable(), findsOneWidget);
    }
  });

  group('one pane', () {
    testWidgets('system back goes from info to chat to list to out', (
      tester,
    ) async {
      await open(tester, 400);
      expect(leavesApp(tester), isTrue);

      await tester.tap(find.text('Open chat'));
      await tester.pumpAndSettle();
      expect(panes(), {'CHAT'});
      await tester.tap(find.text('Open info'));
      await tester.pumpAndSettle();
      expect(panes(), {'INFO'});
      expect(leavesApp(tester), isFalse);

      await systemBack(tester);
      expect(panes(), {'CHAT'});
      expect(leavesApp(tester), isFalse);
      await systemBack(tester);
      expect(panes(), {'LIST'});
      expect(leavesApp(tester), isTrue);
    });

    testWidgets('so does the back button', (tester) async {
      await open(tester, 400, chatOpen: true);
      final back = find.byTooltip('Back').hitTestable();
      await tester.tap(find.text('Open info'));
      await tester.pumpAndSettle();
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(panes(), {'CHAT'});
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(panes(), {'LIST'});
    });

    testWidgets('the list keeps its place while a chat is open', (
      tester,
    ) async {
      await open(tester, 400);
      await tester.drag(find.text('Row 5'), const Offset(0, -300));
      await tester.pumpAndSettle();
      final before = tester.getTopLeft(find.text('Row 20'));
      expect(before.dy, lessThan(300));
      tester.state<_HostState>(find.byType(_Host)).openChat();
      await tester.pumpAndSettle();
      expect(panes(), {'CHAT'});
      await systemBack(tester);
      expect(tester.getTopLeft(find.text('Row 20')), before);
    });
  });

  testWidgets('two panes put info in place of the list, and back again', (
    tester,
  ) async {
    await open(tester, 800, chatOpen: true);
    expect(find.byTooltip('Back').hitTestable(), findsNothing);
    expect(leavesApp(tester), isTrue);

    await tester.tap(find.text('Open info'));
    await tester.pumpAndSettle();
    expect(panes(), {'CHAT', 'INFO'});
    expect(find.byTooltip('Back').hitTestable(), findsOneWidget);
    await systemBack(tester);
    expect(panes(), {'LIST', 'CHAT'});
  });

  testWidgets('three panes need no back', (tester) async {
    await open(tester, 1200, chatOpen: true);
    expect(find.byTooltip('Back').hitTestable(), findsNothing);
    expect(leavesApp(tester), isTrue);
  });

  testWidgets('resizing and rotating keep the chat, its place and its draft', (
    tester,
  ) async {
    await open(tester, 1200, chatOpen: true);
    await tester.enterText(find.byType(TextField), 'Half a thou');
    final scroll = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byKey(const Key('messages')),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    scroll.jumpTo(900);
    await tester.pump();

    for (final (width, height) in [
      (800.0, 1060.0),
      (400.0, 860.0),
      (860.0, 400.0),
      (400.0, 860.0),
      (1200.0, 800.0),
    ]) {
      await resize(tester, width, height);
      expect(panes(), contains('CHAT'));
      expect(find.text('Half a thou').hitTestable(), findsOneWidget);
      final now = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byKey(const Key('messages')),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      expect(now.pixels, 900, reason: 'at $width by $height');
      expect(
        tester
            .state<EditableTextState>(find.byType(EditableText))
            .widget
            .focusNode
            .hasFocus,
        isTrue,
        reason: 'still typing at $width by $height',
      );
    }
  });

  for (final (name, width) in [
    ('one', 400.0),
    ('two', 800.0),
    ('three', 1200.0),
  ]) {
    testWidgets('a draft stays with its chat on $name panes', (tester) async {
      await open(tester, width, chatOpen: true);
      await tester.enterText(find.byType(TextField), 'for A only');
      tester.state<_HostState>(find.byType(_Host)).switchChat('b');
      await tester.pumpAndSettle();
      expect(find.text('for A only', skipOffstage: false), findsNothing);
    });
  }

  testWidgets('info keeps its place for the same chat only', (tester) async {
    ScrollPosition about() => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byKey(const Key('about'), skipOffstage: false),
            matching: find.byType(Scrollable, skipOffstage: false),
            skipOffstage: false,
          ),
        )
        .position;
    Future<void> showInfo() async {
      await tester.tap(find.text('Open info'));
      await tester.pumpAndSettle();
    }

    await open(tester, 400, chatOpen: true);
    await showInfo();
    about().jumpTo(600);
    await tester.pump();

    await systemBack(tester);
    await showInfo();
    expect(about().pixels, 600, reason: 'hidden and shown');
    for (final (width, height) in [(860.0, 400.0), (400.0, 860.0)]) {
      await resize(tester, width, height);
      expect(about().pixels, 600, reason: 'rotated to $width by $height');
    }

    tester.state<_HostState>(find.byType(_Host)).switchChat('b');
    await tester.pumpAndSettle();
    expect(about().pixels, 0, reason: 'another chat');
  });

  testWidgets("a chat never starts at another chat's place", (tester) async {
    Future<void> show(String id) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: talkTheme(TalkStyle.navyTeal, Brightness.dark),
          home: TalkShell(
            list: const SizedBox(),
            chatId: id,
            chat: Column(
              children: [
                Expanded(
                  child: ListView(
                    // The same in every chat, as the chat screen would have it.
                    key: const PageStorageKey('messages'),
                    children: [
                      for (var i = 0; i < 90; i++)
                        SizedBox(height: 30, child: Text('Message $i')),
                    ],
                  ),
                ),
                const TextField(),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    ScrollPosition position(Type inside) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(inside),
            matching: find.byType(Scrollable),
          ),
        )
        .position;

    await show('a');
    position(ListView).jumpTo(600);
    await tester.pumpAndSettle();
    await show('b');
    expect(position(ListView).pixels, 0);
    await show('a');
    // The message field has no key of its own and must not take the place of
    // something else in the chat.
    expect(position(TextField).pixels, 0);
  });

  testWidgets('Tab finishes one pane before the next', (tester) async {
    addTearDown(tester.view.reset);
    Widget pane(String name) => Column(
      children: [
        for (var i = 0; i < 3; i++)
          TextButton(
            focusNode: FocusNode(debugLabel: '$name$i'),
            onPressed: () {},
            child: Text('$name$i'),
          ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: talkTheme(TalkStyle.navyTeal, Brightness.dark),
        home: TalkShell(
          list: pane('list'),
          chatId: 'a',
          chat: pane('chat'),
          info: pane('info'),
        ),
      ),
    );
    await resize(tester, 1200);
    final visited = <String?>[];
    for (var i = 0; i < 9; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      visited.add(FocusManager.instance.primaryFocus?.debugLabel);
    }
    expect(visited, [
      for (final name in ['list', 'chat', 'info'])
        for (var i = 0; i < 3; i++) '$name$i',
    ]);
  });

  testWidgets('a covered pane takes no focus and draws no frames', (
    tester,
  ) async {
    await open(tester, 400, chatOpen: true);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.tap(find.text('Open info'));
    await tester.pumpAndSettle();
    final field = tester.state<EditableTextState>(
      find.byType(EditableText, skipOffstage: false),
    );
    expect(field.widget.focusNode.hasFocus, isFalse);
    expect(TickerMode.valuesOf(field.context).enabled, isFalse);
  });
}
