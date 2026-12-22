import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:novrin_talk/core/store.dart';
import 'package:novrin_talk/core/talk_client.dart';
import 'package:novrin_talk/ui/shell.dart';
import 'package:novrin_talk/ui/theme/glass.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_session.dart';
import 'support/talk_app.dart';

const server = 'talk.example.org';
const registered = 'register maple ada longenough Ada Marlow';

void main() {
  late FakeSession session;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    session = FakeSession();
  });

  Future<void> start(
    WidgetTester tester, {
    FakeSource? source,
    String offered = server,
    Size size = const Size(400, 860),
    double scale = 1,
  }) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      await talkApp(
        source: source ?? FakeSource(session: session),
        offeredServer: offered,
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration!.labelText == label,
  );
  String typed(WidgetTester tester, String label) =>
      tester.widget<TextField>(field(label)).controller!.text;

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> tapText(WidgetTester tester, String text) =>
      tap(tester, find.text(text));
  Finder orb() => find.byType(OrbButton);

  Future<void> fillCreate(WidgetTester tester) async {
    await tapText(tester, 'Join with an invite code');
    await tester.enterText(field('Invite code'), 'maple');
    await tester.enterText(field('Username'), 'Ada');
    await tester.enterText(field('Display name'), 'Ada Marlow');
    await tester.enterText(field('Password'), 'longenough');
  }

  void expectAllKept(WidgetTester tester) {
    expect(typed(tester, 'Invite code'), 'maple');
    expect(typed(tester, 'Username'), 'ada');
    expect(typed(tester, 'Display name'), 'Ada Marlow');
    expect(typed(tester, 'Password'), 'longenough');
  }

  group('start-up', () {
    testWidgets('shows a first frame before the store is open', (tester) async {
      final app = await talkApp(source: FakeSource(session: session));
      await tester.pumpWidget(app);
      expect(find.text('Opening your messages'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Join with an invite code'), findsOneWidget);
    });

    testWidgets('a signed-in user gets in without asking the server', (
      tester,
    ) async {
      session.stored = SessionState.signedIn;
      final source = FakeSource(session: session);
      await start(tester, source: source);
      expect(find.byType(TalkShell), findsOneWidget);
      expect(session.calls, ['restore']);
      expect(source.opened, 1);
    });

    testWidgets('the session is closed with the app, and when it is quit', (
      tester,
    ) async {
      await start(tester);
      final answer = await tester.binding.handleRequestAppExit();
      expect(answer, AppExitResponse.exit);
      expect(session.calls, ['restore', 'dispose']);

      session.calls.clear();
      await tester.pumpWidget(const SizedBox());
      await start(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(session.calls, ['restore', 'dispose']);
    });

    for (final (problem, words) in <(Object, String)>[
      (const StoreInUse(), 'already running'),
      (const KeystoreUnavailable(), 'password store'),
      (const StoreNotEncrypted(), "can't encrypt messages"),
      (const EncryptionUnavailable(), "Encryption doesn't work"),
      (Exception('disk'), 'free space'),
    ]) {
      testWidgets('${problem.runtimeType}: only trying again', (tester) async {
        final source = FakeSource(
          session: session,
          opens: [problem, problem, null],
        );
        await start(tester, source: source);
        expect(find.textContaining(words), findsOneWidget);
        await tapText(tester, 'Try again');
        expect(find.text('Start afresh'), findsNothing);
        await tapText(tester, 'Try again');
        expect(find.text('Join with an invite code'), findsOneWidget);
        expect(source.storesDeleted, 0);
        expect(session.calls, isNot(contains('logout')));
      });
    }

    for (final problem in const [StoreKeyMissing(), StoreKeyWrong()]) {
      testWidgets('${problem.runtimeType}: starting afresh asks first', (
        tester,
      ) async {
        final source = FakeSource(session: session, opens: [problem, problem]);
        await start(tester, source: source);
        expect(find.text('Start afresh'), findsNothing);
        await tapText(tester, 'Try again');
        await tapText(tester, 'Start afresh');
        expect(source.storesDeleted, 0);
        expect(find.textContaining('every chat'), findsOneWidget);
        expect(find.textContaining('lost for good'), findsOneWidget);
        await tapText(tester, 'Keep everything');
        expect(source.storesDeleted, 0);
        await tapText(tester, 'Start afresh');
        await tapText(tester, 'Delete and start afresh');
        expect(source.storesDeleted, 1);
        expect(find.text('Join with an invite code'), findsOneWidget);
      });
    }

    testWidgets('starting afresh is not offered while the core cannot', (
      tester,
    ) async {
      const problem = StoreKeyMissing();
      await start(
        tester,
        source: FakeSource(opens: const [problem, problem], canDelete: false),
      );
      await tapText(tester, 'Try again');
      expect(find.text('Start afresh'), findsNothing);
    });

    testWidgets('SessionUnreadable: logs out before restoring', (tester) async {
      session.restoreErrors = 2;
      await start(tester);
      await tapText(tester, 'Try again');
      session.calls.clear();
      await tapText(tester, 'Start afresh');
      expect(session.calls, isEmpty);
      await tapText(tester, 'Delete and start afresh');
      expect(session.calls, ['dispose', 'logout', 'restore']);
      expect(find.text('Join with an invite code'), findsOneWidget);
    });

    testWidgets('signing out asks first', (tester) async {
      session.stored = SessionState.signedIn;
      await start(tester);
      await tapText(tester, 'Sign out');
      await tapText(tester, 'Keep everything');
      expect(session.calls, isNot(contains('logout')));
      await tapText(tester, 'Sign out');
      await tapText(tester, 'Sign out and delete');
      expect(session.calls.last, 'logout');
      expect(find.text('Join with an invite code'), findsOneWidget);
    });
  });

  group('signed out by the server', () {
    Future<void> reject(WidgetTester tester) async {
      session.stored = SessionState.signedIn;
      await start(tester);
      session.become(SessionState.signedOutByServer);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Your messages are still here'),
        findsOneWidget,
      );
    }

    testWidgets('signs in again as the same user', (tester) async {
      await reject(tester);
      session.answers.add(const WrongPassword());
      await tester.enterText(field('Password'), 'secret');
      await tap(tester, orb());
      expect(find.text(const WrongPassword().message), findsOneWidget);
      await tap(tester, orb());
      expect(session.calls.last, 'login @ada:$server secret');
      expect(find.byType(TalkShell), findsOneWidget);
    });

    testWidgets('signing out fully asks first', (tester) async {
      await reject(tester);
      const signOut = 'Sign out fully and delete my messages here';
      await tapText(tester, signOut);
      expect(find.textContaining('lost for good'), findsOneWidget);
      await tapText(tester, 'Keep everything');
      expect(session.calls, isNot(contains('logout')));
      await tapText(tester, signOut);
      await tapText(tester, 'Sign out and delete');
      expect(session.calls.last, 'logout');
    });
  });

  group('creating an account', () {
    testWidgets('sends what was typed and gets in', (tester) async {
      await start(tester);
      await fillCreate(tester);
      await tap(tester, orb());
      expect(session.calls, ['restore', 'connect $server', registered]);
      expect(find.byType(TalkShell), findsOneWidget);
    });

    testWidgets('pressing twice sends once', (tester) async {
      session.gate = Completer();
      await start(tester);
      await fillCreate(tester);
      await tester.ensureVisible(orb());
      await tester.pumpAndSettle();
      // Both before the button can show that it is off.
      await tester.tap(orb());
      await tester.tap(orb());
      await tester.pump();
      expect(find.text('Creating your account'), findsOneWidget);
      await tester.tap(orb());
      session.gate!.complete();
      await tester.pumpAndSettle();
      expect(session.calls.where((c) => c == registered), hasLength(1));
    });

    testWidgets('a refused invite code keeps every field', (tester) async {
      session.answers.add(const InviteInvalid());
      await start(tester);
      await fillCreate(tester);
      await tap(tester, orb());
      expect(find.text(const InviteInvalid().message), findsOneWidget);
      expectAllKept(tester);
      final code = tester.widget<TextField>(field('Invite code'));
      expect(code.focusNode!.hasFocus, isTrue);

      await tester.enterText(field('Invite code'), 'birch');
      await tester.pump();
      expect(find.text(const InviteInvalid().message), findsNothing);
    });

    testWidgets('after a lost connection it sends the same again', (
      tester,
    ) async {
      session.answers.add(const ServerUnreachable());
      await start(tester);
      await fillCreate(tester);
      await tap(tester, orb());
      expect(find.textContaining('your invite code still'), findsOneWidget);
      expectAllKept(tester);
      await tap(tester, orb());
      expect(session.calls.where((c) => c == registered), hasLength(2));
      expect(find.byType(TalkShell), findsOneWidget);
    });

    testWidgets('too many attempts says when to try again', (tester) async {
      session.answers.add(const TooManyAttempts());
      await start(tester);
      await fillCreate(tester);
      await tap(tester, orb());
      expect(find.textContaining('try again after 6:47'), findsOneWidget);
    });

    testWidgets('goes on with the name of the existing account', (
      tester,
    ) async {
      session.answers.add(const AlreadyRegistered('ada.m'));
      await start(tester);
      await fillCreate(tester);
      await tap(tester, orb());
      await tapText(tester, 'Go on as ada.m');
      expect(session.calls.last, 'register maple ada.m longenough Ada Marlow');
    });

    testWidgets('checks the password length and the username itself', (
      tester,
    ) async {
      await start(tester);
      await fillCreate(tester);
      await tester.enterText(field('Password'), 'seven77');
      await tap(tester, orb());
      expect(find.text('Use at least 8 characters.'), findsOneWidget);
      await tester.enterText(field('Password'), 'longenough');
      await tester.enterText(field('Username'), 'ada marlow');
      await tap(tester, orb());
      expect(find.text(const UsernameInvalid().message), findsOneWidget);
      expect(session.calls, ['restore']);
    });

    testWidgets('going back loses nothing', (tester) async {
      await start(tester);
      await fillCreate(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tapText(tester, 'Join with an invite code');
      expectAllKept(tester);
    });

    testWidgets('Enter goes to the next empty field, then sends', (
      tester,
    ) async {
      await start(tester);
      await fillCreate(tester);
      await tester.enterText(field('Display name'), '');
      await tester.showKeyboard(field('Invite code'));
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      final name = tester.widget<TextField>(field('Display name'));
      expect(name.focusNode!.hasFocus, isTrue);
      await tester.enterText(field('Display name'), 'Ada Marlow');
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      expect(session.calls.last, registered);
    });

    testWidgets('Tab goes through the fields in order', (tester) async {
      await start(tester);
      await fillCreate(tester);
      await tester.showKeyboard(field('Invite code'));
      for (final label in ['Username', 'Display name', 'Password']) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final node = tester.widget<TextField>(field(label)).focusNode!;
        expect(node.hasFocus, isTrue, reason: label);
      }
    });

    testWidgets('the password is hidden and never kept by the system', (
      tester,
    ) async {
      await start(tester);
      await fillCreate(tester);
      TextField password() => tester.widget(field('Password'));
      expect(password().obscureText, isTrue);
      expect(password().autofillHints, [AutofillHints.newPassword]);
      await tap(tester, find.byTooltip('Show password'));
      expect(password().obscureText, isFalse);
      expect(password().enableIMEPersonalizedLearning, isFalse);
      for (final f in tester.widgetList<TextField>(find.byType(TextField))) {
        expect(f.restorationId, isNull);
      }
      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.restorationScopeId, isNull);
    });

    testWidgets('screen readers hear an error at once', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(supportsAnnounce: true);
      session.answers
        ..add(const InviteInvalid())
        ..add(const ServerUnreachable());
      await start(tester);
      await fillCreate(tester);
      tester.takeAnnouncements();
      await tap(tester, orb());
      expect(
        tester.takeAnnouncements().map((a) => a.message),
        contains(const InviteInvalid().message),
      );
      await tap(tester, orb());
      expect(
        tester.takeAnnouncements().map((a) => a.message),
        contains(startsWith(const ServerUnreachable().message)),
      );
    });
  });

  group('the server address', () {
    testWidgets('is hidden when the build has one, until asked for', (
      tester,
    ) async {
      await start(tester);
      await tapText(tester, 'I already have an account');
      expect(field('Server address'), findsNothing);
      await tapText(tester, 'Use another server');
      await tester.enterText(field('Server address'), 'other.example.org');
      await tester.enterText(field('Username'), 'ada');
      await tester.enterText(field('Password'), 'secret');
      await tap(tester, orb());
      expect(session.calls, [
        'restore',
        'connect other.example.org',
        'login ada secret',
      ]);
    });

    testWidgets('is required when the build has none', (tester) async {
      await start(tester, offered: '');
      await fillCreate(tester);
      await tap(tester, orb());
      expect(find.textContaining('Type the address'), findsOneWidget);
      expect(session.calls, ['restore']);
    });

    testWidgets('appears when it is what is wrong', (tester) async {
      session.connectError = const ServerNotSecure();
      await start(tester);
      await fillCreate(tester);
      await tap(tester, orb());
      expect(field('Server address'), findsOneWidget);
      expect(find.text(const ServerNotSecure().message), findsOneWidget);
    });
  });

  testWidgets('every page fits a narrow window with text twice the size', (
    tester,
  ) async {
    for (final size in const [Size(320, 560), Size(700, 400), Size(960, 600)]) {
      Future<void> check(FakeSource source, List<String> taps) async {
        await start(tester, source: source, size: size, scale: 2);
        for (final text in taps) {
          await tapText(tester, text);
          expect(tester.takeException(), isNull, reason: '$text at $size');
        }
        expect(tester.takeException(), isNull, reason: '$taps at $size');
        await tester.pumpWidget(const SizedBox());
      }

      await check(FakeSource(), ['Join with an invite code']);
      await check(
        FakeSource(session: FakeSession()..answers.add(const InviteInvalid())),
        ['I already have an account', 'Use another server', 'Sign in'],
      );
      await check(
        FakeSource(session: FakeSession(stored: SessionState.signedIn)),
        ['Sign out'],
      );
      await check(
        FakeSource(
          session: FakeSession(stored: SessionState.signedOutByServer),
        ),
        ['Sign out fully and delete my messages here'],
      );
      await check(FakeSource(opens: const [StoreKeyWrong(), StoreKeyWrong()]), [
        'Try again',
        'Start afresh',
      ]);
    }
  });
}
